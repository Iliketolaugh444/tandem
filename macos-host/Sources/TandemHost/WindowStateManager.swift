import Foundation
import AppKit
import CoreGraphics
import ApplicationServices

/// Resolution- & Multi-Monitor-Agnostic Quartz Display Geometry Engine.
/// Works identically across tiny 11" laptops (1280x720), Retina MacBooks, ultrawides, 65"-85" 4K/1080p TVs,
/// and multi-display setups (including negative X/Y display arrangements to the left/above the primary monitor).
enum DisplayGeometry {
    private static let lock = NSLock()
    private static var _lastCapturedDisplayID: CGDirectDisplayID = 0

    static func recordCapturedDisplay(_ id: CGDirectDisplayID) {
        guard id != 0 else { return }
        lock.lock()
        _lastCapturedDisplayID = id
        lock.unlock()
    }

    static func activeDisplayIDs() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else {
            return [CGMainDisplayID()]
        }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success, count > 0 else {
            return [CGMainDisplayID()]
        }
        return Array(ids.prefix(Int(count)))
    }

    static func quartzBounds(for displayID: CGDirectDisplayID) -> CGRect {
        let b = CGDisplayBounds(displayID)
        if b.width >= 320 && b.height >= 200 {
            return b
        }
        let mainB = CGDisplayBounds(CGMainDisplayID())
        return (mainB.width >= 320 && mainB.height >= 200) ? mainB : CGRect(x: 0, y: 0, width: 1920, height: 1080)
    }

    /// Union of ALL connected displays in Quartz top-left global coordinates (supports negative X/Y monitors & TVs!).
    static func allDisplaysUnionQuartzBounds() -> CGRect {
        let ids = activeDisplayIDs()
        guard let first = ids.first else {
            return CGRect(x: -10000, y: -10000, width: 20000, height: 20000)
        }
        var u = quartzBounds(for: first)
        for id in ids.dropFirst() {
            u = u.union(quartzBounds(for: id))
        }
        return u.insetBy(dx: -32, dy: -32)
    }

    static func displayID(containing quartzPoint: CGPoint) -> CGDirectDisplayID {
        for id in activeDisplayIDs() {
            if quartzBounds(for: id).contains(quartzPoint) {
                return id
            }
        }
        // Nearest display center fallback
        var bestID = CGMainDisplayID()
        var bestDist = Double.greatestFiniteMagnitude
        for id in activeDisplayIDs() {
            let b = quartzBounds(for: id)
            let d = hypot(Double(b.midX - quartzPoint.x), Double(b.midY - quartzPoint.y))
            if d < bestDist {
                bestDist = d
                bestID = id
            }
        }
        return bestID
    }

    static func activeTargetDisplayID(forApp app: NSRunningApplication? = nil) -> CGDirectDisplayID {
        if let targetApp = app {
            let snap = WindowStateManager.shared.snapshot(for: targetApp)
            if let w = snap.windows.first(where: { !$0.minimized }) {
                let center = CGPoint(x: CGFloat(w.x) + CGFloat(w.width) * 0.5, y: CGFloat(w.y) + CGFloat(w.height) * 0.5)
                return displayID(containing: center)
            }
        }
        if let front = NSWorkspace.shared.frontmostApplication,
           front.bundleIdentifier != Bundle.main.bundleIdentifier {
            let snap = WindowStateManager.shared.snapshot(for: front)
            if let w = snap.windows.first(where: { !$0.minimized }) {
                let center = CGPoint(x: CGFloat(w.x) + CGFloat(w.width) * 0.5, y: CGFloat(w.y) + CGFloat(w.height) * 0.5)
                return displayID(containing: center)
            }
        }
        if let mouseLoc = CGEvent(source: nil)?.location {
            return displayID(containing: mouseLoc)
        }
        return CGMainDisplayID()
    }

    static func lastCapturedOrActiveDisplayID() -> CGDirectDisplayID {
        lock.lock()
        let last = _lastCapturedDisplayID
        lock.unlock()
        if last != 0 && activeDisplayIDs().contains(last) {
            return last
        }
        return activeTargetDisplayID()
    }

    static func nsScreen(for displayID: CGDirectDisplayID) -> NSScreen? {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        return NSScreen.screens.first { scr in
            (scr.deviceDescription[key] as? NSNumber)?.uint32Value == displayID
        } ?? NSScreen.main ?? NSScreen.screens.first
    }

    /// Returns usable window-tiling bounds (excluding menu bar, notch & Dock) in Quartz top-left coordinates for `displayID`!
    static func quartzVisibleBounds(for displayID: CGDirectDisplayID) -> CGRect {
        let fullQ = quartzBounds(for: displayID)
        let primaryH = CGDisplayBounds(CGMainDisplayID()).height
        if Thread.isMainThread {
            if let scr = nsScreen(for: displayID) {
                let vis = scr.visibleFrame
                let qTopY = primaryH - vis.maxY
                return CGRect(x: vis.minX, y: qTopY, width: vis.width, height: vis.height)
            }
        } else {
            var computed: CGRect? = nil
            DispatchQueue.main.sync {
                if let scr = nsScreen(for: displayID) {
                    let vis = scr.visibleFrame
                    let qTopY = primaryH - vis.maxY
                    computed = CGRect(x: vis.minX, y: qTopY, width: vis.width, height: vis.height)
                }
            }
            if let c = computed { return c }
        }
        return CGRect(x: fullQ.minX, y: fullQ.minY + 28, width: fullQ.width, height: max(200, fullQ.height - 68))
    }

    static func normalize(point: CGPoint, in displayBounds: CGRect) -> (Int, Int) {
        let w = max(1.0, Double(displayBounds.width))
        let h = max(1.0, Double(displayBounds.height))
        let nx = max(0, min(999, Int(((Double(point.x - displayBounds.minX)) / w) * 1000.0)))
        let ny = max(0, min(999, Int(((Double(point.y - displayBounds.minY)) / h) * 1000.0)))
        return (nx, ny)
    }

    /// Scale-adaptive magnetic snap radius: tight on tiny 720p monitors (`36pt`), balanced on 1080p/1440p (`54pt`), generous on 4K TVs (`76pt`).
    static func adaptiveSnapRadius(for displayBounds: CGRect) -> CGFloat {
        return max(36.0, min(78.0, displayBounds.width * 0.028))
    }
}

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

    static let knownBrowserNamesLower: [String] = [
        "comet", "google chrome", "safari", "arc", "brave browser", "microsoft edge", "firefox", "vivaldi", "opera", "zen"
    ]

    static func isBrowserQuery(_ q: String) -> Bool {
        let low = q.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return low == "browser" || low == "the browser" || low == "web browser" || low == "chrome"
            || knownBrowserNamesLower.contains(low)
    }

    /// Finds any currently running browser (preferring frontmost, then visible windows, then minimized).
    func findAnyRunningBrowser() -> NSRunningApplication? {
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && !$0.isTerminated
        }
        let browsers = apps.filter { app in
            guard let nm = app.localizedName?.lowercased() else { return false }
            return Self.knownBrowserNamesLower.contains(nm)
        }
        if let front = browsers.first(where: { $0.isActive }) { return front }
        let qMap = quartzOnScreenWindowsByPid()
        if let vis = browsers.first(where: { !(qMap[$0.processIdentifier] ?? []).isEmpty && !$0.isHidden }) {
            return vis
        }
        return browsers.first
    }

    /// Finds a running regular application by exact name, fuzzy substring, or bundle identifier.
    func findRunningApp(named query: String) -> NSRunningApplication? {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return nil }
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && !$0.isTerminated }

        if needle == "browser" || needle == "the browser" || needle == "web browser" || needle == "auto_browser" {
            return findAnyRunningBrowser()
        }

        // 1. Exact localizedName match first (e.g. "Chrome" vs "Google Chrome")
        if let exact = apps.first(where: { $0.localizedName?.lowercased() == needle }) {
            return exact
        }
        // 2. Common alias & frequent voice-STT phonetic mishear mapping
        let aliases: [String: [String]] = [
            "chrome": ["google chrome"],
            "edge": ["microsoft edge"],
            "brave": ["brave browser"],
            "grokbot": ["grok bot"],
            "grok": ["grok bot"],
            "rockbot": ["grok bot"],
            "rock bot": ["grok bot"],
            "cockpit": ["grok bot"],
            "antigravity": ["antigravity"],
            "anti-gravity": ["antigravity"],
            "it gravity": ["antigravity"],
            "at the gravity": ["antigravity"],
            "tandem control": ["tandem"],
            "tandem control deck": ["tandem"],
            "control deck": ["tandem"],
            "complete control": ["tandem"],
            "telemcontrol": ["tandem"],
            "phantom": ["tandem"],
            "code": ["visual studio code", "code"],
            "vscode": ["visual studio code"]
        ]
        if let targets = aliases[needle] {
            for t in targets {
                if t == "tandem" {
                    return NSRunningApplication.current
                }
                if let hit = apps.first(where: { $0.localizedName?.lowercased() == t }) {
                    return hit
                }
            }
        }
        // 3. Substring match on localizedName or bundleIdentifier
        if let sub = apps.first(where: { app in
            (app.localizedName?.lowercased().contains(needle) == true) ||
            (app.bundleIdentifier?.lowercased().contains(needle) == true)
        }) {
            return sub
        }
        // 4. Universal Phonetic / Bigram Similarity Fallback across running apps (handles voice STT mishears on ANY app!)
        var bestApp: NSRunningApplication? = nil
        var bestScore: Double = 0.0
        for app in apps {
            guard let name = app.localizedName, !name.isEmpty else { continue }
            let s = Self.diceBigramSimilarity(needle, name.lowercased())
            if s >= 0.58 && s > bestScore {
                bestScore = s
                bestApp = app
            }
        }
        return bestApp
    }

    /// Universal character-bigram Dice similarity (`0.0..1.0`) for matching voice STT mishears against installed/running macOS apps.
    static func diceBigramSimilarity(_ aRaw: String, _ bRaw: String) -> Double {
        let a = Array(aRaw.filter { $0.isLetter || $0.isNumber })
        let b = Array(bRaw.filter { $0.isLetter || $0.isNumber })
        guard a.count >= 3 && b.count >= 3 else { return 0.0 }
        var aBigrams: [String: Int] = [:]
        for i in 0..<(a.count - 1) {
            let bg = "\(a[i])\(a[i + 1])"
            aBigrams[bg, default: 0] += 1
        }
        var overlap = 0
        for i in 0..<(b.count - 1) {
            let bg = "\(b[i])\(b[i + 1])"
            if let c = aBigrams[bg], c > 0 {
                overlap += 1
                aBigrams[bg] = c - 1
            }
        }
        return (2.0 * Double(overlap)) / Double((a.count - 1) + (b.count - 1))
    }

    /// Fuzzy-resolves an unlaunched app query against `/Applications` & `/System/Applications` when `/usr/bin/open -a` misses.
    private func resolveInstalledBundlePath(matching query: String) -> String? {
        let low = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard low.count >= 3 else { return nil }
        var bestPath: String? = nil
        var bestScore: Double = 0.0
        for dir in ["/Applications", "/System/Applications", "\(NSHomeDirectory())/Applications"] {
            guard let items = try? FileManager.default.contentsOfDirectory(atPath: dir) else { continue }
            for item in items where item.hasSuffix(".app") {
                let base = String(item.dropLast(4)).lowercased()
                if base == low || base.contains(low) {
                    return "\(dir)/\(item)"
                }
                let score = Self.diceBigramSimilarity(low, base)
                if score >= 0.58 && score > bestScore {
                    bestScore = score
                    bestPath = "\(dir)/\(item)"
                }
            }
        }
        return bestPath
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

        // CRITICAL FIX for Steam / SDL / CEF / cross-platform apps:
        // Many apps return `.success` with an empty `AXWindows` array (`summaries.isEmpty`) even while drawing real layer-0 Quartz windows!
        // Always fall back to Quartz `CGWindowListCopyWindowInfo` whenever `summaries.isEmpty && !isHidden`!
        if !usedAX || (summaries.isEmpty && !isHidden) {
            let qMap = quartzMap ?? quartzOnScreenWindowsByPid()
            if let qWins = qMap[pid], !qWins.isEmpty {
                summaries = qWins
            }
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
        forceQuit: Bool = false,
        windowTitle: String = ""
    ) -> [String: Any] {
        let act = action.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let winTitleNeedle = windowTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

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
            // Smart Browser Fallback: If user said "Minimize the browser" and model guessed "Google Chrome" while "Comet" or "Safari"
            // is the actual running browser, resolve immediately to the running browser on Try #1 instead of failing!
            if ["minimize", "hide", "close_window", "close_tab"].contains(act),
               Self.isBrowserQuery(appName),
               let activeBrowser = findAnyRunningBrowser() {
                app = activeBrowser
            } else if act == "minimize" || act == "hide" || act == "close_window" || act == "close_tab" {
                return [
                    "success": false,
                    "action": act,
                    "app_name": appName,
                    "state": "NOT_RUNNING",
                    "error": "'\(appName)' is not currently running."
                ]
            } else {
                let resolvedBundle = resolveInstalledBundlePath(matching: appName)
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                if let bundlePath = resolvedBundle {
                    proc.arguments = foreground ? [bundlePath] : ["-g", bundlePath]
                } else {
                    proc.arguments = foreground ? ["-a", appName] : ["-g", "-a", appName]
                }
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
                    usleep(50_000)
                    if let found = findRunningApp(named: appName) {
                        app = found
                        launchedFresh = true
                        break
                    }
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
                let curSnap = snapshot(for: runningApp)
                if curSnap.visibleWindowCount > 0 {
                    // Non-AX Quartz window (e.g. Steam / SDL): activate and send Cmd+M!
                    _ = forceActivateApp(runningApp, axApp: axApp)
                    _ = InputDriver.shared.pressHotkey("cmd+m")
                    usleep(90_000)
                    var res = snapshot(for: runningApp).toDict()
                    res["success"] = true
                    res["action"] = act
                    res["message"] = "Minimized '\(realName)' window to the Dock."
                    return res
                }
                var res = curSnap.toDict()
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
            usleep(60_000)
            var res = snapshot(for: runningApp).toDict()
            res["success"] = true
            res["action"] = act
            res["message"] = minimizedCount > 0
                ? "Minimized '\(realName)' window to the Dock."
                : "'\(realName)' windows were already minimized in the Dock."
            return res

        case "close_window":
            let unminWins = axStandardWindows(axApp).filter { !(axBool($0, kAXMinimizedAttribute as String) ?? false) }
            // Target specific named popup/window first (e.g. "Who's using Chrome?" / "Profile" / "Choose an account"),
            // otherwise close the ACTUAL frontmost/focused window of the app (NEVER burying a popup to close the main browser behind it!)
            let targetToClose: AXUIElement? = {
                if !winTitleNeedle.isEmpty, let hit = findMatchingWindow(in: unminWins, matching: winTitleNeedle) {
                    return hit
                }
                if let foc = focusedUnminimizedWindow(of: axApp) {
                    return foc
                }
                return unminWins.first
            }()
            guard let frontWin = targetToClose else {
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

            // Step C: CRITICAL — If app has 0 windows OR ONLY a tiny floating mini-widget (<500x260, like Grok Bot's 442x176 "Sand" bar
            // or a mini-player) when the user asked to open/restore/tile the main app, trigger LaunchServices `reopen` so the real workspace window opens!
            let afterUnminSnap = snapshot(for: runningApp)
            let hasFullWorkspaceWindow = afterUnminSnap.windows.contains { !$0.minimized && ($0.width >= 500 || $0.height >= 280) }
            let needsMainWorkspaceWindow = afterUnminSnap.totalWindowCount == 0
                || (!hasFullWorkspaceWindow && winTitleNeedle.isEmpty && ["open_or_focus", "restore", "maximize", "set_bounds"].contains(act))
            if needsMainWorkspaceWindow {
                // 1) Send macOS `reopen` AppleEvent via `/usr/bin/open -a`
                if let bundleURL = runningApp.bundleURL {
                    let reopenProc = Process()
                    reopenProc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                    reopenProc.arguments = foreground ? [bundleURL.path] : ["-g", bundleURL.path]
                    try? reopenProc.run()
                    reopenProc.waitUntilExit()
                }
                for _ in 0..<7 {
                    usleep(40_000)
                    let s = snapshot(for: runningApp)
                    if s.windows.contains(where: { !$0.minimized && ($0.width >= 500 || $0.height >= 280) }) { break }
                }

                // 2) If STILL 0 windows at all, force-activate app and explicitly create a new window via Menu Bar or Cmd+N!
                if snapshot(for: runningApp).totalWindowCount == 0 {
                    if foreground { _ = forceActivateApp(runningApp, axApp: axApp) }
                    usleep(40_000)
                    createNewWindowForRunningApp(runningApp, realName: realName)
                    recoverySteps.append("created_missing_window")
                    for _ in 0..<9 {
                        usleep(45_000)
                        if snapshot(for: runningApp).visibleWindowCount > 0 { break }
                    }
                } else {
                    recoverySteps.append("reopened_default_window")
                }
            }

            // Optional child/popup window match when user asked for a specific window title (e.g. "Bring Choose an account to the front")
            let unminAfter = axStandardWindows(axApp).filter { !(axBool($0, kAXMinimizedAttribute as String) ?? false) }
            let matchedPreferredWin: AXUIElement? = !winTitleNeedle.isEmpty ? findMatchingWindow(in: unminAfter, matching: winTitleNeedle) : nil

            // Step D: Deterministic Split-View Focus Transfer & Window Raise (preserving active popups / `matchedPreferredWin`!)
            if foreground {
                _ = forceActivateApp(runningApp, axApp: axApp, preferredWindow: matchedPreferredWin)
            }

            // Step E: Resize / position window if `maximize` or `set_bounds` requested (works on ANY monitor size or second TV!)
            if act == "maximize" || act == "set_bounds" {
                let dispID = DisplayGeometry.activeTargetDisplayID(forApp: runningApp)
                DisplayGeometry.recordCapturedDisplay(dispID)
                let targetRect: CGRect = bounds ?? DisplayGeometry.quartzVisibleBounds(for: dispID)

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
                    let visBounds = DisplayGeometry.quartzVisibleBounds(for: dispID)
                    var pt = targetRect.origin
                    var sz = targetRect.size
                    // Set size BEFORE position so macOS WindowServer shrinks wide windows prior to placing right-half origin!
                    if let sizeVal = AXValueCreate(.cgSize, &sz) {
                        _ = AXUIElementSetAttributeValue(targetWin, kAXSizeAttribute as CFString, sizeVal)
                    }
                    if let posVal = AXValueCreate(.cgPoint, &pt) {
                        _ = AXUIElementSetAttributeValue(targetWin, kAXPositionAttribute as CFString, posVal)
                    }
                    if let sizeVal = AXValueCreate(.cgSize, &sz) {
                        _ = AXUIElementSetAttributeValue(targetWin, kAXSizeAttribute as CFString, sizeVal)
                    }
                    usleep(35_000)
                    // Closed-Loop On-Screen Overhang Clamp:
                    // If an app enforces a minimum window width wider than `targetRect.width` (e.g. Chrome ~1100-1400px on a 1920px TV),
                    // read back the REAL frame and shift `origin.x` / `origin.y` inward so 0 pixels ever hang off the edge of the monitor!
                    if let actual = axFrame(targetWin) {
                        var clampedOrigin = actual.origin
                        var neededClamp = false
                        if actual.maxX > visBounds.maxX + 4.0 {
                            clampedOrigin.x = max(visBounds.minX, visBounds.maxX - actual.width)
                            neededClamp = true
                        }
                        if clampedOrigin.x < visBounds.minX - 4.0 {
                            clampedOrigin.x = visBounds.minX
                            neededClamp = true
                        }
                        if actual.maxY > visBounds.maxY + 4.0 {
                            clampedOrigin.y = max(visBounds.minY, visBounds.maxY - actual.height)
                            neededClamp = true
                        }
                        if clampedOrigin.y < visBounds.minY - 4.0 {
                            clampedOrigin.y = visBounds.minY
                            neededClamp = true
                        }
                        if neededClamp, let clampedVal = AXValueCreate(.cgPoint, &clampedOrigin) {
                            _ = AXUIElementSetAttributeValue(targetWin, kAXPositionAttribute as CFString, clampedVal)
                            usleep(20_000)
                        }
                    }
                    recoverySteps.append(act == "maximize" ? "maximized_frame" : "positioned_frame")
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

    /// Returns the exact `AXWindow` ancestor owning `element` so clicking inside a popup/dialog (like Google's `"Choose an account"` OAuth window!)
    /// raises THAT popup window rather than burying it behind the app's giant main window!
    func owningWindow(of element: AXUIElement) -> AXUIElement? {
        var winRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXWindowAttribute as CFString, &winRef) == .success,
           let w = winRef, CFGetTypeID(w) == AXUIElementGetTypeID() {
            return (w as! AXUIElement)
        }
        var cur = element
        for _ in 0..<36 {
            if (axString(cur, kAXRoleAttribute as String) ?? "") == "AXWindow" {
                return cur
            }
            var pRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(cur, kAXParentAttribute as CFString, &pRef) == .success,
               let p = pRef, CFGetTypeID(p) == AXUIElementGetTypeID() {
                cur = p as! AXUIElement
            } else {
                break
            }
        }
        return nil
    }

    private func focusedUnminimizedWindow(of axApp: AXUIElement) -> AXUIElement? {
        for attr in [kAXFocusedWindowAttribute as String, kAXMainWindowAttribute as String] {
            var wRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(axApp, attr as CFString, &wRef) == .success,
               let w = wRef, CFGetTypeID(w) == AXUIElementGetTypeID() {
                let win = w as! AXUIElement
                if (axString(win, kAXRoleAttribute as String) ?? "") == "AXWindow",
                   !(axBool(win, kAXMinimizedAttribute as String) ?? false) {
                    let t = axString(win, kAXTitleAttribute as String) ?? ""
                    if t != "TandemOverlayHUD" && t != "TandemCommandConsole" {
                        return win
                    }
                }
            }
        }
        return nil
    }

    private func findMatchingWindow(in windows: [AXUIElement], matching needleLow: String) -> AXUIElement? {
        if needleLow.contains("profile") {
            if let picker = windows.first(where: { Self.isAuxiliaryPickerTitle(axString($0, kAXTitleAttribute as String) ?? "") }) {
                return picker
            }
        }
        return windows.first(where: { w in
            let t = (axString(w, kAXTitleAttribute as String) ?? "").lowercased()
            return !t.isEmpty && t.contains(needleLow)
        })
    }

    /// Deterministically transfers macOS keyboard & frontmost window focus even in 50/50 split-view on macOS 14-26 (Tahoe),
    /// while strictly preserving Z-order of child popups/dialogs (`preferredWindow` or `focusedUnminimizedWindow`) so an OAuth
    /// `"Choose an account"` popup is NEVER buried behind a larger background browser window!
    @discardableResult
    func forceActivateApp(_ app: NSRunningApplication, axApp: AXUIElement? = nil, preferredWindow: AXUIElement? = nil) -> Bool {
        let targetPid = app.processIdentifier
        if app.isHidden {
            _ = app.unhide()
        }
        let ax = axApp ?? AXUIElementCreateApplication(targetPid)
        _ = AXUIElementSetAttributeValue(ax, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        let windowToRaise: AXUIElement? = preferredWindow
            ?? focusedUnminimizedWindow(of: ax)
            ?? axStandardWindows(ax).first(where: { !(axBool($0, kAXMinimizedAttribute as String) ?? false) })
        if let targetWin = windowToRaise {
            _ = AXUIElementPerformAction(targetWin, kAXRaiseAction as CFString)
            _ = AXUIElementSetAttributeValue(targetWin, kAXMainAttribute as CFString, kCFBooleanTrue)
            _ = AXUIElementSetAttributeValue(targetWin, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        }
        _ = app.activate()

        if NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPid {
            return true
        }
        for _ in 0..<5 {
            usleep(14_000)
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPid {
                return true
            }
        }

        // LaunchServices fallback (`open -a <bundle>`) when cooperative focus was blocked by another active text composer!
        if let bundleURL = app.bundleURL {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            proc.arguments = [bundleURL.path]
            try? proc.run()
            proc.waitUntilExit()
            for _ in 0..<6 {
                if NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPid {
                    if let targetWin = windowToRaise {
                        _ = AXUIElementPerformAction(targetWin, kAXRaiseAction as CFString)
                        _ = AXUIElementSetAttributeValue(targetWin, kAXMainAttribute as CFString, kCFBooleanTrue)
                    }
                    return true
                }
                usleep(15_000)
            }
        }
        return NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPid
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
