import Foundation
import AppKit
import CoreGraphics
import Carbon.HIToolbox

/// Dual-Engine macOS Input Controller:
/// 1. FULL TAKEOVER: Hardware-level Quartz `CGEvent` cursor glide, clicks, drags, scrolls, and typing,
///    stamped with `0x544E444D` ("TNDM") so physical human mouse movement or `Esc+Esc` triggers `<10ms` instant yield.
/// 2. SPLIT CONTROL: Zero-focus-stealing background execution via `AXUIElement`, `CGEvent.postToPid(pid)`, and `osascript`.
final class InputDriver: @unchecked Sendable {
    static let shared = InputDriver()

    static let tandemMagicTag: Int64 = 0x544E444D // "TNDM"

    private let stateLock = NSLock()
    private var _isExecutingForegroundAction = false
    private var _abortRequested = false
    private var _lastForegroundActionUptime: TimeInterval = 0
    private var _lastHumanMouseYieldUptime: TimeInterval = 0
    private var lastEscapePressTime: TimeInterval = 0
    private var lastSyntheticMousePoint: CGPoint? = nil

    private var globalKeyMonitor: Any?
    private var localKeyMonitor: Any?
    private var globalMouseMonitor: Any?
    private var globalClickMonitor: Any?
    private var globalFlagsMonitor: Any?

    var isExecutingForegroundAction: Bool {
        get { stateLock.lock(); defer { stateLock.unlock() }; return _isExecutingForegroundAction }
        set {
            stateLock.lock()
            _isExecutingForegroundAction = newValue
            _lastForegroundActionUptime = ProcessInfo.processInfo.systemUptime
            stateLock.unlock()
        }
    }

    var abortRequested: Bool {
        get { stateLock.lock(); defer { stateLock.unlock() }; return _abortRequested }
        set { stateLock.lock(); _abortRequested = newValue; stateLock.unlock() }
    }

    var isInHumanMouseYieldCooldown: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return (ProcessInfo.processInfo.systemUptime - _lastHumanMouseYieldUptime) < 1.8
    }

    private init() {}

    // MARK: - Global Hardware Monitors & <10ms Kill-Switch

    func installHardwareMonitors() {
        // 1. Global Key Down Monitor (Esc-Esc kill-switch + global hotkeys + safety prompt keys)
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleKeyEvent(event, isLocal: false)
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if self?.handleKeyEvent(event, isLocal: true) == true {
                return nil
            }
            return event
        }

        // 2. Global Flags Monitor (Right Option Push-to-Talk hold!)
        globalFlagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { event in
            // KeyCode 61 = Right Option
            if event.keyCode == 61 {
                let isPressed = event.modifierFlags.contains(.option)
                Task { @MainActor in
                    AppState.shared.isPushToTalkHeld = isPressed
                    if isPressed {
                        AppState.shared.log(.voice, "Push-to-Talk engaged (Right ⌥ held)")
                    }
                }
            }
        }

        // 3. Global Physical Mouse Monitor (Hands-Free Desk-Bump Immunity: requires >=150pt intentional human pull,
        //    latches a 1.8s turn-level yield cooldown so queued multi-scrolls halt immediately, and keeps voice session live!)
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]) { [weak self] event in
            guard let self = self else { return }
            let now = ProcessInfo.processInfo.systemUptime
            let recentlyActing: Bool = self.stateLock.withLock {
                self._isExecutingForegroundAction || (now - self._lastForegroundActionUptime) < 0.90
            }
            guard recentlyActing else { return }
            if let cg = event.cgEvent {
                let tag = cg.getIntegerValueField(.eventSourceUserData)
                if tag == Self.tandemMagicTag {
                    return // Our own synthetic cursor move / drag
                }
            }
            if let lastSynth = self.lastSyntheticMousePoint {
                let currentQuartz = event.cgEvent?.location ?? CGEvent(source: nil)?.location ?? lastSynth
                let dist = hypot(currentQuartz.x - lastSynth.x, currentQuartz.y - lastSynth.y)
                if dist < 150 { return }
            }
            let shouldLogAndBroadcast: Bool = self.stateLock.withLock {
                let fresh = (now - self._lastHumanMouseYieldUptime) >= 1.2
                self._lastHumanMouseYieldUptime = now
                self._abortRequested = true
                self._isExecutingForegroundAction = false
                return fresh
            }
            if shouldLogAndBroadcast {
                LocalBridgeServer.shared.broadcastEvent(type: "mouse_yield", payload: ["cooldown_sec": 1.8])
                Task { @MainActor in
                    AppState.shared.log(.shield, "Intentional physical mouse grab detected — halted queued cursor/scroll actions (voice stays live).")
                }
            }
        }

        // 4. Passive Teach-Mode Human Click Observer (Records semantic steps when Teach Learning is armed!)
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown]) { event in
            if let cg = event.cgEvent, cg.getIntegerValueField(.eventSourceUserData) == Self.tandemMagicTag {
                return // Ignore Tandem's own synthetic clicks here
            }
            if WorkflowRecorder.shared.isRecording {
                let loc = NSEvent.mouseLocation
                DispatchQueue.global(qos: .utility).async {
                    WorkflowRecorder.shared.recordHumanClickAtScreenPoint(loc)
                }
            }
        }
    }

    @discardableResult
    private func handleKeyEvent(_ event: NSEvent, isLocal: Bool) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        // Check active High-Risk Safety Confirmation Shield first
        let handledSafety = false
        DispatchQueue.main.async {
            if let prompt = AppState.shared.activeSafetyPrompt {
                if event.keyCode == UInt16(kVK_Return) {
                    AppState.shared.activeSafetyPrompt = nil
                    AppState.shared.log(.shield, "AUTHORIZED action [\(prompt.actionSummary)]")
                    AppState.shared.onSafetyDecision?(prompt.id, true)
                } else if event.keyCode == UInt16(kVK_Escape) {
                    AppState.shared.activeSafetyPrompt = nil
                    AppState.shared.log(.shield, "ABORTED action [\(prompt.actionSummary)]")
                    AppState.shared.onSafetyDecision?(prompt.id, false)
                }
            }
        }
        if event.keyCode == UInt16(kVK_Escape) {
            let now = ProcessInfo.processInfo.systemUptime
            if now - lastEscapePressTime < 0.42 {
                lastEscapePressTime = 0
                triggerHumanOverride(reason: "Double-ESC emergency kill-switch triggered!")
                return false
            }
            lastEscapePressTime = now
        }

        // Global Tactical Shortcuts: Cmd + Shift + [Space / M / K / L]
        if flags == [.command, .shift] {
            switch Int(event.keyCode) {
            case kVK_Space: // Cmd+Shift+Space -> Summon / Toggle Floating Command Bar
                Task { @MainActor in
                    AppState.shared.isCommandBarVisible.toggle()
                }
                return true
            case kVK_ANSI_M: // Cmd+Shift+M -> Cycle 3 Feedback Modes (Co-Pilot / Quiet / Ghost)
                Task { @MainActor in
                    let next = AppState.shared.feedbackMode.next()
                    AppState.shared.feedbackMode = next
                    if next != .copilot {
                        AudioEngineManager.shared.flushPlayback()
                    }
                    AppState.shared.log(.system, "Feedback Mode -> \(next.title)")
                    AppState.shared.showSubtitle("MODE // \(next.title)", speaker: "SYS", duration: 2.2)
                    AppState.shared.onModeChanged?()
                }
                return true
            case kVK_ANSI_K: // Cmd+Shift+K -> Toggle Split Control vs Full Takeover
                Task { @MainActor in
                    let next = AppState.shared.controlMode.toggled()
                    AppState.shared.controlMode = next
                    AppState.shared.log(.system, "Control Mode -> \(next.title)")
                    AppState.shared.showSubtitle("CONTROL // \(next.title)", speaker: "SYS", duration: 2.2)
                    AppState.shared.onModeChanged?()
                }
                return true
            case kVK_ANSI_L: // Cmd+Shift+L -> Toggle Always-Listening vs Muted
                Task { @MainActor in
                    let next: MicMode = (AppState.shared.micMode == .alwaysListening) ? .muted : .alwaysListening
                    AppState.shared.micMode = next
                    AppState.shared.log(.voice, "Mic Mode -> \(next.title)")
                    AppState.shared.showSubtitle("AUDIO // \(next.title)", speaker: "SYS", duration: 2.2)
                    AppState.shared.onModeChanged?()
                }
                return true
            case kVK_ANSI_S: // Cmd+Shift+S -> Sky-inspired "Skyshot" Instant Deictic Context Snapshot!
                let ctx = AccessibilityMapper.shared.inspectSkyshotContext()
                let mx = ctx["mouse_screen_x"] as? Int ?? 500
                let my = ctx["mouse_screen_y"] as? Int ?? 500
                let hovered = (ctx["element_under_mouse"] as? [String: Any])?["title"] as? String ?? ""
                Task { @MainActor in
                    let ann = HUDAnnotation(
                        id: "skyshot-reticle",
                        kind: .reticle,
                        x: Double(mx),
                        y: Double(my),
                        width: 44,
                        height: 44,
                        toX: nil,
                        toY: nil,
                        label: hovered.isEmpty ? "SKYSHOT // LOCKED" : "SKYSHOT // \(hovered.prefix(24))",
                        color: "cyan",
                        expiresAt: Date().addingTimeInterval(2.6)
                    )
                    AppState.shared.addAnnotation(ann)
                    AppState.shared.log(.vision, "Skyshot captured at (\(ctx["mouse_x"] ?? 0), \(ctx["mouse_y"] ?? 0)) in \(ctx["frontmost_app"] ?? "App").")
                    AppState.shared.showSubtitle("SKYSHOT LOCKED // SPEAK OR TYPE ABOUT THIS TARGET", speaker: "VIS", duration: 2.8)
                    LocalBridgeServer.shared.broadcastEvent(type: "skyshot_captured", payload: ctx)
                }
                return true
            default:
                break
            }
        }
        return handledSafety
    }

    func triggerHumanOverride(reason: String) {
        abortRequested = true
        isExecutingForegroundAction = false
        AudioEngineManager.shared.flushPlayback()
        Task { @MainActor in
            AppState.shared.humanOverridesCount += 1
            AppState.shared.brainStatus = .halted
            AppState.shared.annotations.removeAll()
            AppState.shared.log(.shield, reason)
            AppState.shared.showSubtitle("HUMAN OVERRIDE // EXECUTION HALTED", speaker: "OVERRIDE", duration: 3.0)
            AppState.shared.onEmergencyKill?()
        }
    }

    // MARK: - Coordinate Denormalization (0..999 Gemini Grid -> Any Monitor/TV Quartz Screen Points)

    func denormalizePoint(x: Double, y: Double, normalized: Bool) -> CGPoint {
        if normalized {
            // Auto-detect if model echoed raw Quartz screen coordinates (e.g. `x=1565, y=309` from a previous tool return)
            // instead of clamping `1565` to the far-right `999` screen edge!
            if x > 1000.0 || y > 1000.0 || x < 0.0 || y < 0.0 {
                let rawPt = CGPoint(x: x, y: y)
                if DisplayGeometry.allDisplaysUnionQuartzBounds().contains(rawPt) {
                    return rawPt
                }
            }
            let dispBounds = DisplayGeometry.quartzBounds(for: DisplayGeometry.lastCapturedOrActiveDisplayID())
            let clampedX = max(0.0, min(999.0, x))
            let clampedY = max(0.0, min(999.0, y))
            return CGPoint(
                x: Double(dispBounds.minX) + (clampedX / 1000.0) * Double(dispBounds.width),
                y: Double(dispBounds.minY) + (clampedY / 1000.0) * Double(dispBounds.height)
            )
        }
        return CGPoint(x: x, y: y)
    }

    func denormalizeSize(width: Double, height: Double, normalized: Bool) -> CGPoint {
        if normalized {
            let dispBounds = DisplayGeometry.quartzBounds(for: DisplayGeometry.lastCapturedOrActiveDisplayID())
            let clampedW = max(1.0, min(1000.0, width))
            let clampedH = max(1.0, min(1000.0, height))
            return CGPoint(
                x: (clampedW / 1000.0) * Double(dispBounds.width),
                y: (clampedH / 1000.0) * Double(dispBounds.height)
            )
        }
        return CGPoint(x: width, y: height)
    }

    // MARK: - Full Takeover Physical Cursor, Drag/Orbit, Hover & Keyboard Actions

    private func modifierFlags(from names: [String]) -> CGEventFlags {
        var flags: CGEventFlags = []
        for mod in names {
            switch mod.lowercased().trimmingCharacters(in: .whitespaces) {
            case "cmd", "command", "super", "meta": flags.insert(.maskCommand)
            case "shift": flags.insert(.maskShift)
            case "alt", "opt", "option": flags.insert(.maskAlternate)
            case "ctrl", "control": flags.insert(.maskControl)
            default: break
            }
        }
        return flags
    }

    func updateGhostCursor(at pt: CGPoint, from origin: CGPoint? = nil, label: String = "AI", color: String = "emerald", ttl: Double = 1.6) {
        Task { @MainActor in
            AppState.shared.ghostCursor = GhostCursorOverlay(
                x: Double(pt.x),
                y: Double(pt.y),
                fromX: origin.map { Double($0.x) },
                fromY: origin.map { Double($0.y) },
                label: label,
                color: color,
                expiresAt: Date().addingTimeInterval(ttl)
            )
        }
    }

    func moveCursor(to target: CGPoint, smooth: Bool = true, label: String = "HOVER") -> Bool {
        if isInHumanMouseYieldCooldown { return false }
        abortRequested = false
        isExecutingForegroundAction = true
        defer { isExecutingForegroundAction = false }

        guard let source = CGEventSource(stateID: .privateState) else { return false }
        let current = CGEvent(source: nil)?.location ?? target

        var speed: CursorSpeed = .normal
        DispatchQueue.main.sync {
            speed = AppState.shared.cursorSpeed
        }

        if smooth {
            let steps = speed.steps
            let delay = speed.stepDelayMicros
            for i in 1...steps {
                if abortRequested { return false }
                let t = CGFloat(i) / CGFloat(steps)
                let eased = t * t * (3.0 - 2.0 * t)
                let pt = CGPoint(
                    x: current.x + (target.x - current.x) * eased,
                    y: current.y + (target.y - current.y) * eased
                )
                lastSyntheticMousePoint = pt
                if let moveEv = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: pt, mouseButton: .left) {
                    moveEv.flags = []
                    moveEv.setIntegerValueField(.eventSourceUserData, value: Self.tandemMagicTag)
                    moveEv.post(tap: .cghidEventTap)
                }
                usleep(delay)
            }
        } else {
            lastSyntheticMousePoint = target
            if let moveEv = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: target, mouseButton: .left) {
                moveEv.flags = []
                moveEv.setIntegerValueField(.eventSourceUserData, value: Self.tandemMagicTag)
                moveEv.post(tap: .cghidEventTap)
            }
        }
        updateGhostCursor(at: target, from: current, label: label, color: "cyan", ttl: 1.4)
        return !abortRequested
    }

    func clickPoint(
        _ point: CGPoint,
        button: String = "left",
        clickCount: Int = 1,
        modifiers: [String] = [],
        smoothMove: Bool = true,
        labelHint: String = "",
        allowMagneticSnap: Bool = true
    ) -> (Bool, String) {
        guard AccessibilityMapper.shared.checkPermission(prompt: false) else {
            return (false, "Accessibility permission required for hardware cursor control.")
        }

        var targetPt = point
        var snapNote = ""
        if allowMagneticSnap && button.lowercased() == "left" && modifiers.isEmpty {
            let dispBounds = DisplayGeometry.quartzBounds(for: DisplayGeometry.displayID(containing: point))
            let adaptiveRadius = DisplayGeometry.adaptiveSnapRadius(for: dispBounds)
            let (snapped, snappedTitle, snappedRect) = AccessibilityMapper.shared.magneticSnap(point: point, labelHint: labelHint, maxRadius: adaptiveRadius)
            let shift = hypot(snapped.x - point.x, snapped.y - point.y)
            if let sTitle = snappedTitle, shift >= 1.5 {
                targetPt = snapped
                snapNote = " [magnet-locked '\(sTitle.prefix(26))']"
                if let r = snappedRect {
                    Task { @MainActor in
                        AppState.shared.addAnnotation(
                            HUDAnnotation(
                                id: "mag-\(UUID().uuidString.prefix(5))",
                                kind: .box,
                                x: Double(r.origin.x),
                                y: Double(r.origin.y),
                                width: Double(r.width),
                                height: Double(r.height),
                                toX: nil,
                                toY: nil,
                                label: "SNAP // \(sTitle.prefix(22))",
                                color: "cyan",
                                expiresAt: Date().addingTimeInterval(1.6)
                            )
                        )
                    }
                }
            }
        }

        let origin = CGEvent(source: nil)?.location
        guard moveCursor(to: targetPt, smooth: smoothMove, label: button.uppercased()) else {
            return (false, "Cursor move interrupted by human override.")
        }

        abortRequested = false
        isExecutingForegroundAction = true
        defer { isExecutingForegroundAction = false }

        guard let source = CGEventSource(stateID: .privateState) else {
            return (false, "Failed to allocate CGEventSource.")
        }

        let btnLower = button.lowercased()
        let (downType, upType, cgBtn): (CGEventType, CGEventType, CGMouseButton) = {
            switch btnLower {
            case "right":
                return (.rightMouseDown, .rightMouseUp, .right)
            case "middle", "center", "other":
                return (.otherMouseDown, .otherMouseUp, .center)
            default:
                return (.leftMouseDown, .leftMouseUp, .left)
            }
        }()
        let modFlags = modifierFlags(from: modifiers)

        for c in 1...max(1, clickCount) {
            if abortRequested { return (false, "Click aborted by human override.") }
            if let down = CGEvent(mouseEventSource: source, mouseType: downType, mouseCursorPosition: targetPt, mouseButton: cgBtn),
               let up = CGEvent(mouseEventSource: source, mouseType: upType, mouseCursorPosition: targetPt, mouseButton: cgBtn) {
                down.flags = modFlags
                up.flags = []
                down.setIntegerValueField(.eventSourceUserData, value: Self.tandemMagicTag)
                up.setIntegerValueField(.eventSourceUserData, value: Self.tandemMagicTag)
                down.setIntegerValueField(.mouseEventClickState, value: Int64(c))
                up.setIntegerValueField(.mouseEventClickState, value: Int64(c))
                if cgBtn == .center {
                    down.setIntegerValueField(.mouseEventButtonNumber, value: 2)
                    up.setIntegerValueField(.mouseEventButtonNumber, value: 2)
                }
                down.post(tap: .cghidEventTap)
                usleep(18_000)
                up.post(tap: .cghidEventTap)
                if c < clickCount { usleep(35_000) }
            }
        }

        updateGhostCursor(at: targetPt, from: origin, label: "CLICK", color: "emerald", ttl: 1.6)
        emitHUDClickPulse(at: targetPt, color: "emerald")
        let modDesc = modifiers.isEmpty ? "" : " +\(modifiers.joined(separator: "+"))"
        return (true, "Clicked (\(Int(targetPt.x)), \(Int(targetPt.y))) [\(button)\(modDesc) x\(clickCount)]\(snapNote)")
    }

    /// Smooth multi-step hardware mouse drag supporting `left`, `right`, AND `middle` (Blender 3D orbit/pan!) + modifier keys!
    func dragMouse(
        from start: CGPoint,
        to end: CGPoint,
        button: String = "left",
        modifiers: [String] = [],
        steps: Int = 18
    ) -> (Bool, String) {
        guard AccessibilityMapper.shared.checkPermission(prompt: false) else {
            return (false, "Accessibility permission required for mouse drag.")
        }

        guard moveCursor(to: start, smooth: true, label: "DRAG START") else {
            return (false, "Drag start interrupted by human override.")
        }

        abortRequested = false
        isExecutingForegroundAction = true
        defer { isExecutingForegroundAction = false }

        guard let source = CGEventSource(stateID: .privateState) else {
            return (false, "Failed to allocate CGEventSource for drag.")
        }

        let btnLower = button.lowercased()
        let (downType, dragType, upType, cgBtn): (CGEventType, CGEventType, CGEventType, CGMouseButton) = {
            switch btnLower {
            case "right":
                return (.rightMouseDown, .rightMouseDragged, .rightMouseUp, .right)
            case "middle", "center", "other":
                return (.otherMouseDown, .otherMouseDragged, .otherMouseUp, .center)
            default:
                return (.leftMouseDown, .leftMouseDragged, .leftMouseUp, .left)
            }
        }()
        let modFlags = modifierFlags(from: modifiers)

        guard let down = CGEvent(mouseEventSource: source, mouseType: downType, mouseCursorPosition: start, mouseButton: cgBtn) else {
            return (false, "Failed to create drag mouseDown event.")
        }
        down.flags = modFlags
        down.setIntegerValueField(.eventSourceUserData, value: Self.tandemMagicTag)
        if cgBtn == .center {
            down.setIntegerValueField(.mouseEventButtonNumber, value: 2)
        }
        lastSyntheticMousePoint = start
        down.post(tap: .cghidEventTap)
        usleep(22_000)

        let totalSteps = max(4, min(60, steps))
        for i in 1...totalSteps {
            if abortRequested {
                if let abortUp = CGEvent(mouseEventSource: source, mouseType: upType, mouseCursorPosition: lastSyntheticMousePoint ?? start, mouseButton: cgBtn) {
                    abortUp.flags = []
                    abortUp.setIntegerValueField(.eventSourceUserData, value: Self.tandemMagicTag)
                    abortUp.post(tap: .cghidEventTap)
                }
                return (false, "Drag aborted mid-flight by human override.")
            }
            let t = CGFloat(i) / CGFloat(totalSteps)
            let eased = t * t * (3.0 - 2.0 * t)
            let pt = CGPoint(
                x: start.x + (end.x - start.x) * eased,
                y: start.y + (end.y - start.y) * eased
            )
            lastSyntheticMousePoint = pt
            if let dragEv = CGEvent(mouseEventSource: source, mouseType: dragType, mouseCursorPosition: pt, mouseButton: cgBtn) {
                dragEv.flags = modFlags
                dragEv.setIntegerValueField(.eventSourceUserData, value: Self.tandemMagicTag)
                if cgBtn == .center {
                    dragEv.setIntegerValueField(.mouseEventButtonNumber, value: 2)
                }
                dragEv.post(tap: .cghidEventTap)
            }
            usleep(10_000)
        }

        if let up = CGEvent(mouseEventSource: source, mouseType: upType, mouseCursorPosition: end, mouseButton: cgBtn) {
            up.flags = []
            up.setIntegerValueField(.eventSourceUserData, value: Self.tandemMagicTag)
            if cgBtn == .center {
                up.setIntegerValueField(.mouseEventButtonNumber, value: 2)
            }
            up.post(tap: .cghidEventTap)
        }

        let dragBadge = btnLower == "middle" ? (modifiers.contains("shift") ? "3D PAN" : "3D ORBIT") : "DRAG"
        updateGhostCursor(at: end, from: start, label: dragBadge, color: "violet", ttl: 1.8)
        emitHUDClickPulse(at: end, color: "violet")
        let modDesc = modifiers.isEmpty ? "" : " +\(modifiers.joined(separator: "+"))"
        return (true, "Dragged [\(button)\(modDesc)] (\(Int(start.x)), \(Int(start.y))) -> (\(Int(end.x)), \(Int(end.y)))")
    }

    func scroll(deltaX: Int32, deltaY: Int32, at point: CGPoint? = nil) -> (Bool, String) {
        if isInHumanMouseYieldCooldown {
            return (false, "Scroll halted — yielded to physical mouse grab.")
        }
        if let pt = point {
            if !moveCursor(to: pt, smooth: false, label: "SCROLL") {
                return (false, "Scroll halted — yielded to physical mouse grab.")
            }
            usleep(18_000)
        }
        abortRequested = false
        isExecutingForegroundAction = true
        defer { isExecutingForegroundAction = false }

        guard let source = CGEventSource(stateID: .privateState) else {
            return (false, "Failed to create scroll CGEventSource.")
        }
        // Emit 8 smooth multi-tick trackpad-style wheel packets so Chromium (`Comet` / `Chrome`), Safari,
        // X feeds, and native NSScrollViews register smooth momentum-free scrolling reliably!
        let ticks: Int32 = 8
        let stepY = deltaY / ticks
        let remY = deltaY % ticks
        let stepX = deltaX / ticks
        let remX = deltaX % ticks

        for i in 0..<ticks {
            if abortRequested || isInHumanMouseYieldCooldown {
                return (false, "Scroll interrupted mid-wheel by physical mouse grab.")
            }
            let sy = stepY + (i == 0 ? remY : 0)
            let sx = stepX + (i == 0 ? remX : 0)
            if sy == 0 && sx == 0 { continue }
            if let ev = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: sy, wheel2: sx, wheel3: 0) {
                ev.flags = []
                ev.setIntegerValueField(.eventSourceUserData, value: Self.tandemMagicTag)
                ev.post(tap: .cghidEventTap)
            }
            usleep(11_000)
        }
        return (true, "Scrolled smoothly dx=\(deltaX), dy=\(deltaY)")
    }

    /// Types Unicode text either globally (Full Takeover) or directly to a background app PID (Split Control!).
    func typeText(_ text: String, targetPid: pid_t? = nil) -> (Bool, String) {
        guard AccessibilityMapper.shared.checkPermission(prompt: false) else {
            return (false, "Accessibility permission required to dispatch keystrokes.")
        }
        // Use `.privateState` + explicit empty `flags = []` so residual `Cmd` from a prior hotkey never turns characters into `Cmd+V` / `Cmd+<char>`!
        guard let source = CGEventSource(stateID: .privateState) else {
            return (false, "Failed to create keyboard CGEventSource.")
        }

        abortRequested = false
        for scalar in text.utf16 {
            if abortRequested { return (false, "Typing aborted by human override.") }
            var char = scalar
            guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                  let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else {
                continue
            }
            keyDown.flags = []
            keyUp.flags = []
            keyDown.setIntegerValueField(.eventSourceUserData, value: Self.tandemMagicTag)
            keyUp.setIntegerValueField(.eventSourceUserData, value: Self.tandemMagicTag)
            keyDown.keyboardSetUnicodeString(stringLength: 1, unicodeString: &char)
            keyUp.keyboardSetUnicodeString(stringLength: 1, unicodeString: &char)

            if let pid = targetPid {
                keyDown.postToPid(pid)
                usleep(4_000)
                keyUp.postToPid(pid)
            } else {
                keyDown.post(tap: .cghidEventTap)
                usleep(4_000)
                keyUp.post(tap: .cghidEventTap)
            }
            usleep(5_000)
        }

        let targetDesc = targetPid != nil ? "PID \(targetPid!) (Split Control)" : "active window"
        return (true, "Typed \(text.count) chars into \(targetDesc).")
    }

    /// Sends hotkey chord like `cmd+t`, `cmd+shift+n`, `return`, `escape`, either globally or to a background PID!
    func pressHotkey(_ chord: String, targetPid: pid_t? = nil) -> (Bool, String) {
        guard AccessibilityMapper.shared.checkPermission(prompt: false) else {
            return (false, "Accessibility permission required to send hotkeys.")
        }

        let parts = chord.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let lastKey = parts.last, let keyCode = virtualKeyCode(for: lastKey) else {
            return (false, "Unrecognized key in chord '\(chord)'.")
        }

        var flags: CGEventFlags = []
        for mod in parts.dropLast() {
            switch mod {
            case "cmd", "command", "super", "meta": flags.insert(.maskCommand)
            case "shift": flags.insert(.maskShift)
            case "alt", "opt", "option": flags.insert(.maskAlternate)
            case "ctrl", "control": flags.insert(.maskControl)
            default: break
            }
        }

        guard let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            return (false, "Failed to synthesize hotkey CGEvent.")
        }

        down.flags = flags
        up.flags = []
        down.setIntegerValueField(.eventSourceUserData, value: Self.tandemMagicTag)
        up.setIntegerValueField(.eventSourceUserData, value: Self.tandemMagicTag)

        if let pid = targetPid {
            down.postToPid(pid)
            usleep(12_000)
            up.postToPid(pid)
            return (true, "Sent hotkey '\(chord)' to background PID \(pid) (Split Control).")
        } else {
            down.post(tap: .cghidEventTap)
            usleep(12_000)
            up.post(tap: .cghidEventTap)
            return (true, "Pressed hotkey '\(chord)'.")
        }
    }

    func focusOrLaunchApp(name: String, activateForeground: Bool, launchIfMissing: Bool = true) -> (Bool, String, pid_t?) {
        if let running = WindowStateManager.shared.findRunningApp(named: name) {
            if activateForeground {
                _ = WindowStateManager.shared.manageAppWindow(appName: name, action: "open_or_focus", foreground: true)
            }
            return (true, "Located running app '\(running.localizedName ?? name)' (PID \(running.processIdentifier)).", running.processIdentifier)
        }

        if !launchIfMissing {
            return (false, "Application '\(name)' is not currently running.", nil)
        }

        // Launch via `/usr/bin/open -a` (with `-g` in Split Control so it opens in background without stealing focus!)
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        proc.arguments = activateForeground ? ["-a", name] : ["-g", "-a", name]
        do {
            try proc.run()
            proc.waitUntilExit()
            if proc.terminationStatus == 0 {
                usleep(350_000)
                let launched = WindowStateManager.shared.findRunningApp(named: name)
                return (true, "Launched '\(name)' (\(activateForeground ? "foreground" : "background Split-Control")).", launched?.processIdentifier)
            }
            return (false, "Could not find application '\(name)'.", nil)
        } catch {
            return (false, error.localizedDescription, nil)
        }
    }

    func runAppleScript(_ script: String) -> (Bool, String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", script]
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        do {
            try proc.run()
            proc.waitUntilExit()
            let out = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let err = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if proc.terminationStatus == 0 {
                return (true, out.isEmpty ? "OK" : out)
            } else {
                return (false, err.isEmpty ? "osascript exited with \(proc.terminationStatus)" : err)
            }
        } catch {
            return (false, error.localizedDescription)
        }
    }

    func emitHUDClickPulse(at point: CGPoint, color: String) {
        Task { @MainActor in
            let pulse = HUDAnnotation(
                id: "pulse-\(UUID().uuidString.prefix(6))",
                kind: .pulse,
                x: Double(point.x),
                y: Double(point.y),
                width: 44,
                height: 44,
                toX: nil,
                toY: nil,
                label: "",
                color: color,
                expiresAt: Date().addingTimeInterval(0.95)
            )
            AppState.shared.addAnnotation(pulse)
        }
    }

    private func virtualKeyCode(for key: String) -> CGKeyCode? {
        let map: [String: Int] = [
            "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D,
            "e": kVK_ANSI_E, "f": kVK_ANSI_F, "g": kVK_ANSI_G, "h": kVK_ANSI_H,
            "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L,
            "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O, "p": kVK_ANSI_P,
            "q": kVK_ANSI_Q, "r": kVK_ANSI_R, "s": kVK_ANSI_S, "t": kVK_ANSI_T,
            "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X,
            "y": kVK_ANSI_Y, "z": kVK_ANSI_Z,
            "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3,
            "4": kVK_ANSI_4, "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7,
            "8": kVK_ANSI_8, "9": kVK_ANSI_9,
            "-": kVK_ANSI_Minus, "=": kVK_ANSI_Equal, "[": kVK_ANSI_LeftBracket,
            "]": kVK_ANSI_RightBracket, "\\": kVK_ANSI_Backslash, ";": kVK_ANSI_Semicolon,
            "'": kVK_ANSI_Quote, ",": kVK_ANSI_Comma, ".": kVK_ANSI_Period, "/": kVK_ANSI_Slash,
            "`": kVK_ANSI_Grave,
            "space": kVK_Space, "return": kVK_Return, "enter": kVK_Return,
            "tab": kVK_Tab, "esc": kVK_Escape, "escape": kVK_Escape,
            "delete": kVK_Delete, "backspace": kVK_Delete, "forwarddelete": kVK_ForwardDelete,
            "up": kVK_UpArrow, "down": kVK_DownArrow, "left": kVK_LeftArrow, "right": kVK_RightArrow,
            "home": kVK_Home, "end": kVK_End, "pageup": kVK_PageUp, "pagedown": kVK_PageDown,
            "f1": kVK_F1, "f2": kVK_F2, "f3": kVK_F3, "f4": kVK_F4,
            "f5": kVK_F5, "f6": kVK_F6, "f7": kVK_F7, "f8": kVK_F8
        ]
        return map[key].map { CGKeyCode($0) }
    }
}
