import Foundation
import AppKit
import CoreGraphics
import ApplicationServices

/// 5-State Deterministic macOS Application & Window Lifecycle Engine.
/// Distinguishes between:
/// - `NOT_RUNNING`: Process is not active.
/// - `VISIBLE`: Running, unhidden, with >= 1 unminimized window on screen.
/// - `MINIMIZED_IN_DOCK`: Running, unhidden, 0 visible windows, >= 1 minimized window in Dock.
/// - `HIDDEN_CMD_H`: Running, hidden via Cmd+H (`app.isHidden == true`).
/// - `RUNNING_NO_WINDOWS`: Process alive in Dock (menu-bar only), 0 windows exist at all!
final class WindowStateManager: @unchecked Sendable {
    static let shared = WindowStateManager()

    private init() {}

    struct WindowSummary {
        let title: String
        let x: Int
        let y: Int
        let width: Int
        let height: Int
        let minimized: Bool
    }

    struct AppWindowSnapshot {
        let appName: String
        let bundleId: String
        let pid: pid_t
        let isRunning: Bool
        let isFrontmost: Bool
        let isHidden: Bool
        let state: String
        let visibleWindowCount: Int
        let minimizedWindowCount: Int
        let totalWindowCount: Int
        let windows: [WindowSummary]

        func toDict() -> [String: Any] {
            return [
                "app_name": appName,
                "bundle_id": bundleId,
                "pid": Int(pid),
                "is_running": isRunning,
                "is_frontmost": isFrontmost,
                "is_hidden": isHidden,
                "state": state,
                "visible_window_count": visibleWindowCount,
                "minimized_window_count": minimizedWindowCount,
                "total_window_count": totalWindowCount,
                "window_titles": windows.map { $0.title }.filter { !$0.isEmpty },
                "windows": windows.prefix(8).map { w in
                    [
                        "title": w.title,
                        "x": w.x,
                        "y": w.y,
                        "width": w.width,
                        "height": w.height,
                        "minimized": w.minimized
                    ]
                }
            ]
        }
    }

    /// Finds a running regular application by exact name, fuzzy substring, or bundle identifier.
    func findRunningApp(named query: String) -> NSRunningApplication? {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return nil }
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }

        // 1. Exact localizedName match first (e.g. "Chrome" vs "Google Chrome")
        if let exact = apps.first(where: { $0.localizedName?.lowercased() == needle }) {
            return exact
        }
        // 2. Common alias mapping
        let aliases: [String: [String]] = [
            "chrome": ["google chrome"],
            "browser": ["google chrome", "safari", "arc", "brave browser", "firefox"],
            "code": ["visual studio code", "code"],
            "vscode": ["visual studio code"]
        ]
        if let targets = aliases[needle] {
            for t in targets {
                if let hit = apps.first(where: { $0.localizedName?.lowercased() == t }) {
                    return hit
                }
            }
        }
        // 3. Substring match on localizedName or bundleIdentifier
        return apps.first(where: { app in
            (app.localizedName?.lowercased().contains(needle) == true) ||
            (app.bundleIdentifier?.lowercased().contains(needle) == true)
        })
    }

    /// Builds a Quartz on-screen layer-0 window count map by PID (works even if AX permission is off).
    private func quartzOnScreenWindowsByPid() -> [pid_t: [WindowSummary]] {
        guard let infoList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return [:]
        }
        var result: [pid_t: [WindowSummary]] = [:]
        for item in infoList {
            let layer = item[kCGWindowLayer as String] as? Int ?? -1
            guard layer == 0 else { continue }
            guard let pidNum = item[kCGWindowOwnerPID as String] as? Int32 else { continue }
            let boundsDict = item[kCGWindowBounds as String] as? [String: Any]
            let w = Int((boundsDict?["Width"] as? Double) ?? 0)
            let h = Int((boundsDict?["Height"] as? Double) ?? 0)
            guard w >= 60 && h >= 45 else { continue }
            let x = Int((boundsDict?["X"] as? Double) ?? 0)
            let y = Int((boundsDict?["Y"] as? Double) ?? 0)
            let title = (item[kCGWindowName as String] as? String) ?? ""
            result[pid_t(pidNum), default: []].append(
                WindowSummary(title: title, x: x, y: y, width: w, height: h, minimized: false)
            )
        }
        return result
    }

    /// Inspects exact 5-state window snapshot for a single running application.
    func snapshot(for app: NSRunningApplication, quartzMap: [pid_t: [WindowSummary]]? = nil) -> AppWindowSnapshot {
        let pid = app.processIdentifier
        let name = app.localizedName ?? "App(\(pid))"
        let bundleId = app.bundleIdentifier ?? ""
        let frontPid = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let isFront = (frontPid == pid)
        let isHidden = app.isHidden

        var summaries: [WindowSummary] = []
        var usedAX = false

        if AccessibilityMapper.shared.checkPermission(prompt: false) {
            let axApp = AXUIElementCreateApplication(pid)
            var winRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &winRef) == .success,
               let axWins = winRef as? [AXUIElement] {
                usedAX = true
                for w in axWins {
                    let role = axString(w, kAXRoleAttribute as String) ?? ""
                    let subrole = axString(w, kAXSubroleAttribute as String) ?? ""
                    if role != "AXWindow" { continue }
                    if subrole == "AXUnknown" { continue }
                    let rect = axFrame(w) ?? .zero
                    // Skip tiny 1x1 helper/tooltip windows
                    if rect.width < 50 || rect.height < 40 { continue }
                    let title = axString(w, kAXTitleAttribute as String) ?? ""
                    let minimized = axBool(w, kAXMinimizedAttribute as String) ?? false
                    summaries.append(
                        WindowSummary(
                            title: title,
                            x: Int(rect.origin.x),
                            y: Int(rect.origin.y),
                            width: Int(rect.size.width),
                            height: Int(rect.size.height),
                            minimized: minimized
                        )
                    )
                }
                summaries.sort { a, b in
                    if a.minimized != b.minimized { return !a.minimized }
                    let aAux = Self.isAuxiliaryPickerTitle(a.title)
                    let bAux = Self.isAuxiliaryPickerTitle(b.title)
                    if aAux != bAux { return !aAux }
                    return (a.width * a.height) > (b.width * b.height)
                }
            }
        }

        if !usedAX {
            let qMap = quartzMap ?? quartzOnScreenWindowsByPid()
            summaries = qMap[pid] ?? []
        }

        let minCount = summaries.filter { $0.minimized }.count
        let visCount = isHidden ? 0 : summaries.filter { !$0.minimized }.count
        let total = summaries.count

        let state: String
        if isHidden {
            state = "HIDDEN_CMD_H"
        } else if visCount > 0 {
            state = "VISIBLE"
        } else if minCount > 0 {
            state = "MINIMIZED_IN_DOCK"
        } else {
            state = "RUNNING_NO_WINDOWS"
        }

        return AppWindowSnapshot(
            appName: name,
            bundleId: bundleId,
            pid: pid,
            isRunning: !app.isTerminated,
            isFrontmost: isFront,
            isHidden: isHidden,
            state: state,
            visibleWindowCount: visCount,
            minimizedWindowCount: minCount,
            totalWindowCount: total,
            windows: summaries
        )
    }

    /// Inspects a named app (returning `NOT_RUNNING` cleanly if not open).
    func inspectAppState(appName: String) -> [String: Any] {
        guard let app = findRunningApp(named: appName) else {
            return [
                "app_name": appName,
                "bundle_id": "",
                "pid": 0,
                "is_running": false,
                "is_frontmost": false,
                "is_hidden": false,
                "state": "NOT_RUNNING",
                "visible_window_count": 0,
                "minimized_window_count": 0,
                "total_window_count": 0,
                "window_titles": [],
                "windows": []
            ]
        }
        return snapshot(for: app).toDict()
    }

    /// Lists all active desktop applications and their exact 5-state window classification.
    func listAllDesktopApps() -> [[String: Any]] {
        let qMap = quartzOnScreenWindowsByPid()
        let regularApps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && !$0.isTerminated
        }
        var list: [[String: Any]] = regularApps.map { snapshot(for: $0, quartzMap: qMap).toDict() }
        list.sort { a, b in
            let fa = (a["is_frontmost"] as? Bool) ?? false
            let fb = (b["is_frontmost"] as? Bool) ?? false
            if fa != fb { return fa }
            let va = (a["visible_window_count"] as? Int) ?? 0
            let vb = (b["visible_window_count"] as? Int) ?? 0
            if (va > 0) != (vb > 0) { return va > 0 }
            let na = (a["app_name"] as? String) ?? ""
            let nb = (b["app_name"] as? String) ?? ""
            return na.localizedCaseInsensitiveCompare(nb) == .orderedAscending
        }
        return list
    }

    // MARK: - Deterministic Window & App Lifecycle Operations

    func manageAppWindow(
        appName: String,
        action: String,
        foreground: Bool = true,
        bounds: CGRect? = nil,
        forceQuit: Bool = false
    ) -> [String: Any] {
        let act = action.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        // 1. QUIT: Never launch an app that isn't running, and use NSRunningApplication.terminate()
        //    so Chrome's "Hold Cmd+Q to Quit" never blocks termination!
        if act == "quit" || act == "quit_app" || act == "terminate" {
            guard let app = findRunningApp(named: appName) else {
                return [
                    "success": true,
                    "action": "quit",
                    "app_name": appName,
                    "state": "NOT_RUNNING",
                    "message": "'\(appName)' is already closed (not running)."
                ]
            }
            let realName = app.localizedName ?? appName
            _ = app.terminate()
            for _ in 0..<14 {
                if app.isTerminated { break }
                usleep(50_000)
            }
            if !app.isTerminated && forceQuit {
                _ = app.forceTerminate()
                usleep(120_000)
            }
            let stillAlive = !app.isTerminated && findRunningApp(named: realName) != nil
            return [
                "success": !stillAlive,
                "action": "quit",
                "app_name": realName,
                "state": stillAlive ? "VISIBLE" : "NOT_RUNNING",
                "message": stillAlive
                    ? "Requested '\(realName)' to quit, but it may have an unsaved-changes dialog open."
                    : "Quit '\(realName)' cleanly."
            ]
        }

        // 2. Locate or launch application for all other window operations
        var app = findRunningApp(named: appName)
        var launchedFresh = false
        if app == nil {
            if act == "minimize" || act == "hide" || act == "close_window" || act == "close_tab" {
                return [
                    "success": false,
                    "action": act,
                    "app_name": appName,
                    "state": "NOT_RUNNING",
                    "error": "'\(appName)' is not currently running."
                ]
            }
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            proc.arguments = foreground ? ["-a", appName] : ["-g", "-a", appName]
            do {
                try proc.run()
                proc.waitUntilExit()
                if proc.terminationStatus != 0 {
                    return [
                        "success": false,
                        "action": act,
                        "app_name": appName,
                        "state": "NOT_RUNNING",
                        "error": "Application '\(appName)' was not found on this Mac."
                    ]
                }
            } catch {
                return [
                    "success": false,
                    "action": act,
                    "app_name": appName,
                    "state": "NOT_RUNNING",
                    "error": error.localizedDescription
                ]
            }
            for _ in 0..<24 {
                usleep(75_000)
                if let found = findRunningApp(named: appName) {
                    app = found
                    launchedFresh = true
                    break
                }
            }
        }

        guard let runningApp = app else {
            return [
                "success": false,
                "action": act,
                "app_name": appName,
                "state": "NOT_RUNNING",
                "error": "Timed out waiting for '\(appName)' process to start."
            ]
        }

        let realName = runningApp.localizedName ?? appName
        let pid = runningApp.processIdentifier
        let axApp = AXUIElementCreateApplication(pid)

        switch act {
        case "hide":
            _ = runningApp.hide()
            usleep(100_000)
            var res = snapshot(for: runningApp).toDict()
            res["success"] = true
            res["action"] = act
            res["message"] = "Hid '\(realName)'."
            return res

        case "minimize":
            // Special handling when minimizing Tandem itself: miniaturize Control Deck window(s) directly while keeping HUD & menu bar active!
            if runningApp.bundleIdentifier == Bundle.main.bundleIdentifier {
                var minSelf = 0
                DispatchQueue.main.sync {
                    for w in NSApp.windows {
                        if w.title == "TandemOverlayHUD" || w.title == "TandemCommandConsole" { continue }
                        if w.isVisible && !w.isMiniaturized {
                            w.miniaturize(nil)
                            minSelf += 1
                        }
                    }
                }
                return [
                    "success": true,
                    "action": act,
                    "app_name": "Tandem",
                    "state": "MINIMIZED_IN_DOCK",
                    "visible_window_count": 0,
                    "minimized_window_count": max(1, minSelf),
                    "message": "Minimized Tandem Control Deck to the Dock (HUD & TNDM menu bar remain active)."
                ]
            }
            let wins = axStandardWindows(axApp)
            if wins.isEmpty {
                var res = snapshot(for: runningApp).toDict()
                res["success"] = false
                res["action"] = act
                res["error"] = "'\(realName)' is running with 0 open windows (nothing to minimize)."
                return res
            }
            var minimizedCount = 0
            for w in wins {
                let isMin = axBool(w, kAXMinimizedAttribute as String) ?? false
                if !isMin {
                    if AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, kCFBooleanTrue) == .success {
                        minimizedCount += 1
                    }
                    break
                }
            }
            usleep(140_000)
            var res = snapshot(for: runningApp).toDict()
            res["success"] = true
            res["action"] = act
            res["message"] = minimizedCount > 0
                ? "Minimized '\(realName)' window to the Dock."
                : "'\(realName)' windows were already minimized in the Dock."
            return res

        case "close_window":
            let wins = axStandardWindows(axApp).filter { !(axBool($0, kAXMinimizedAttribute as String) ?? false) }
            guard let frontWin = wins.first else {
                var res = snapshot(for: runningApp).toDict()
                res["success"] = false
                res["action"] = act
                res["error"] = "'\(realName)' has no visible window open to close (state: \(res["state"] ?? "UNKNOWN"))."
                return res
            }
            var closed = false
            var closeBtnRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(frontWin, kAXCloseButtonAttribute as CFString, &closeBtnRef) == .success,
               let closeBtn = closeBtnRef {
                closed = AXUIElementPerformAction(closeBtn as! AXUIElement, kAXPressAction as CFString) == .success
            }
            if !closed {
                runningApp.activate()
                usleep(80_000)
                _ = InputDriver.shared.pressHotkey("cmd+shift+w")
                closed = true
            }
            usleep(140_000)
            var res = snapshot(for: runningApp).toDict()
            res["success"] = closed
            res["action"] = act
            res["message"] = "Closed front window of '\(realName)' (remaining visible windows: \(res["visible_window_count"] ?? 0))."
            return res

        case "close_tab":
            let before = snapshot(for: runningApp)
            guard before.visibleWindowCount > 0 else {
                var res = before.toDict()
                res["success"] = false
                res["action"] = act
                res["error"] = "'\(realName)' has no visible window open (state: \(before.state))."
                return res
            }
            // Prefer exact "File > Close Tab" menu item first so we NEVER close a single-tab browser window by accident if Close Tab exists!
            let (menuOk, _) = AccessibilityMapper.shared.triggerMenuItem(appName: realName, menuPath: "File > Close Tab")
            if !menuOk {
                runningApp.activate()
                usleep(60_000)
                _ = InputDriver.shared.pressHotkey("cmd+w")
            }
            usleep(150_000)
            var res = snapshot(for: runningApp).toDict()
            res["success"] = true
            res["action"] = act
            res["message"] = "Closed active tab in '\(realName)' (visible windows: \(res["visible_window_count"] ?? 0))."
            return res

        case "reopen_closed_tab", "reopen_tab":
            // Ensure app is unhidden & active first, then trigger Reopen Closed Tab / Cmd+Shift+T (works even when 0 windows are open in Chrome!)
            if runningApp.isHidden { _ = runningApp.unhide() }
            runningApp.activate()
            usleep(100_000)
            let (m1, _) = AccessibilityMapper.shared.triggerMenuItem(appName: realName, menuPath: "File > Reopen Closed Tab")
            if !m1 {
                let (m2, _) = AccessibilityMapper.shared.triggerMenuItem(appName: realName, menuPath: "History > Reopen Last Closed Window")
                if !m2 {
                    _ = InputDriver.shared.pressHotkey("cmd+shift+t")
                }
            }
            usleep(240_000)
            var res = snapshot(for: runningApp).toDict()
            res["success"] = ((res["visible_window_count"] as? Int) ?? 0) > 0
            res["action"] = act
            res["message"] = "Reopened last closed tab/window in '\(realName)'."
            return res

        case "new_window":
            if runningApp.isHidden { _ = runningApp.unhide() }
            if foreground { runningApp.activate() }
            usleep(90_000)
            createNewWindowForRunningApp(runningApp, realName: realName)
            usleep(240_000)
            var res = snapshot(for: runningApp).toDict()
            res["success"] = ((res["visible_window_count"] as? Int) ?? 0) > 0
            res["action"] = act
            res["message"] = "Opened a new window in '\(realName)'."
            return res

        default:
            // "open_or_focus", "restore", "show", "maximize", "set_bounds"
            let preSnap = snapshot(for: runningApp)
            var recoverySteps: [String] = []
            if launchedFresh {
                recoverySteps.append("launched_app")
            }

            // Step A: Unhide if hidden via Cmd+H
            if runningApp.isHidden {
                _ = runningApp.unhide()
                recoverySteps.append("unhid_cmd_h")
                usleep(100_000)
            }

            // Step B: Unminimize if all windows are sitting in the Dock!
            let winsNow = axStandardWindows(axApp)
            let unminimizedWins = winsNow.filter { !(axBool($0, kAXMinimizedAttribute as String) ?? false) }
            let minimizedWins = winsNow.filter { axBool($0, kAXMinimizedAttribute as String) ?? false }

            if unminimizedWins.isEmpty && !minimizedWins.isEmpty {
                for mw in minimizedWins {
                    _ = AXUIElementSetAttributeValue(mw, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                    _ = AXUIElementPerformAction(mw, kAXRaiseAction as CFString)
                    recoverySteps.append("unminimized_from_dock")
                    break
                }
                usleep(180_000)
            }

            // Step C: CRITICAL — If app is running with ZERO windows (`RUNNING_NO_WINDOWS`, e.g. closed Chrome/Finder/TextEdit window)!
            let afterUnminSnap = snapshot(for: runningApp)
            if afterUnminSnap.totalWindowCount == 0 {
                // 1) Send macOS `reopen` AppleEvent via `/usr/bin/open -a`
                if let bundleURL = runningApp.bundleURL {
                    let reopenProc = Process()
                    reopenProc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                    reopenProc.arguments = foreground ? [bundleURL.path] : ["-g", bundleURL.path]
                    try? reopenProc.run()
                    reopenProc.waitUntilExit()
                }
                usleep(220_000)

                // 2) If STILL 0 windows, explicitly create a new window via Menu Bar or Cmd+N!
                if snapshot(for: runningApp).totalWindowCount == 0 {
                    if foreground { runningApp.activate() }
                    usleep(80_000)
                    createNewWindowForRunningApp(runningApp, realName: realName)
                    recoverySteps.append("created_missing_window")
                    usleep(260_000)
                } else {
                    recoverySteps.append("reopened_default_window")
                }
            }

            // Step D: Activate & Raise frontmost window
            if foreground {
                runningApp.activate()
                if let firstVisible = axStandardWindows(axApp).first(where: { !(axBool($0, kAXMinimizedAttribute as String) ?? false) }) {
                    _ = AXUIElementPerformAction(firstVisible, kAXRaiseAction as CFString)
                }
                usleep(80_000)
            }

            // Step E: Resize / position window if `maximize` or `set_bounds` requested
            if act == "maximize" || act == "set_bounds" {
                let targetRect: CGRect = {
                    if let b = bounds { return b }
                    let main = NSScreen.main
                    let full = main?.frame ?? CGRect(x: 0, y: 0, width: 1920, height: 1080)
                    let vis = main?.visibleFrame ?? full
                    // Convert AppKit bottom-left visibleFrame Y into Quartz/AX top-left Y!
                    let topY = full.maxY - vis.maxY
                    return CGRect(x: vis.minX, y: topY, width: vis.width, height: vis.height)
                }()

                let unmin = axStandardWindows(axApp).filter { !(axBool($0, kAXMinimizedAttribute as String) ?? false) }
                // When tiling/positioning an app that also has an auxiliary picker window (e.g. "Who's using Chrome?"),
                // auto-minimize the stray picker so it NEVER overlaps the other tiled half of the user's screen!
                if act == "set_bounds" && unmin.count > 1 {
                    let hasRealContent = unmin.contains { !Self.isAuxiliaryPickerTitle(axString($0, kAXTitleAttribute as String) ?? "") }
                    if hasRealContent {
                        for w in unmin where Self.isAuxiliaryPickerTitle(axString(w, kAXTitleAttribute as String) ?? "") {
                            _ = AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
                        }
                    }
                }

                if let targetWin = axStandardWindows(axApp).first(where: { !(axBool($0, kAXMinimizedAttribute as String) ?? false) }) {
                    var pt = targetRect.origin
                    var sz = targetRect.size
                    if let posVal = AXValueCreate(.cgPoint, &pt) {
                        _ = AXUIElementSetAttributeValue(targetWin, kAXPositionAttribute as CFString, posVal)
                    }
                    if let sizeVal = AXValueCreate(.cgSize, &sz) {
                        _ = AXUIElementSetAttributeValue(targetWin, kAXSizeAttribute as CFString, sizeVal)
                    }
                    if let posVal = AXValueCreate(.cgPoint, &pt) {
                        _ = AXUIElementSetAttributeValue(targetWin, kAXPositionAttribute as CFString, posVal)
                    }
                    recoverySteps.append(act == "maximize" ? "maximized_frame" : "positioned_frame")
                    usleep(80_000)
                }
            }

            let postSnap = snapshot(for: runningApp)
            var res = postSnap.toDict()
            res["previous_state"] = preSnap.state
            res["recovery_steps"] = recoverySteps
            res["action"] = act
            // Only report `success: true` when a real visible window actually exists on screen (or when background Split-Control launch succeeded)!
            let ok = postSnap.visibleWindowCount > 0 || !AccessibilityMapper.shared.checkPermission(prompt: false)
            res["success"] = ok
            let stepNote = recoverySteps.isEmpty ? "focused existing visible window" : recoverySteps.joined(separator: " -> ")
            res["message"] = ok
                ? "'\(realName)' is \(postSnap.state) (\(postSnap.visibleWindowCount) visible window(s), \(stepNote))."
                : "'\(realName)' is running (\(postSnap.state)) but still reports 0 visible windows."
            return res
        }
    }

    private func createNewWindowForRunningApp(_ app: NSRunningApplication, realName: String) {
        let candidateMenus = [
            "File > New Window",
            "File > New Finder Window",
            "File > New",
            "Window > New Window",
            "Shell > New Window"
        ]
        for path in candidateMenus {
            let (ok, _) = AccessibilityMapper.shared.triggerMenuItem(appName: realName, menuPath: path)
            if ok { return }
        }
        // Fallback to clean Cmd+N
        _ = InputDriver.shared.pressHotkey("cmd+n")
    }

    // MARK: - AX Window Helpers

    static func isAuxiliaryPickerTitle(_ title: String) -> Bool {
        let low = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return low.contains("who's using chrome")
            || low.contains("who’s using chrome")
            || low.contains("choose a profile")
    }

    private func axStandardWindows(_ axApp: AXUIElement) -> [AXUIElement] {
        var winRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &winRef) == .success,
              let list = winRef as? [AXUIElement] else {
            return []
        }
        let filtered = list.filter { w in
            let role = axString(w, kAXRoleAttribute as String) ?? ""
            guard role == "AXWindow" else { return false }
            let title = axString(w, kAXTitleAttribute as String) ?? ""
            if title == "TandemOverlayHUD" || title == "TandemCommandConsole" { return false }
            let rect = axFrame(w) ?? .zero
            return rect.width >= 50 && rect.height >= 40
        }
        return filtered.sorted { a, b in
            let aMin = axBool(a, kAXMinimizedAttribute as String) ?? false
            let bMin = axBool(b, kAXMinimizedAttribute as String) ?? false
            if aMin != bMin { return !aMin }
            let aAux = Self.isAuxiliaryPickerTitle(axString(a, kAXTitleAttribute as String) ?? "")
            let bAux = Self.isAuxiliaryPickerTitle(axString(b, kAXTitleAttribute as String) ?? "")
            if aAux != bAux { return !aAux }
            let fa = axFrame(a) ?? .zero
            let fb = axFrame(b) ?? .zero
            return (fa.width * fa.height) > (fb.width * fb.height)
        }
    }

    private func axString(_ el: AXUIElement, _ attr: String) -> String? {
        var val: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &val) == .success, let v = val else { return nil }
        return v as? String
    }

    private func axBool(_ el: AXUIElement, _ attr: String) -> Bool? {
        var val: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &val) == .success, let n = val as? NSNumber else { return nil }
        return n.boolValue
    }

    private func axFrame(_ el: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let pVal = posRef, let sVal = sizeRef else { return nil }
        var pt = CGPoint.zero
        var sz = CGSize.zero
        guard AXValueGetValue(pVal as! AXValue, .cgPoint, &pt),
              AXValueGetValue(sVal as! AXValue, .cgSize, &sz) else { return nil }
        return CGRect(origin: pt, size: sz)
    }
}
