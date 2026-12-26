import Foundation
import AppKit
import ApplicationServices

/// Live "Teach & Learn" Workflow Recorder:
/// When Cursor Speed is set to `TEACH` (or when `start_recording` is triggered by voice),
/// passively captures semantic UI actions (`click_text`, `open_app`, `hotkey`) as the human demonstrates
/// a workflow (or as Tandem executes steps alongside them) so it can be saved & extended as a reusable Skill!
/// Never records keystrokes inside password fields (`AXSecureTextField`).
final class WorkflowRecorder: @unchecked Sendable {
    static let shared = WorkflowRecorder()

    private let lock = NSLock()
    private var _isRecording: Bool = false
    private var recordedSteps: [[String: Any]] = []
    private var lastClickTimestamp: TimeInterval = 0

    private init() {}

    var isRecording: Bool {
        lock.withLock { _isRecording }
    }

    func startRecording(clearExisting: Bool = true) {
        let count = lock.withLock { () -> Int in
            _isRecording = true
            if clearExisting {
                recordedSteps.removeAll()
            }
            return recordedSteps.count
        }
        Task { @MainActor in
            AppState.shared.isTeachRecording = true
            AppState.shared.teachRecordedStepCount = count
            AppState.shared.log(.system, "TEACH RECORDER ARMED // Watching & learning workflow steps...")
        }
    }

    func stopRecording() -> [[String: Any]] {
        let steps = lock.withLock { () -> [[String: Any]] in
            _isRecording = false
            return recordedSteps
        }
        Task { @MainActor in
            AppState.shared.isTeachRecording = false
            AppState.shared.teachRecordedStepCount = steps.count
            AppState.shared.log(.system, "TEACH RECORDER STOPPED // Captured \(steps.count) clean reusable step(s).")
        }
        return steps
    }

    func currentSteps() -> [[String: Any]] {
        lock.withLock { recordedSteps }
    }

    func appendStep(_ step: [String: Any]) {
        let newCount: Int? = lock.withLock {
            guard _isRecording else { return nil }
            guard recordedSteps.count < 80 else { return nil }

            // Deduplicate consecutive identical steps (e.g. double-clicking 'Home' or focusing same app twice)
            if let prev = recordedSteps.last {
                let pOp = (prev["op"] as? String) ?? ""
                let nOp = (step["op"] as? String) ?? ""
                let pApp = (prev["app_name"] as? String) ?? ""
                let nApp = (step["app_name"] as? String) ?? ""
                let pTarget = (prev["target_text"] as? String) ?? (prev["url"] as? String) ?? ""
                let nTarget = (step["target_text"] as? String) ?? (step["url"] as? String) ?? ""
                if pOp == nOp && pApp == nApp && pTarget == nTarget && !nOp.isEmpty {
                    return nil
                }
            }

            recordedSteps.append(step)
            return recordedSteps.count
        }
        if let c = newCount {
            let lbl = (step["label"] as? String) ?? (step["op"] as? String) ?? "step"
            Task { @MainActor in
                AppState.shared.teachRecordedStepCount = c
                AppState.shared.log(.system, "TEACH [+\(c)]: \(lbl)")
            }
        }
    }

    /// Passively inspects a physical human mouse click when `isRecording` is active (or `cursorSpeed == .teach`)
    /// and records a clean semantic `click_text` (or `switch_app` when clicking browser tabs to focus) step!
    func recordHumanClickAtScreenPoint(_ appKitLoc: CGPoint) {
        let active = lock.withLock { _isRecording }
        guard active else { return }

        let now = ProcessInfo.processInfo.systemUptime
        if now - lastClickTimestamp < 0.25 { return }
        lastClickTimestamp = now

        let primaryH = CGDisplayBounds(CGMainDisplayID()).height
        let qPt = CGEvent(source: nil)?.location ?? CGPoint(x: appKitLoc.x, y: primaryH - appKitLoc.y)
        let dispBounds = DisplayGeometry.quartzBounds(for: DisplayGeometry.displayID(containing: qPt))
        let qx = Double(qPt.x)
        let qy = Double(qPt.y)
        let (normX, normY) = DisplayGeometry.normalize(point: qPt, in: dispBounds)

        guard AccessibilityMapper.shared.checkPermission(prompt: false) else { return }
        let sysWide = AXUIElementCreateSystemWide()
        var hitRef: AXUIElement?
        guard AXUIElementCopyElementAtPosition(sysWide, Float(qx), Float(qy), &hitRef) == .success,
              let hit = hitRef else { return }

        var pid: pid_t = 0
        AXUIElementGetPid(hit, &pid)
        guard let ownerApp = NSRunningApplication(processIdentifier: pid),
              ownerApp.bundleIdentifier != Bundle.main.bundleIdentifier else {
            return // Ignore clicks inside Tandem's own Control Deck
        }
        let appName = ownerApp.localizedName ?? ""
        let isBrowser = ["google chrome", "safari", "comet", "microsoft edge", "brave browser", "arc", "firefox"].contains(appName.lowercased())

        // Check if click landed in top browser tab-strip / window titlebar (`qy < winTop + 80`):
        // Record a clean `switch_app` focus step rather than a brittle tab title like `"(1) Explore / X"`!
        let snap = WindowStateManager.shared.snapshot(for: ownerApp)
        if isBrowser, let w0 = snap.windows.first(where: { !$0.minimized }), qy < Double(w0.y) + 80.0 {
            appendStep([
                "op": "switch_app",
                "app_name": appName,
                "label": "Focus \(appName)"
            ])
            return
        }

        // Walk up max 3 parents to find semantic button/link/tab title
        var cur: AXUIElement = hit
        var bestTitle = ""
        for _ in 0..<4 {
            var roleVal: CFTypeRef?
            let role = (AXUIElementCopyAttributeValue(cur, kAXRoleAttribute as CFString, &roleVal) == .success ? (roleVal as? String) : nil) ?? ""
            if role == "AXSecureTextField" { return } // Never record secure password interactions!

            var tVal: CFTypeRef?
            var dVal: CFTypeRef?
            let rawTitle = (AXUIElementCopyAttributeValue(cur, kAXTitleAttribute as CFString, &tVal) == .success ? (tVal as? String) : nil)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let rawDesc = (AXUIElementCopyAttributeValue(cur, kAXDescriptionAttribute as CFString, &dVal) == .success ? (dVal as? String) : nil)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let trimmed = !rawTitle.isEmpty ? rawTitle : rawDesc
            if !trimmed.isEmpty && trimmed.count <= 80 {
                bestTitle = trimmed
                if role == "AXButton" || role == "AXLink" || role == "AXTab" || role == "AXMenuItem" || role == "AXRadioButton" {
                    break
                }
            }
            var pRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(cur, kAXParentAttribute as CFString, &pRef) == .success,
               let par = pRef, CFGetTypeID(par) == AXUIElementGetTypeID() {
                cur = par as! AXUIElement
            } else {
                break
            }
        }

        if !bestTitle.isEmpty {
            appendStep([
                "op": "click_text",
                "app_name": appName,
                "target_text": bestTitle,
                "label": "Click '\(bestTitle)' in \(appName)"
            ])
        } else {
            appendStep([
                "op": "click_point",
                "app_name": appName,
                "x": normX,
                "y": normY,
                "label": "Click (\(normX),\(normY)) in \(appName)"
            ])
        }
    }
}
