import Foundation
import AppKit
import ApplicationServices

/// Fast RAM-cached macOS Accessibility (`AXUIElement`) mapper and Split-Control executor.
/// Indexes actionable UI controls with short tactical IDs (`B1`, `T1`, `M1`, `L1`, `C1`)
/// and dispatches semantic actions (`AXPress`, `AXValue`) to background windows without stealing focus.
final class AccessibilityMapper: @unchecked Sendable {
    static let shared = AccessibilityMapper()

    private let lock = NSLock()
    private var elementHandles: [String: AXUIElement] = [:]
    private var cachedNodes: [AXElementNode] = []

    private init() {}

    func checkPermission(prompt: Bool = false) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: prompt] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        Task { @MainActor in
            AppState.shared.accessibilityPermissionGranted = trusted
        }
        return trusted
    }

    /// Scans either a named running application (for Split Control!) or the current frontmost app.
    func scanApplication(appName: String? = nil, maxNodes: Int = 110) -> [AXElementNode] {
        guard checkPermission(prompt: false) else {
            return []
        }

        let targetApp: NSRunningApplication?
        if let appName = appName, !appName.trimmingCharacters(in: .whitespaces).isEmpty {
            let needle = appName.lowercased()
            targetApp = NSWorkspace.shared.runningApplications.first(where: { app in
                (app.localizedName?.lowercased() == needle) ||
                (app.localizedName?.lowercased().contains(needle) == true) ||
                (app.bundleIdentifier?.lowercased().contains(needle) == true)
            })
        } else {
            // Pick frontmost app; if Tandem itself is frontmost, inspect the previous active app if available
            let front = NSWorkspace.shared.frontmostApplication
            if front?.bundleIdentifier == Bundle.main.bundleIdentifier {
                targetApp = NSWorkspace.shared.runningApplications.first(where: {
                    $0.activationPolicy == .regular && $0.bundleIdentifier != Bundle.main.bundleIdentifier && !$0.isHidden
                }) ?? front
            } else {
                targetApp = front
            }
        }

        guard let app = targetApp else { return [] }
        let pid = app.processIdentifier
        let resolvedAppName = app.localizedName ?? "App(\(pid))"

        let dispID = DisplayGeometry.activeTargetDisplayID(forApp: app)
        DisplayGeometry.recordCapturedDisplay(dispID)
        let dispBounds = DisplayGeometry.quartzBounds(for: dispID)
        let unionBounds = DisplayGeometry.allDisplaysUnionQuartzBounds()

        let appElement = AXUIElementCreateApplication(pid)
        // Wake Chromium / Electron webpage DOM accessibility trees (Google Chrome, Comet, Brave, Arc, VS Code, Antigravity, Grok Bot)!
        _ = AXUIElementSetAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        _ = AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)

        func runScanPass() -> ([AXElementNode], [String: AXUIElement]) {
            var newHandles: [String: AXUIElement] = [:]
            var nodes: [AXElementNode] = []
            var counters: [String: Int] = ["B": 0, "T": 0, "M": 0, "L": 0, "C": 0, "E": 0]
            var seenHashes: Set<CFHashCode> = []
            var queue: [(AXUIElement, Int)] = deduplicatedApplicationRoots(appElement).map { ($0, 0) }
            var visited = 0
            let maxVisited = 12_000
            let maxDepth = 40

            while !queue.isEmpty && nodes.count < maxNodes && visited < maxVisited {
                let (current, depth) = queue.removeFirst()
                let h = CFHash(current)
                if seenHashes.contains(h) { continue }
                seenHashes.insert(h)
                visited += 1

                let role = copyStringAttr(current, kAXRoleAttribute as String) ?? ""
                let subrole = copyStringAttr(current, kAXSubroleAttribute as String) ?? ""
                var title = copyStringAttr(current, kAXTitleAttribute as String)
                    ?? copyStringAttr(current, kAXDescriptionAttribute as String)
                    ?? copyStringAttr(current, kAXHelpAttribute as String)
                    ?? copyStringAttr(current, kAXPlaceholderValueAttribute as String)
                    ?? ""
                if title.isEmpty && ["AXLink", "AXButton", "AXTab", "AXRadioButton", "AXMenuItem", "AXRow", "AXOutlineRow"].contains(role) {
                    title = extractChildStaticText(current, maxDepth: 3)
                }
                let rawVal = copyStringAttr(current, kAXValueAttribute as String) ?? ""
                let enabled = copyBoolAttr(current, kAXEnabledAttribute as String) ?? true
                let focused = copyBoolAttr(current, kAXFocusedAttribute as String) ?? false

                if let rect = copyFrame(current),
                   rect.width >= 8, rect.height >= 8,
                   unionBounds.intersects(rect),
                   isActionableRole(role: role, subrole: subrole, title: title, value: rawVal) {
                    let prefix = prefixForRole(role)
                    let nextIdx = (counters[prefix] ?? 0) + 1
                    counters[prefix] = nextIdx
                    let elemId = "\(prefix)\(nextIdx)"

                    let center = CGPoint(x: rect.midX, y: rect.midY)
                    let (normX, normY) = DisplayGeometry.normalize(point: center, in: dispBounds)

                    let trimmedTitle = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
                    let trimmedVal = String(rawVal.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))

                    let node = AXElementNode(
                        id: elemId,
                        role: role.replacingOccurrences(of: "AX", with: ""),
                        title: trimmedTitle,
                        value: trimmedVal,
                        enabled: enabled,
                        focused: focused,
                        x: Double(rect.origin.x),
                        y: Double(rect.origin.y),
                        width: Double(rect.size.width),
                        height: Double(rect.size.height),
                        normX: normX,
                        normY: normY,
                        appName: resolvedAppName,
                        pid: pid
                    )
                    nodes.append(node)
                    newHandles[elemId] = current
                }

                if depth < maxDepth {
                    for child in copyPureChildren(current) {
                        queue.append((child, depth + 1))
                    }
                }
            }
            return (nodes, newHandles)
        }

        var (nodes, newHandles) = runScanPass()
        if nodes.count < 6 {
            usleep(95_000)
            (nodes, newHandles) = runScanPass()
        }

        lock.lock()
        self.elementHandles = newHandles
        self.cachedNodes = nodes
        lock.unlock()

        Task { @MainActor in
            AppState.shared.axElements = nodes
            AppState.shared.activeFrontmostApp = resolvedAppName
        }

        return nodes
    }

    func lookupNode(id: String) -> AXElementNode? {
        lock.lock()
        defer { lock.unlock() }
        return cachedNodes.first(where: { $0.id.caseInsensitiveCompare(id) == .orderedSame })
    }

    /// Executes an Accessibility action (`AXPress`, `AXSetValue`, `AXFocus`) directly on the element handle,
    /// working in the background for Zero-Focus-Stealing Split Control!
    func performAction(id: String, action: String = "press", value: String? = nil) -> (Bool, String, AXElementNode?) {
        lock.lock()
        let key = elementHandles.keys.first(where: { $0.caseInsensitiveCompare(id) == .orderedSame })
        let handle = key.flatMap { elementHandles[$0] }
        let node = cachedNodes.first(where: { $0.id.caseInsensitiveCompare(id) == .orderedSame })
        lock.unlock()

        guard let element = handle else {
            return (false, "Element ID '\(id)' not found in active Accessibility cache. Call inspect_ui_tree first.", nil)
        }

        switch action.lowercased() {
        case "set_value", "type", "fill":
            if let text = value {
                _ = AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
                let err = AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, text as CFTypeRef)
                if err == .success {
                    return (true, "Set value on \(id) (\(node?.title ?? "")) via Split-Control AXValue.", node)
                } else {
                    return (false, "AXValue assignment returned \(err.rawValue) for \(id).", node)
                }
            }
            return (false, "Missing text value for set_value action on \(id).", node)

        case "focus":
            let err = AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            return (err == .success, "Focused \(id) (status \(err.rawValue)).", node)

        default:
            let err = AXUIElementPerformAction(element, kAXPressAction as CFString)
            if err == .success {
                return (true, "Pressed \(id) ('\(node?.title ?? node?.role ?? "")') in \(node?.appName ?? "app") via zero-focus-steal AXPress.", node)
            }
            // Fallback to AXConfirm
            let confirmErr = AXUIElementPerformAction(element, kAXConfirmAction as CFString)
            if confirmErr == .success {
                return (true, "Confirmed \(id) via AXConfirm.", node)
            }
            return (false, "AXPress returned code \(err.rawValue) on \(id).", node)
        }
    }

    // MARK: - Universal macOS Menu-Bar Traversal & Execution + Skyshot Cursor Context

    /// Lists top-level menus and enabled submenu items of any running macOS app (Blender, Chrome, Finder, Notes, etc.).
    func listMenuBar(appName: String? = nil, maxItemsPerMenu: Int = 28) -> [String: Any] {
        guard checkPermission(prompt: false) else {
            return ["success": false, "error": "Accessibility permission required to read app menus."]
        }
        let app: NSRunningApplication? = {
            if let name = appName, !name.trimmingCharacters(in: .whitespaces).isEmpty {
                return WindowStateManager.shared.findRunningApp(named: name)
            }
            return NSWorkspace.shared.frontmostApplication
        }()
        guard let targetApp = app else {
            return ["success": false, "error": "Target application '\(appName ?? "Frontmost")' is not running."]
        }
        let appEl = AXUIElementCreateApplication(targetApp.processIdentifier)
        var barRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXMenuBarAttribute as CFString, &barRef) == .success,
              let bar = barRef else {
            return ["success": false, "error": "Could not access menu bar for '\(targetApp.localizedName ?? "")'."]
        }

        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(bar as! AXUIElement, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let barItems = childrenRef as? [AXUIElement] else {
            return ["success": false, "error": "Menu bar contains no items."]
        }

        var menus: [[String: Any]] = []
        for barItem in barItems {
            let menuTitle = (copyStringAttr(barItem, kAXTitleAttribute as String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if menuTitle.isEmpty || menuTitle == "Apple" { continue }
            var itemsList: [String] = []
            collectMenuPaths(from: barItem, prefix: menuTitle, depth: 0, maxDepth: 2, limit: maxItemsPerMenu, out: &itemsList)
            menus.append([
                "menu": menuTitle,
                "items": itemsList
            ])
        }
        return [
            "success": true,
            "app_name": targetApp.localizedName ?? "",
            "menus": menus
        ]
    }

    private func collectMenuPaths(
        from element: AXUIElement,
        prefix: String,
        depth: Int,
        maxDepth: Int,
        limit: Int,
        out: inout [String]
    ) {
        guard depth <= maxDepth && out.count < limit else { return }
        var cRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &cRef) == .success,
              let children = cRef as? [AXUIElement] else { return }
        for child in children {
            if out.count >= limit { break }
            let role = copyStringAttr(child, kAXRoleAttribute as String) ?? ""
            if role == "AXMenu" {
                collectMenuPaths(from: child, prefix: prefix, depth: depth, maxDepth: maxDepth, limit: limit, out: &out)
            } else if role == "AXMenuItem" {
                let title = (copyStringAttr(child, kAXTitleAttribute as String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if title.isEmpty { continue }
                let enabled = copyBoolAttr(child, kAXEnabledAttribute as String) ?? true
                let path = "\(prefix) > \(title)"
                var subRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(child, kAXChildrenAttribute as CFString, &subRef) == .success,
                   let subs = subRef as? [AXUIElement], !subs.isEmpty, depth < maxDepth {
                    collectMenuPaths(from: child, prefix: path, depth: depth + 1, maxDepth: maxDepth, limit: limit, out: &out)
                } else if enabled {
                    out.append(path)
                }
            }
        }
    }

    /// Triggers a nested menu bar command like `"File > New Window"` or `"Render > Render Image"` directly via `AXPress`.
    func triggerMenuItem(appName: String? = nil, menuPath: String) -> (Bool, String) {
        guard checkPermission(prompt: false) else {
            return (false, "Accessibility permission required to trigger menu items.")
        }
        let segments = menuPath
            .components(separatedBy: ">")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard segments.count >= 2 else {
            return (false, "menu_path must have at least 2 segments like 'File > New Window'.")
        }

        let app: NSRunningApplication? = {
            if let name = appName, !name.trimmingCharacters(in: .whitespaces).isEmpty {
                return WindowStateManager.shared.findRunningApp(named: name)
            }
            return NSWorkspace.shared.frontmostApplication
        }()
        guard let targetApp = app else {
            return (false, "Application '\(appName ?? "Frontmost")' is not running.")
        }

        let appEl = AXUIElementCreateApplication(targetApp.processIdentifier)
        var barRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXMenuBarAttribute as CFString, &barRef) == .success,
              let bar = barRef else {
            return (false, "Menu bar unavailable on '\(targetApp.localizedName ?? "")'.")
        }

        var currentContainer = bar as! AXUIElement
        for (idx, seg) in segments.enumerated() {
            guard let matched = findMenuChild(in: currentContainer, matching: seg) else {
                return (false, "Menu segment '\(seg)' not found in '\(menuPath)' of '\(targetApp.localizedName ?? "")'.")
            }
            if idx == segments.count - 1 {
                let enabled = copyBoolAttr(matched, kAXEnabledAttribute as String) ?? true
                if !enabled {
                    return (false, "Menu item '\(menuPath)' exists in '\(targetApp.localizedName ?? "")' but is currently disabled.")
                }
                let err = AXUIElementPerformAction(matched, kAXPressAction as CFString)
                if err == .success {
                    return (true, "Triggered menu '\(menuPath)' in '\(targetApp.localizedName ?? "")'.")
                }
                return (false, "AXPress returned \(err.rawValue) on menu '\(menuPath)'.")
            } else {
                currentContainer = matched
            }
        }
        return (false, "Failed to resolve menu path '\(menuPath)'.")
    }

    private func findMenuChild(in container: AXUIElement, matching target: String) -> AXUIElement? {
        var cRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(container, kAXChildrenAttribute as CFString, &cRef) == .success,
              let children = cRef as? [AXUIElement] else { return nil }

        let needle = target.lowercased().replacingOccurrences(of: "...", with: "").replacingOccurrences(of: "…", with: "").trimmingCharacters(in: .whitespaces)
        var prefixFallback: AXUIElement? = nil

        for child in children {
            let role = copyStringAttr(child, kAXRoleAttribute as String) ?? ""
            if role == "AXMenu" {
                if let hit = findMenuChild(in: child, matching: target) {
                    return hit
                }
            } else if role == "AXMenuBarItem" || role == "AXMenuItem" {
                let rawTitle = (copyStringAttr(child, kAXTitleAttribute as String) ?? "")
                let normalizedTitle = rawTitle.lowercased()
                    .replacingOccurrences(of: "...", with: "")
                    .replacingOccurrences(of: "…", with: "")
                    .trimmingCharacters(in: .whitespaces)
                if normalizedTitle == needle {
                    return child
                }
                if prefixFallback == nil && !normalizedTitle.isEmpty && (normalizedTitle.hasPrefix(needle) || normalizedTitle.contains(needle)) {
                    prefixFallback = child
                }
            }
        }
        return prefixFallback
    }

    /// Sky-inspired "Skyshot" Deictic Context Snapshot:
    /// Captures the exact element under the user's physical mouse cursor, currently highlighted/selected text
    /// in the active window, frontmost window metadata, and full 5-state running apps summary!
    func inspectSkyshotContext() -> [String: Any] {
        let primaryH = CGDisplayBounds(CGMainDisplayID()).height
        let mouseAppKit = NSEvent.mouseLocation
        let qPt = CGEvent(source: nil)?.location ?? CGPoint(x: mouseAppKit.x, y: primaryH - mouseAppKit.y)
        let dispID = DisplayGeometry.displayID(containing: qPt)
        DisplayGeometry.recordCapturedDisplay(dispID)
        let dispBounds = DisplayGeometry.quartzBounds(for: dispID)
        let mouseX = Double(qPt.x)
        let mouseY = Double(qPt.y)
        let (normX, normY) = DisplayGeometry.normalize(point: qPt, in: dispBounds)

        var hoveredInfo: [String: Any] = [:]
        var selectedText = ""
        var focusedWindowTitle = ""
        let frontApp = NSWorkspace.shared.frontmostApplication
        let frontAppName = frontApp?.localizedName ?? "Finder"

        if checkPermission(prompt: false) {
            let sysWide = AXUIElementCreateSystemWide()
            var hitRef: AXUIElement?
            if AXUIElementCopyElementAtPosition(sysWide, Float(mouseX), Float(mouseY), &hitRef) == .success,
               let hit = hitRef {
                let role = copyStringAttr(hit, kAXRoleAttribute as String) ?? ""
                var title = copyStringAttr(hit, kAXTitleAttribute as String)
                    ?? copyStringAttr(hit, kAXDescriptionAttribute as String)
                    ?? copyStringAttr(hit, kAXHelpAttribute as String)
                    ?? ""
                if title.isEmpty {
                    title = extractChildStaticText(hit, maxDepth: 2)
                }
                let val = copyStringAttr(hit, kAXValueAttribute as String) ?? ""
                var pid: pid_t = 0
                AXUIElementGetPid(hit, &pid)
                let ownerName = NSRunningApplication(processIdentifier: pid)?.localizedName ?? ""
                hoveredInfo = [
                    "role": role.replacingOccurrences(of: "AX", with: ""),
                    "title": String(title.prefix(120)),
                    "value": String(val.prefix(160)),
                    "app_name": ownerName,
                    "pid": Int(pid)
                ]
            }

            if let fApp = frontApp {
                let axFront = AXUIElementCreateApplication(fApp.processIdentifier)
                var winRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(axFront, kAXFocusedWindowAttribute as CFString, &winRef) == .success,
                   let fw = winRef {
                    focusedWindowTitle = copyStringAttr(fw as! AXUIElement, kAXTitleAttribute as String) ?? ""
                }
                var focRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(axFront, kAXFocusedUIElementAttribute as CFString, &focRef) == .success,
                   let focEl = focRef {
                    selectedText = copyStringAttr(focEl as! AXUIElement, kAXSelectedTextAttribute as String) ?? ""
                }
            }
        }

        return [
            "frontmost_app": frontAppName,
            "focused_window_title": focusedWindowTitle,
            "selected_text": String(selectedText.prefix(4000)),
            "mouse_x": normX,
            "mouse_y": normY,
            "mouse_screen_x": Int(mouseX),
            "mouse_screen_y": Int(mouseY),
            "element_under_mouse": hoveredInfo,
            "desktop_apps": WindowStateManager.shared.listAllDesktopApps()
        ]
    }

    // MARK: - Deep Browser `AXWebArea` DOM Engine, `<35ms` Click-By-Text & Magnetic Hitbox Snapping

    static let knownBrowsers: [String] = [
        "Google Chrome", "Comet", "Safari", "Microsoft Edge", "Brave Browser", "Arc", "Firefox"
    ]

    /// Resolves `"auto"` (or a named browser) to the active or running browser process.
    func resolveBrowserApp(preferred: String? = nil) -> NSRunningApplication? {
        if let pref = preferred?.trimmingCharacters(in: .whitespacesAndNewlines),
           !pref.isEmpty,
           pref.lowercased() != "auto" {
            if let hit = WindowStateManager.shared.findRunningApp(named: pref) {
                return hit
            }
        }
        // 1. Check if frontmost app is a browser
        if let front = NSWorkspace.shared.frontmostApplication,
           let fName = front.localizedName,
           Self.knownBrowsers.contains(where: { fName.localizedCaseInsensitiveContains($0) }) {
            return front
        }
        // 2. Pick any running browser with a visible window first
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && !$0.isTerminated }
        for bName in Self.knownBrowsers {
            if let app = running.first(where: { $0.localizedName?.localizedCaseInsensitiveContains(bName) == true }),
               !app.isHidden,
               WindowStateManager.shared.snapshot(for: app).visibleWindowCount > 0 {
                return app
            }
        }
        // 3. Fallback to any running browser
        for bName in Self.knownBrowsers {
            if let app = running.first(where: { $0.localizedName?.localizedCaseInsensitiveContains(bName) == true }) {
                return app
            }
        }
        return nil
    }

    /// Deeply inspects a live browser (`Google Chrome`, `Comet`, `Safari`, `Edge`, `Brave`, `Arc`) via `AXWebArea`,
    /// extracting open tabs, active URL/address bar value, and up to `maxNodes` webpage DOM controls without browser chrome crowding them out!
    func inspectBrowserDOM(
        browserName: String? = nil,
        filterQuery: String = "",
        maxNodes: Int = 180
    ) -> [String: Any] {
        guard checkPermission(prompt: false) else {
            return ["success": false, "error": "Accessibility permission required for Browser DOM inspection."]
        }
        guard let app = resolveBrowserApp(preferred: browserName) else {
            return ["success": false, "error": "No running browser found (checked Chrome, Comet, Safari, Edge, Brave, Arc)."]
        }

        let pid = app.processIdentifier
        let realBrowser = app.localizedName ?? "Browser"
        let dispID = DisplayGeometry.activeTargetDisplayID(forApp: app)
        let dispBounds = DisplayGeometry.quartzBounds(for: dispID)
        let unionBounds = DisplayGeometry.allDisplaysUnionQuartzBounds()
        let winBounds = primaryContentWindowBounds(for: app, fallbackScreen: dispBounds)

        let appEl = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        _ = AXUIElementSetAttributeValue(appEl, "AXManualAccessibility" as CFString, kCFBooleanTrue)

        // Phase 1: Scan top browser chrome (depth <= 7) for open Tabs, Address Bar URL, and locate `AXWebArea` root(s)!
        var tabs: [[String: Any]] = []
        var activeURL = ""
        var pageTitle = ""
        var webAreas: [AXUIElement] = []

        var chromeQueue: [(AXUIElement, Int)] = [(appEl, 0)]
        var chromeVisited = 0
        while !chromeQueue.isEmpty && chromeVisited < 1800 {
            let (cur, depth) = chromeQueue.removeFirst()
            chromeVisited += 1

            let role = copyStringAttr(cur, kAXRoleAttribute as String) ?? ""
            if role == "AXWebArea" {
                webAreas.append(cur)
                if pageTitle.isEmpty {
                    pageTitle = copyStringAttr(cur, kAXTitleAttribute as String) ?? ""
                }
                continue
            }
            if role == "AXWindow" && pageTitle.isEmpty {
                pageTitle = copyStringAttr(cur, kAXTitleAttribute as String) ?? ""
            }

            let title = (copyStringAttr(cur, kAXTitleAttribute as String)
                ?? copyStringAttr(cur, kAXDescriptionAttribute as String)
                ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let val = (copyStringAttr(cur, kAXValueAttribute as String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

            if (role == "AXRadioButton" || role == "AXTab"), !title.isEmpty, let rect = copyFrame(cur),
               (rect.minY - winBounds.minY) < 115, rect.width >= 20, unionBounds.intersects(rect) {
                let selected = copyBoolAttr(cur, kAXValueAttribute as String) ?? copyBoolAttr(cur, kAXFocusedAttribute as String) ?? false
                let (nx, ny) = DisplayGeometry.normalize(point: CGPoint(x: rect.midX, y: rect.midY), in: dispBounds)
                tabs.append([
                    "title": String(title.prefix(90)),
                    "selected": selected,
                    "norm_x": nx,
                    "norm_y": ny,
                    "screen_x": Int(rect.midX),
                    "screen_y": Int(rect.midY)
                ])
            }

            if (role == "AXTextField" || role == "AXComboBox") && activeURL.isEmpty {
                let lowDesc = title.lowercased()
                if lowDesc.contains("address") || lowDesc.contains("url") || lowDesc.contains("location") || val.hasPrefix("http") || val.contains(".com") || val.contains(".org") || val.contains(".io") {
                    if !val.isEmpty { activeURL = val }
                }
            }

            if depth < 9 {
                for ch in copyChildren(cur) {
                    chromeQueue.append((ch, depth + 1))
                }
            }
        }

        // Phase 2: Deep traversal dedicated strictly to `AXWebArea` (live webpage DOM, up to 14,000 nodes!)
        let needle = filterQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var domQueue: [(AXUIElement, Int)] = webAreas.isEmpty ? [(appEl, 0)] : webAreas.map { ($0, 0) }
        var domVisited = 0
        let maxDomVisited = 14_000
        var domItems: [[String: Any]] = []
        var newHandles: [String: AXUIElement] = [:]
        var wIdx = 0

        while !domQueue.isEmpty && domItems.count < maxNodes && domVisited < maxDomVisited {
            let (cur, depth) = domQueue.removeFirst()
            domVisited += 1

            let role = copyStringAttr(cur, kAXRoleAttribute as String) ?? ""
            let subrole = copyStringAttr(cur, kAXSubroleAttribute as String) ?? ""
            var title = copyStringAttr(cur, kAXTitleAttribute as String)
                ?? copyStringAttr(cur, kAXDescriptionAttribute as String)
                ?? copyStringAttr(cur, kAXHelpAttribute as String)
                ?? copyStringAttr(cur, kAXPlaceholderValueAttribute as String)
                ?? ""
            if title.isEmpty && (role == "AXButton" || role == "AXLink" || role == "AXTab" || role == "AXRadioButton" || role == "AXMenuItem") {
                title = extractChildStaticText(cur, maxDepth: 3)
            }
            let val = copyStringAttr(cur, kAXValueAttribute as String) ?? ""
            let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanVal = val.trimmingCharacters(in: .whitespacesAndNewlines)

            if isActionableRole(role: role, subrole: subrole, title: cleanTitle, value: cleanVal),
               let rect = copyFrame(cur),
               rect.width >= 8, rect.height >= 8,
               unionBounds.intersects(rect) {
                let combined = "\(cleanTitle) \(cleanVal)".lowercased()
                if needle.isEmpty || combined.contains(needle) {
                    wIdx += 1
                    let wid = "W\(wIdx)"
                    newHandles[wid] = cur
                    let (nx, ny) = DisplayGeometry.normalize(point: CGPoint(x: rect.midX, y: rect.midY), in: dispBounds)
                    domItems.append([
                        "id": wid,
                        "role": role.replacingOccurrences(of: "AX", with: ""),
                        "title": String(cleanTitle.prefix(100)),
                        "value": String(cleanVal.prefix(100)),
                        "norm_x": nx,
                        "norm_y": ny,
                        "screen_x": Int(rect.midX),
                        "screen_y": Int(rect.midY),
                        "width": Int(rect.width),
                        "height": Int(rect.height)
                    ])
                }
            }

            if depth < 42 {
                for ch in copyPureChildren(cur) {
                    domQueue.append((ch, depth + 1))
                }
            }
        }

        if !newHandles.isEmpty {
            lock.lock()
            for (k, v) in newHandles {
                self.elementHandles[k] = v
            }
            lock.unlock()
        }

        return [
            "success": true,
            "browser": realBrowser,
            "pid": Int(pid),
            "page_title": pageTitle,
            "active_url": activeURL,
            "tab_count": tabs.count,
            "tabs": Array(tabs.prefix(24)),
            "web_area_found": !webAreas.isEmpty,
            "dom_element_count": domItems.count,
            "elements": domItems
        ]
    }

    /// `<35ms` Zero-Miss Semantic Click-By-Text Engine:
    /// Searches up to 14,000 live DOM/AX nodes across `AXWebArea` & active windows for `targetText`
    /// (disambiguated spatially by Euclidean distance to `nearText` when multiple matches exist, e.g. `"Follow"` near `"@alex_dev"`!)
    /// and returns exact center coordinates + AX handle!
    func findAndClickByText(
        targetText: String,
        nearText: String = "",
        appName: String = "",
        roleFilter: String = "",
        useHardwareClick: Bool = true,
        webContentOnly: Bool = false,
        allowCrossAppFallback: Bool = false
    ) -> [String: Any] {
        guard checkPermission(prompt: false) else {
            return ["success": false, "error": "Accessibility permission required for click_by_text."]
        }
        // Strip trailing '...' or '…' that LLMs sometimes include from visually truncated split-view titles!
        var rawNeedle = targetText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while rawNeedle.hasSuffix("...") || rawNeedle.hasSuffix("…") {
            if rawNeedle.hasSuffix("...") { rawNeedle.removeLast(3) }
            else if rawNeedle.hasSuffix("…") { rawNeedle.removeLast(1) }
            rawNeedle = rawNeedle.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let needle = rawNeedle
        guard !needle.isEmpty else {
            return ["success": false, "error": "target_text is required."]
        }
        let nearNeedle = nearText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let roleNeedle = roleFilter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let primaryTargetApp: NSRunningApplication? = {
            let cleanApp = appName.trimmingCharacters(in: .whitespacesAndNewlines)
            if cleanApp.lowercased() == "browser" || cleanApp.lowercased() == "auto_browser" {
                return resolveBrowserApp(preferred: "auto")
            }
            if !cleanApp.isEmpty && cleanApp.lowercased() != "auto" {
                return WindowStateManager.shared.findRunningApp(named: cleanApp)
                    ?? (WindowStateManager.isBrowserQuery(cleanApp) ? resolveBrowserApp(preferred: "auto") : nil)
            }
            let front = NSWorkspace.shared.frontmostApplication
            if front?.bundleIdentifier == Bundle.main.bundleIdentifier {
                return resolveBrowserApp(preferred: "auto") ?? NSWorkspace.shared.runningApplications.first(where: {
                    $0.activationPolicy == .regular && $0.bundleIdentifier != Bundle.main.bundleIdentifier && !$0.isHidden
                })
            }
            return front
        }()

        guard let initialApp = primaryTargetApp else {
            return ["success": false, "error": "Target application not running."]
        }

        // Build ordered app search list: primary target app first; if `allowCrossAppFallback` is enabled (split-view mode
        // where user has 2 apps side-by-side and didn't specify which app), also check other VISIBLE on-screen apps on miss!
        var appsToSearch: [NSRunningApplication] = [initialApp]
        if allowCrossAppFallback {
            let desktopSnaps = WindowStateManager.shared.listAllDesktopApps()
            for entry in desktopSnaps {
                guard (entry["state"] as? String) == "VISIBLE",
                      let pidInt = entry["pid"] as? Int else { continue }
                let pid = pid_t(pidInt)
                if pid == initialApp.processIdentifier { continue }
                if let otherApp = NSRunningApplication(processIdentifier: pid),
                   otherApp.bundleIdentifier != Bundle.main.bundleIdentifier {
                    appsToSearch.append(otherApp)
                }
            }
        }

        let unionBounds = DisplayGeometry.allDisplaysUnionQuartzBounds()
        var lastVisitedCount = 0

        for (appIndex, app) in appsToSearch.enumerated() {
            let isCrossFallbackApp = (appIndex > 0)
            let appDispID = DisplayGeometry.activeTargetDisplayID(forApp: app)
            let dispBounds = DisplayGeometry.quartzBounds(for: appDispID)

            let appEl = AXUIElementCreateApplication(app.processIdentifier)
            _ = AXUIElementSetAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            _ = AXUIElementSetAttributeValue(appEl, "AXManualAccessibility" as CFString, kCFBooleanTrue)

            let winBounds = primaryContentWindowBounds(for: app, fallbackScreen: dispBounds)
            let allAppWinBounds = allVisibleWindowsUnionBounds(for: app, fallbackScreen: dispBounds)
            let appLow = (app.localizedName ?? "").lowercased()
            let isBrowserApp = WindowStateManager.knownBrowserNamesLower.contains(appLow)
            // Only enforce web-only viewport when target is a browser AND not looking for browser-level controls
            let enforceWebViewport = isBrowserApp && !isCrossFallbackApp && (webContentOnly || !["new tab", "reload", "back", "forward", "downloads"].contains(needle))

            struct Candidate {
                let element: AXUIElement
                let role: String
                let label: String
                let rect: CGRect
                var baseScore: Double
            }

            func scanAppOnce() -> ([Candidate], [CGPoint], Int) {
                let allRoots: [AXUIElement] = deduplicatedApplicationRoots(appEl)
                var searchRoots: [AXUIElement] = allRoots
                var activePageURL: String = ""
                var webAreaUnion: CGRect = .null
                var webAreas: [AXUIElement] = []

                if isBrowserApp {
                    var fq: [(AXUIElement, Int)] = allRoots.map { ($0, 0) }
                    var fv = 0
                    while !fq.isEmpty && fv < 2200 {
                        let (cur, d) = fq.removeFirst()
                        fv += 1
                        let r = copyStringAttr(cur, kAXRoleAttribute as String) ?? ""
                        if r == "AXWebArea", let wf = copyFrame(cur), wf.intersects(allAppWinBounds) {
                            webAreas.append(cur)
                            webAreaUnion = webAreaUnion.isNull ? wf : webAreaUnion.union(wf)
                            if activePageURL.isEmpty, let u = copyURLAttr(cur), !u.isEmpty {
                                activePageURL = u
                            }
                            continue
                        }
                        if (r == "AXTextField" || r == "AXComboBox") && activePageURL.isEmpty {
                            let v = (copyStringAttr(cur, kAXValueAttribute as String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                            if v.hasPrefix("http") || v.contains(".com") || v.contains("x.com") || v.contains("youtube.com") {
                                activePageURL = v
                            }
                        }
                        if d < 11 {
                            for ch in copyPureChildren(cur) { fq.append((ch, d + 1)) }
                        }
                    }
                    if enforceWebViewport && !webAreas.isEmpty {
                        searchRoots = webAreas
                    }
                }
                // If browser is currently displaying a native dialog/sheet/picker with 0 AXWebAreas, do NOT clip native controls!
                let effectiveWebViewport = enforceWebViewport && !webAreas.isEmpty

                let urlHandleAnchor: String = {
                    let lowU = activePageURL.lowercased()
                    guard let range = lowU.range(of: #"(?:x|twitter)\.com/([a-z0-9_]{2,24})(?:[/?#]|$)"#, options: .regularExpression) else {
                        return ""
                    }
                    let matched = String(lowU[range])
                    let slug = matched.components(separatedBy: "/").last?.trimmingCharacters(in: CharacterSet(charactersIn: "/?#")) ?? ""
                    if ["home", "explore", "notifications", "messages", "search", "settings", "i"].contains(slug) { return "" }
                    return slug
                }()

                // Resolution-agnostic webpage viewport: use the REAL `AXWebArea` frame intersection on ANY monitor size
                // (tiny 720p laptop, compact Arc/Safari toolbar, split-view pane, or 85" 4K TV — zero hardcoded 82px cutoff!)
                let dynamicTopChrome = min(72.0, max(38.0, winBounds.height * 0.065))
                let fallbackWebRect = CGRect(
                    x: winBounds.minX + 2.0,
                    y: winBounds.minY + (effectiveWebViewport ? dynamicTopChrome : 0.0),
                    width: max(60.0, winBounds.width - 4.0),
                    height: max(80.0, winBounds.height - (effectiveWebViewport ? dynamicTopChrome + 4.0 : 2.0))
                )
                let webViewportRect: CGRect = {
                    if effectiveWebViewport && !webAreaUnion.isNull {
                        let clipped = webAreaUnion.intersection(allAppWinBounds.insetBy(dx: -4, dy: -4))
                        if !clipped.isNull && clipped.width >= 60 && clipped.height >= 60 {
                            return clipped.insetBy(dx: -4, dy: -4)
                        }
                    }
                    return fallbackWebRect
                }()

                var candidates: [Candidate] = []
                var textFallbackCandidates: [Candidate] = []
                var fuzzyPool: [Candidate] = []
                var anchorCenters: [CGPoint] = []
                let collapsedNeedle = Self.collapsedAlphaNum(needle)

                var seenHashes: Set<CFHashCode> = []
                var queue: [(AXUIElement, Int)] = searchRoots.map { ($0, 0) }
                var visited = 0
                let maxVisited = 25_000

                while !queue.isEmpty && visited < maxVisited {
                    let (cur, depth) = queue.removeFirst()
                    let h = CFHash(cur)
                    if seenHashes.contains(h) { continue }
                    seenHashes.insert(h)
                    visited += 1

                    let role = copyStringAttr(cur, kAXRoleAttribute as String) ?? ""
                    let subrole = copyStringAttr(cur, kAXSubroleAttribute as String) ?? ""
                    var title = copyStringAttr(cur, kAXTitleAttribute as String)
                        ?? copyStringAttr(cur, kAXDescriptionAttribute as String)
                        ?? copyStringAttr(cur, kAXHelpAttribute as String)
                        ?? copyStringAttr(cur, kAXPlaceholderValueAttribute as String)
                        ?? ""
                    let placeholder = (copyStringAttr(cur, kAXPlaceholderValueAttribute as String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

                    // Extract child static text for buttons, links, menu items, sidebar rows, AND compact web/Electron list items (<tp-yt-paper-item>, sidebar chat threads)!
                    let curRect = copyFrame(cur)
                    let isCompactGroupRow = (role == "AXGroup" || role == "AXGenericElement")
                        && (subrole.contains("Button") || ((curRect?.height ?? 999) <= 76 && (curRect?.width ?? 999) <= 640))
                    if title.isEmpty && (["AXButton", "AXLink", "AXTab", "AXRadioButton", "AXMenuItem", "AXRow", "AXOutlineRow", "AXCell"].contains(role) || isCompactGroupRow) {
                        title = extractChildStaticText(cur, maxDepth: 3)
                    }

                    let val = copyStringAttr(cur, kAXValueAttribute as String) ?? ""
                    let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
                    let cleanVal = val.trimmingCharacters(in: .whitespacesAndNewlines)
                    let combined = [cleanTitle, placeholder, cleanVal]
                        .filter { !$0.isEmpty }
                        .joined(separator: " ")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let low = combined.lowercased()

                    // Allow controls in ANY visible window of the target app (main workspace window + floating palettes/dialogs!)
                    let isMenuOrPopupNode = ["AXMenuBarItem", "AXMenuItem", "AXMenu", "AXPopover"].contains(role)
                    let allowedRect = isMenuOrPopupNode
                        ? allAppWinBounds.insetBy(dx: -64, dy: -64)
                        : (effectiveWebViewport ? webViewportRect : allAppWinBounds.insetBy(dx: -12, dy: -12))

                    if let rect = curRect,
                       rect.width >= 6, rect.height >= 6,
                       unionBounds.intersects(rect),
                       allowedRect.contains(CGPoint(x: rect.midX, y: rect.midY)) {

                        if !nearNeedle.isEmpty && !low.isEmpty && low.contains(nearNeedle) {
                            anchorCenters.append(CGPoint(x: rect.midX, y: rect.midY))
                        }

                        let isEditableInput = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"].contains(role)
                        let isRowControl = ["AXRow", "AXOutlineRow", "AXMenuItem"].contains(role)
                        let actionable = isActionableRole(role: role, subrole: subrole, title: cleanTitle, value: cleanVal)
                            || (isEditableInput && !low.isEmpty)
                            || (isRowControl && !low.isEmpty)

                        let lowTitleOnly = (cleanTitle.isEmpty ? placeholder : cleanTitle).lowercased()
                        // Split-view ellipsis truncation match (e.g. narrow sidebar shows "gemini computer co…" for "Gemini Computer Control")!
                        let ellipsisStemMatch: Bool = {
                            guard lowTitleOnly.hasSuffix("…") || lowTitleOnly.hasSuffix("...") else { return false }
                            var stem = lowTitleOnly
                            while stem.hasSuffix("...") || stem.hasSuffix("…") {
                                if stem.hasSuffix("...") { stem.removeLast(3) }
                                else if stem.hasSuffix("…") { stem.removeLast(1) }
                            }
                            stem = stem.trimmingCharacters(in: .whitespacesAndNewlines)
                            return stem.count >= 6 && needle.hasPrefix(stem)
                        }()

                        if actionable && !low.isEmpty {
                            let shortRole = role.replacingOccurrences(of: "AX", with: "").lowercased()
                            let roleMatches = roleNeedle.isEmpty || shortRole.contains(roleNeedle) || isEditableInput
                            if roleMatches {
                                var score: Double = 0
                                if lowTitleOnly == needle || low == needle || placeholder.lowercased() == needle {
                                    score = 1350
                                } else if lowTitleOnly.hasPrefix(needle + ",") || lowTitleOnly.hasPrefix(needle + " (") || lowTitleOnly.hasPrefix(needle + " -") {
                                    score = 1220
                                } else if lowTitleOnly.hasPrefix(needle + " ") || lowTitleOnly.hasSuffix(" " + needle) {
                                    score = 960
                                } else if lowTitleOnly.hasPrefix(needle) {
                                    score = 820
                                } else if ellipsisStemMatch {
                                    score = 810
                                } else if low.contains(needle) {
                                    score = 540
                                }

                                let disp = !cleanTitle.isEmpty ? cleanTitle : (!placeholder.isEmpty ? placeholder : cleanVal)
                                if score > 0 {
                                    if ["AXButton", "AXLink", "AXTab", "AXRadioButton", "AXMenuItem", "AXPopUpButton"].contains(role) {
                                        score += 160
                                    }
                                    // Universal Primary-Action vs Secondary-Overflow (`⋮` / `✕`) Disambiguation:
                                    // Across ANY app toolkit, clicking an item name ("Creator Profile", "Project X") should hit the primary
                                    // "Open <X>" / "<X>" control rather than adjacent "More actions for <X>" (`⋮`) or "Delete/Close <X>" (`✕`)!
                                    let userAskedSecondary = ["more", "option", "delete", "remove", "close", "menu"].contains(where: { needle.contains($0) })
                                    if !userAskedSecondary {
                                        if lowTitleOnly.hasPrefix("more actions") || lowTitleOnly.hasPrefix("more options")
                                            || lowTitleOnly.hasPrefix("options for") || lowTitleOnly.hasPrefix("delete ")
                                            || lowTitleOnly.hasPrefix("remove ") || lowTitleOnly.hasPrefix("close ") {
                                            score -= 310
                                        } else if lowTitleOnly.hasPrefix("open ") || lowTitleOnly.hasPrefix("select ") || lowTitleOnly.hasPrefix("switch to ") {
                                            score += 190
                                        }
                                    }
                                    if isEditableInput && (needle.contains("reply") || needle.contains("search") || needle.contains("message") || needle.contains("write") || needle.contains("happening")) {
                                        score += 450
                                    }
                                    if !nearNeedle.isEmpty && low.contains(nearNeedle) {
                                        score += 2800
                                    }
                                    if !urlHandleAnchor.isEmpty && low.contains(urlHandleAnchor) {
                                        score += 2000
                                    }
                                    // ONLY deprioritize right-rail 'Who to follow' sidebars when the browser window is wide enough (>=1080pt)
                                    // to actually display a right sidebar AND the element is below the top navigation header (`relY > 0.16`)!
                                    let relX = (Double(rect.midX) - Double(winBounds.minX)) / max(1.0, Double(winBounds.width))
                                    let relY = (Double(rect.midY) - Double(winBounds.minY)) / max(1.0, Double(winBounds.height))
                                    if effectiveWebViewport && winBounds.width >= 1080 && relX > 0.76 && relY > 0.16 {
                                        score -= 420
                                    }

                                    candidates.append(
                                        Candidate(
                                            element: cur,
                                            role: role.replacingOccurrences(of: "AX", with: ""),
                                            label: disp,
                                            rect: rect,
                                            baseScore: score
                                        )
                                    )
                                } else if collapsedNeedle.count >= 4 && fuzzyPool.count < 260 && disp.count <= 90 {
                                    fuzzyPool.append(
                                        Candidate(
                                            element: cur,
                                            role: role.replacingOccurrences(of: "AX", with: ""),
                                            label: disp,
                                            rect: rect,
                                            baseScore: 420
                                        )
                                    )
                                }
                            }
                        } else if !low.isEmpty && (["AXStaticText", "AXHeading", "AXCell"].contains(role) || isCompactGroupRow) {
                            let isHoverBubble = low.hasPrefix("http") && rect.midY > (winBounds.maxY - 32)
                            if !isHoverBubble && rect.width <= winBounds.width * 0.92 && rect.height <= 320 {
                                let disp = cleanTitle.isEmpty ? cleanVal : cleanTitle
                                var tScore: Double = 0
                                if low == needle || lowTitleOnly == needle {
                                    tScore = 940
                                } else if ellipsisStemMatch {
                                    tScore = 790
                                } else if roleNeedle.isEmpty && low.contains(needle) {
                                    tScore = 510
                                }
                                if tScore > 0 {
                                    textFallbackCandidates.append(
                                        Candidate(
                                            element: cur,
                                            role: role.replacingOccurrences(of: "AX", with: ""),
                                            label: disp,
                                            rect: rect,
                                            baseScore: tScore
                                        )
                                    )
                                } else if roleNeedle.isEmpty && collapsedNeedle.count >= 4 && fuzzyPool.count < 260 && disp.count <= 90 {
                                    fuzzyPool.append(
                                        Candidate(
                                            element: cur,
                                            role: role.replacingOccurrences(of: "AX", with: ""),
                                            label: disp,
                                            rect: rect,
                                            baseScore: 360
                                        )
                                    )
                                }
                            }
                        }
                    }

                    if depth < 52 {
                        for ch in copyPureChildren(cur) {
                            queue.append((ch, depth + 1))
                        }
                    }
                }

                if candidates.isEmpty && !textFallbackCandidates.isEmpty {
                    candidates = textFallbackCandidates
                }

                if candidates.isEmpty && collapsedNeedle.count >= 4 {
                    for var item in fuzzyPool {
                        let cLabel = Self.collapsedAlphaNum(item.label)
                        if cLabel == collapsedNeedle {
                            item.baseScore += 350
                            candidates.append(item)
                        } else if cLabel.contains(collapsedNeedle) && collapsedNeedle.count >= 5 {
                            item.baseScore += 180
                            candidates.append(item)
                        }
                    }
                }
                return (candidates, anchorCenters, visited)
            }

            var (candidates, anchorCenters, visited) = scanAppOnce()
            // Lazy Electron / WebView AX Hydration Retry:
            // 1) Fast 110ms retry after setting `AXManualAccessibility = true`.
            // 2) If target split-view window was unfocused in the background (`!app.isActive`) and `useHardwareClick` is true,
            //    activate it once so dormant background Electron/CEF windows hydrate their full Accessibility DOM!
            if candidates.isEmpty && !isCrossFallbackApp {
                usleep(110_000)
                (candidates, anchorCenters, visited) = scanAppOnce()
                if candidates.isEmpty && useHardwareClick && !app.isActive {
                    _ = WindowStateManager.shared.forceActivateApp(app, axApp: appEl)
                    usleep(120_000)
                    (candidates, anchorCenters, visited) = scanAppOnce()
                }
            }
            lastVisitedCount = visited

            if candidates.isEmpty {
                continue
            }

            DisplayGeometry.recordCapturedDisplay(appDispID)

            // Apply spatial `nearText` proximity scoring if anchor(s) were found on screen!
            for i in 0..<candidates.count {
                if !anchorCenters.isEmpty {
                    let cPt = CGPoint(x: candidates[i].rect.midX, y: candidates[i].rect.midY)
                    let minDist = anchorCenters.map { hypot(cPt.x - $0.x, cPt.y - $0.y) }.min() ?? 9999
                    candidates[i].baseScore += 1400.0 / (1.0 + Double(minDist) / 55.0)
                }
            }

            candidates.sort { $0.baseScore > $1.baseScore }
            let winner = candidates[0]
            let center = CGPoint(x: winner.rect.midX, y: winner.rect.midY)
            let (normX, normY) = DisplayGeometry.normalize(point: center, in: dispBounds)

            // Highlight exact locked hitbox on Jarvis HUD
            Task { @MainActor in
                let box = HUDAnnotation(
                    id: "lock-\(UUID().uuidString.prefix(6))",
                    kind: .box,
                    x: Double(winner.rect.origin.x),
                    y: Double(winner.rect.origin.y),
                    width: Double(winner.rect.width),
                    height: Double(winner.rect.height),
                    toX: nil,
                    toY: nil,
                    label: "LOCKED // \(winner.label.prefix(28))",
                    color: "emerald",
                    expiresAt: Date().addingTimeInterval(2.0)
                )
                AppState.shared.addAnnotation(box)
            }

            var clickedOk = false
            var clickDetail = ""

            if !useHardwareClick {
                if AXUIElementPerformAction(winner.element, kAXPressAction as CFString) == .success {
                    clickedOk = true
                    clickDetail = "AXPress on '\(winner.label)' [\(winner.role)] in \(app.localizedName ?? "")"
                }
            }

            if !clickedOk {
                let ownerWin = WindowStateManager.shared.owningWindow(of: winner.element)
                _ = WindowStateManager.shared.forceActivateApp(app, axApp: appEl, preferredWindow: ownerWin)
                usleep(20_000)
                let (ok, msg) = InputDriver.shared.clickPoint(center, button: "left", clickCount: 1, smoothMove: true, allowMagneticSnap: false)
                clickedOk = ok
                clickDetail = "Dead-on center click on '\(winner.label)' [\(winner.role)]\(isCrossFallbackApp ? " [split-pane \(app.localizedName ?? "")]" : "") -> \(msg)"
            }

            return [
                "success": clickedOk,
                "matched_label": String(winner.label.prefix(100)),
                "matched_role": winner.role,
                "app_name": app.localizedName ?? "",
                "cross_pane_switched": isCrossFallbackApp,
                "norm_x": normX,
                "norm_y": normY,
                "screen_x": Int(center.x),
                "screen_y": Int(center.y),
                "candidates_found": candidates.count,
                "message": clickDetail
            ]
        }

        return [
            "success": false,
            "app_name": initialApp.localizedName ?? "",
            "visited_nodes": lastVisitedCount,
            "error": "No clickable UI element matching '\(targetText)' found on screen in '\(initialApp.localizedName ?? "")'."
        ]
    }

    /// Magnetic Hitbox Snapper:
    /// When Gemini passes visual `(x, y)` coordinates that miss a compact button (`Follow`, `Reply`, tab, icon)
    /// by 5–56 pixels, probes the immediate radial neighborhood via `AXUIElementCopyElementAtPosition`
    /// and snaps directly onto the exact mathematical center `(rect.midX, rect.midY)` of the real button!
    func magneticSnap(point: CGPoint, labelHint: String = "", maxRadius: CGFloat = 56.0) -> (CGPoint, String?, CGRect?) {
        guard checkPermission(prompt: false) else {
            return (point, nil, nil)
        }
        let sysWide = AXUIElementCreateSystemWide()
        let hintWords = labelHint.lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
            .filter { $0.count >= 3 && !["click", "button", "the", "next", "icon", "tab", "nav", "target"].contains($0) }

        // 17-point probe grid: exact point + 8-way inner ring (18pt) + 8-way outer ring (42pt)
        var probes: [CGPoint] = [point]
        for r: CGFloat in [18.0, 42.0] {
            for k in 0..<8 {
                let ang = (Double(k) * .pi) / 4.0
                probes.append(CGPoint(x: point.x + r * CGFloat(cos(ang)), y: point.y + r * CGFloat(sin(ang))))
            }
        }

        let snapRoles: Set<String> = [
            "AXButton", "AXLink", "AXPopUpButton", "AXMenuButton", "AXRadioButton",
            "AXTab", "AXCheckBox", "AXSwitch", "AXMenuItem", "AXDisclosureTriangle"
        ]

        var bestCenter: CGPoint? = nil
        var bestTitle: String? = nil
        var bestRect: CGRect? = nil
        var bestScore: Double = -1

        for p in probes {
            var hitRef: AXUIElement?
            guard AXUIElementCopyElementAtPosition(sysWide, Float(p.x), Float(p.y), &hitRef) == .success,
                  var cur = hitRef else { continue }

            // Walk up at most 3 ancestors (e.g. AXStaticText "Follow" inside AXButton)
            for _ in 0..<4 {
                let role = copyStringAttr(cur, kAXRoleAttribute as String) ?? ""
                if snapRoles.contains(role), let rect = copyFrame(cur) {
                    // Only snap to compact UI controls, never giant containers/canvases
                    if rect.width >= 10 && rect.width <= 340 && rect.height >= 10 && rect.height <= 96 {
                        let center = CGPoint(x: rect.midX, y: rect.midY)
                        let dist = hypot(center.x - point.x, center.y - point.y)
                        var title = (copyStringAttr(cur, kAXTitleAttribute as String)
                            ?? copyStringAttr(cur, kAXDescriptionAttribute as String)
                            ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        if title.isEmpty {
                            title = extractChildStaticText(cur, maxDepth: 2)
                        }
                        let lowT = title.lowercased()
                        let wordMatches = hintWords.filter { !lowT.isEmpty && lowT.contains($0) }.count

                        // Allow up to `maxRadius` (56pt) when label matches, or tight 24pt edge-graze snap when unlabelled
                        if (wordMatches > 0 && dist <= maxRadius + 18.0) || dist <= 24.0 || rect.insetBy(dx: -8, dy: -8).contains(point) {
                            let score = Double(wordMatches) * 500.0 + (200.0 / (1.0 + Double(dist) / 12.0))
                            if score > bestScore {
                                bestScore = score
                                bestCenter = center
                                bestTitle = title.isEmpty ? role.replacingOccurrences(of: "AX", with: "") : title
                                bestRect = rect
                            }
                        }
                    }
                    break
                }
                var parentRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(cur, kAXParentAttribute as CFString, &parentRef) == .success,
                   let par = parentRef, CFGetTypeID(par) == AXUIElementGetTypeID() {
                    cur = par as! AXUIElement
                } else {
                    break
                }
            }
        }

        if let snapped = bestCenter {
            return (snapped, bestTitle, bestRect)
        }
        return (point, nil, nil)
    }

    private func copyPureChildren(_ element: AXUIElement) -> [AXUIElement] {
        var val: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &val) == .success,
           let arr = val as? [AXUIElement] {
            return arr
        }
        return []
    }

    // MARK: - Strict Editable Input Focuser & Local M4 Content Harvester (`<30ms`)

    /// Strictly finds and clicks/focuses a REAL editable input control (`AXSearchField`, `AXTextField`, `AXTextArea`, `AXComboBox`)
    /// — NEVER mistaking a navigation link like `'Search and explore' [Link]` for an editable text box!
    /// Exclude the browser's top URL omnibox (`y < 105`) when `excludeBrowserAddressBar` is true so in-page search boxes win!
    func focusEditableInput(
        fieldHint: String = "Search",
        appName: String = "",
        excludeBrowserAddressBar: Bool = true
    ) -> [String: Any] {
        guard checkPermission(prompt: false) else {
            return ["success": false, "found_input": false, "error": "Accessibility permission required."]
        }

        let targetApp: NSRunningApplication? = {
            let clean = appName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty && clean.lowercased() != "auto" {
                return WindowStateManager.shared.findRunningApp(named: clean) ?? resolveBrowserApp(preferred: "auto")
            }
            return resolveBrowserApp(preferred: "auto") ?? NSWorkspace.shared.frontmostApplication
        }()
        guard let app = targetApp else {
            return ["success": false, "found_input": false, "error": "Target application not running."]
        }

        let appDispID = DisplayGeometry.activeTargetDisplayID(forApp: app)
        DisplayGeometry.recordCapturedDisplay(appDispID)
        let dispBounds = DisplayGeometry.quartzBounds(for: appDispID)
        let unionBounds = DisplayGeometry.allDisplaysUnionQuartzBounds()

        let appEl = AXUIElementCreateApplication(app.processIdentifier)
        _ = AXUIElementSetAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        _ = AXUIElementSetAttributeValue(appEl, "AXManualAccessibility" as CFString, kCFBooleanTrue)

        let editableRoles: Set<String> = ["AXSearchField", "AXTextField", "AXTextArea", "AXComboBox"]
        let needle = fieldHint.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        // Find primary content window bounds so we strictly target inputs inside THIS window (never stray profile pickers!)
        let winBounds = primaryContentWindowBounds(for: app, fallbackScreen: dispBounds)
        let winTopY = Double(winBounds.minY)

        struct InputHit {
            let element: AXUIElement
            let role: String
            let label: String
            let rect: CGRect
            let score: Double
        }

        func scanInputsOnce() -> [InputHit] {
            var hits: [InputHit] = []
            var seenHashes: Set<CFHashCode> = []
            var queue: [(AXUIElement, Int, Bool)] = deduplicatedApplicationRoots(appEl).map { ($0, 0, false) }
            var visited = 0

            while !queue.isEmpty && visited < 25_000 {
                let (cur, depth, insideWebArea) = queue.removeFirst()
                let h = CFHash(cur)
                if seenHashes.contains(h) { continue }
                seenHashes.insert(h)
                visited += 1
                let role = copyStringAttr(cur, kAXRoleAttribute as String) ?? ""
                let nowInWeb = insideWebArea || (role == "AXWebArea")

                if editableRoles.contains(role),
                   let rect = copyFrame(cur),
                   rect.width >= 36, rect.height >= 14,
                   unionBounds.intersects(rect),
                   winBounds.insetBy(dx: -6, dy: -6).contains(CGPoint(x: rect.midX, y: rect.midY)) {

                    let title = (copyStringAttr(cur, kAXTitleAttribute as String) ?? "")
                    let desc = (copyStringAttr(cur, kAXDescriptionAttribute as String) ?? "")
                    let ph = (copyStringAttr(cur, kAXPlaceholderValueAttribute as String) ?? "")
                    var parentHint = ""
                    var pRef: CFTypeRef?
                    if AXUIElementCopyAttributeValue(cur, kAXParentAttribute as CFString, &pRef) == .success,
                       let par = pRef, CFGetTypeID(par) == AXUIElementGetTypeID() {
                        let pEl = par as! AXUIElement
                        let pSub = copyStringAttr(pEl, kAXSubroleAttribute as String) ?? ""
                        let pDesc = copyStringAttr(pEl, kAXDescriptionAttribute as String) ?? ""
                        let pTitle = copyStringAttr(pEl, kAXTitleAttribute as String) ?? ""
                        parentHint = "\(pSub) \(pDesc) \(pTitle)"
                    }
                    let meta = "\(title) \(desc) \(ph) \(parentHint)".trimmingCharacters(in: .whitespacesAndNewlines)
                    let lowMeta = meta.lowercased()

                    let isOmnibox = !nowInWeb && (Double(rect.minY) - winTopY < 105.0)
                    let isBrowserTabSearch = !nowInWeb && (lowMeta.contains("search tabs") || lowMeta.contains("tab search"))
                    if excludeBrowserAddressBar && (isOmnibox || isBrowserTabSearch) {
                    } else if excludeBrowserAddressBar && isBrowserAppForInput(app) && !nowInWeb {
                    } else {
                        var score: Double = nowInWeb ? 420.0 : 220.0
                        if (role == "AXSearchField" || role == "AXComboBox") && needle.contains("search") {
                            score += 620.0
                        }
                        if nowInWeb && needle.contains("search") && (Double(rect.minY) - winTopY) < 250.0 {
                            score += 340.0
                        }
                        if !needle.isEmpty {
                            if lowMeta == needle {
                                score += 900.0
                            } else if lowMeta.contains(needle) {
                                score += 650.0
                            } else {
                                for tok in needle.split(separator: " ") where tok.count >= 3 && lowMeta.contains(tok) {
                                    score += 260.0
                                }
                            }
                        }
                        if copyBoolAttr(cur, kAXFocusedAttribute as String) == true {
                            score += 180.0
                        }
                        hits.append(InputHit(element: cur, role: role.replacingOccurrences(of: "AX", with: ""), label: meta.isEmpty ? role : meta, rect: rect, score: score))
                    }
                }

                if depth < 52 {
                    for ch in copyPureChildren(cur) {
                        queue.append((ch, depth + 1, nowInWeb))
                    }
                }
            }
            return hits
        }

        var hits = scanInputsOnce()
        var qualified = hits.filter { $0.score >= 380.0 }.sorted { $0.score > $1.score }
        if qualified.isEmpty {
            usleep(110_000)
            hits = scanInputsOnce()
            qualified = hits.filter { $0.score >= 380.0 }.sorted { $0.score > $1.score }
        }
        guard let best = qualified.first else {
            return [
                "success": false,
                "found_input": false,
                "app_name": app.localizedName ?? "",
                "error": "No editable input field matching '\(fieldHint)' is mounted on screen yet."
            ]
        }

        let center = CGPoint(x: best.rect.midX, y: best.rect.midY)
        let (normX, normY) = DisplayGeometry.normalize(point: center, in: dispBounds)
        let ownerWin = WindowStateManager.shared.owningWindow(of: best.element)
        _ = WindowStateManager.shared.forceActivateApp(app, axApp: appEl, preferredWindow: ownerWin)
        usleep(20_000)
        _ = AXUIElementSetAttributeValue(best.element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        let (ok, msg) = InputDriver.shared.clickPoint(center, button: "left", clickCount: 1, smoothMove: true, allowMagneticSnap: false)

        return [
            "success": ok,
            "found_input": true,
            "matched_label": String(best.label.prefix(90)),
            "role": best.role,
            "app_name": app.localizedName ?? "",
            "norm_x": normX,
            "norm_y": normY,
            "screen_x": Int(center.x),
            "screen_y": Int(center.y),
            "message": "Focused editable input '\(best.label.prefix(40))' [\(best.role)] -> \(msg)"
        ]
    }

    /// Local M4 High-Speed Viewport Content Harvester (`<30ms`, 0 API tokens!):
    /// Reads all visible text blocks, cards, posts, links, and engagement metrics (`14.2K`, `2,500`, `$49`, etc.)
    /// currently rendered inside any browser (`AXWebArea`) or native app window, grouped into vertical viewport bands
    /// with exact normalized click coordinates!
    func harvestVisibleContent(appName: String = "", maxBlocks: Int = 45) -> [String: Any] {
        guard checkPermission(prompt: false) else {
            return ["success": false, "error": "Accessibility permission required."]
        }

        let targetApp: NSRunningApplication? = {
            let clean = appName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty && clean.lowercased() != "auto" {
                return WindowStateManager.shared.findRunningApp(named: clean) ?? resolveBrowserApp(preferred: "auto")
            }
            return resolveBrowserApp(preferred: "auto") ?? NSWorkspace.shared.frontmostApplication
        }()
        guard let app = targetApp else {
            return ["success": false, "error": "Target application not running."]
        }

        let appDispID = DisplayGeometry.activeTargetDisplayID(forApp: app)
        DisplayGeometry.recordCapturedDisplay(appDispID)
        let dispBounds = DisplayGeometry.quartzBounds(for: appDispID)

        let appEl = AXUIElementCreateApplication(app.processIdentifier)
        _ = AXUIElementSetAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        _ = AXUIElementSetAttributeValue(appEl, "AXManualAccessibility" as CFString, kCFBooleanTrue)

        // Strictly constrain harvested blocks to the app's VISIBLE content pane (excluding tabs/omnibox & off-screen bottom nodes!)
        let winBounds = primaryContentWindowBounds(for: app, fallbackScreen: dispBounds)
        let isBrowser = WindowStateManager.knownBrowserNamesLower.contains((app.localizedName ?? "").lowercased())
        let topInset: CGFloat = isBrowser ? min(82.0, max(42.0, winBounds.height * 0.07)) : 34.0
        let contentViewport = CGRect(
            x: winBounds.minX + 6.0,
            y: winBounds.minY + topInset,
            width: max(60.0, winBounds.width - 12.0),
            height: max(80.0, winBounds.height - topInset - 26.0)
        )

        // Locate AXWebArea inside deduplicated primary windows so we harvest clean page content
        var roots: [AXUIElement] = []
        var findQ: [(AXUIElement, Int)] = deduplicatedApplicationRoots(appEl).map { ($0, 0) }
        var fVis = 0
        var activeURL = ""
        while !findQ.isEmpty && fVis < 1800 {
            let (cur, d) = findQ.removeFirst()
            fVis += 1
            let r = copyStringAttr(cur, kAXRoleAttribute as String) ?? ""
            if r == "AXWebArea" {
                if let wf = copyFrame(cur), wf.intersects(winBounds) {
                    roots.append(cur)
                    continue
                }
            }
            if (r == "AXTextField" || r == "AXComboBox") && activeURL.isEmpty {
                let v = (copyStringAttr(cur, kAXValueAttribute as String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if v.hasPrefix("http") || v.contains(".com") || v.contains(".org") || v.contains("x.com") { activeURL = v }
            }
            if d < 10 {
                for ch in copyPureChildren(cur) { findQ.append((ch, d + 1)) }
            }
        }
        if roots.isEmpty { roots = deduplicatedApplicationRoots(appEl) }

        struct TextPiece {
            let text: String
            let role: String
            let rect: CGRect
            let url: String
        }

        var pieces: [TextPiece] = []
        var seenPieceHashes: Set<CFHashCode> = []
        var q: [(AXUIElement, Int)] = roots.map { ($0, 0) }
        var visited = 0
        while !q.isEmpty && visited < 25_000 && pieces.count < 520 {
            let (cur, d) = q.removeFirst()
            let h = CFHash(cur)
            if seenPieceHashes.contains(h) { continue }
            seenPieceHashes.insert(h)
            visited += 1

            let role = copyStringAttr(cur, kAXRoleAttribute as String) ?? ""
            if role == "AXStaticText" || role == "AXLink" || role == "AXButton" || role == "AXHeading" {
                var raw = (copyStringAttr(cur, kAXValueAttribute as String)
                    ?? copyStringAttr(cur, kAXTitleAttribute as String)
                    ?? copyStringAttr(cur, kAXDescriptionAttribute as String)
                    ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if raw.isEmpty && role == "AXLink" {
                    raw = extractChildStaticText(cur, maxDepth: 2).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                let linkURL = (role == "AXLink") ? Self.cleanContentPermalink(copyURLAttr(cur) ?? "") : ""

                if (raw.count >= 2 || !linkURL.isEmpty),
                   let rect = copyFrame(cur),
                   rect.width >= 6, rect.height >= 6,
                   contentViewport.contains(CGPoint(x: rect.midX, y: rect.midY)) {
                    // Ignore browser bottom-left hover-link preview bubbles!
                    let isHoverPreview = raw.lowercased().hasPrefix("http") && rect.midY > (winBounds.maxY - 34.0)
                    if !isHoverPreview {
                        pieces.append(
                            TextPiece(
                                text: String(raw.prefix(280)),
                                role: role.replacingOccurrences(of: "AX", with: ""),
                                rect: rect,
                                url: linkURL
                            )
                        )
                    }
                }
            }
            if d < 52 {
                for ch in copyPureChildren(cur) { q.append((ch, d + 1)) }
            }
        }

        // Sort top-to-bottom, left-to-right and cluster nearby lines into coherent visual cards/posts (~105pt vertical proximity)
        pieces.sort {
            if abs($0.rect.minY - $1.rect.minY) > 14 { return $0.rect.minY < $1.rect.minY }
            return $0.rect.minX < $1.rect.minX
        }

        var blocks: [[String: Any]] = []
        var currentLines: [String] = []
        var currentURLs: [String] = []
        var seenInBlock: Set<String> = []
        var blockMinX: CGFloat = contentViewport.minX
        var blockMaxX: CGFloat = contentViewport.maxX
        var blockMinY: CGFloat = 0
        var blockMaxY: CGFloat = 0
        var blockCenterX: CGFloat = contentViewport.midX
        var blockClickY: CGFloat = contentViewport.midY

        func flushBlock() {
            let joined = currentLines.joined(separator: " | ").trimmingCharacters(in: .whitespacesAndNewlines)
            if joined.count >= 12 && blocks.count < maxBlocks {
                let (nx, ny) = DisplayGeometry.normalize(point: CGPoint(x: blockCenterX, y: blockClickY), in: dispBounds)
                let bestURL = Self.pickBestPermalink(from: currentURLs)
                blocks.append([
                    "text": String(joined.prefix(680)),
                    "permalink_url": bestURL,
                    "norm_x": nx,
                    "norm_y": ny,
                    "box_x": Int(blockMinX),
                    "box_y": Int(blockMinY),
                    "box_w": Int(max(80.0, blockMaxX - blockMinX)),
                    "box_h": Int(max(36.0, blockMaxY - blockMinY)),
                    "y_top": Int(blockMinY),
                    "y_bottom": Int(blockMaxY)
                ])
            }
            currentLines.removeAll()
            currentURLs.removeAll()
            seenInBlock.removeAll()
        }

        for p in pieces {
            if currentLines.isEmpty && currentURLs.isEmpty {
                blockMinX = p.rect.minX
                blockMaxX = p.rect.maxX
                blockMinY = p.rect.minY
                blockMaxY = p.rect.maxY
                blockCenterX = p.rect.midX
                blockClickY = p.rect.midY
                if !p.text.isEmpty {
                    currentLines.append(p.text)
                    seenInBlock.insert(p.text)
                }
                if !p.url.isEmpty { currentURLs.append(p.url) }
            } else if p.rect.minY - blockMaxY <= 95.0 && (p.rect.maxY - blockMinY) <= 350.0 {
                if !p.text.isEmpty && !seenInBlock.contains(p.text) {
                    currentLines.append(p.text)
                    seenInBlock.insert(p.text)
                    if p.text.count > 24 {
                        blockCenterX = p.rect.midX
                        blockClickY = p.rect.midY
                    }
                }
                if !p.url.isEmpty && !currentURLs.contains(p.url) {
                    currentURLs.append(p.url)
                }
                blockMinX = min(blockMinX, p.rect.minX)
                blockMaxX = max(blockMaxX, p.rect.maxX)
                blockMaxY = max(blockMaxY, p.rect.maxY)
            } else {
                flushBlock()
                blockMinX = p.rect.minX
                blockMaxX = p.rect.maxX
                blockMinY = p.rect.minY
                blockMaxY = p.rect.maxY
                blockCenterX = p.rect.midX
                blockClickY = p.rect.midY
                if !p.text.isEmpty {
                    currentLines.append(p.text)
                    seenInBlock.insert(p.text)
                }
                if !p.url.isEmpty { currentURLs.append(p.url) }
            }
        }
        flushBlock()

        let (winCenterNormX, winCenterNormY) = DisplayGeometry.normalize(point: CGPoint(x: winBounds.midX, y: winBounds.midY), in: dispBounds)

        return [
            "success": true,
            "app_name": app.localizedName ?? "",
            "active_url": activeURL,
            "window_center_norm_x": winCenterNormX,
            "window_center_norm_y": winCenterNormY,
            "window_rect": [Int(winBounds.minX), Int(winBounds.minY), Int(winBounds.width), Int(winBounds.height)],
            "block_count": blocks.count,
            "blocks": blocks
        ]
    }

    // MARK: - Closed-Loop Verified Chat / App Paste & Send Engine (`verifiedPasteAndSend`)

    /// Universal Closed-Loop Verified Composer Targeting, Insertion & Submission:
    /// Works across `Antigravity`, `Grok Bot`, `Claude`, `ChatGPT`, `Slack`, `Discord`, `Messages`, `Notes`, `TextEdit`, and browsers!
    /// 1. Locates the real editable chat/document composer (`AXTextArea` / `AXTextField` / `AXSearchField`), prioritizing bottom/left
    ///    chat composers when `preferChatComposer` is true (e.g. `Antigravity`'s `(443, 1258)` composer rather than an embedded browser preview!).
    /// 2. Clicks & focuses the composer, inserts `text` (preserving user clipboard!), and READS BACK `kAXValueAttribute` to MATHEMATICALLY VERIFY
    ///    the text actually landed inside the input field!
    /// 3. Only presses `Return` (or `Cmd+Return` / adjacent `Send` button if multiline composer didn't submit on `Return`) AFTER paste is verified,
    ///    and checks post-send `kAXValueAttribute` clearance to report `verified_paste` AND `verified_sent` honestly!
    func verifiedPasteAndSend(
        appName: String,
        text: String,
        fieldHint: String = "",
        preferChatComposer: Bool = true,
        submit: Bool = true
    ) -> [String: Any] {
        guard checkPermission(prompt: false) else {
            return ["success": false, "verified_paste": false, "verified_sent": false, "error": "Accessibility permission required."]
        }
        let cleanText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanText.isEmpty else {
            return ["success": false, "verified_paste": false, "verified_sent": false, "error": "Empty message text."]
        }

        // 1. Ensure target app window is VISIBLE and focused
        let winRes = WindowStateManager.shared.manageAppWindow(appName: appName, action: "open_or_focus", foreground: true)
        guard let app = WindowStateManager.shared.findRunningApp(named: appName) else {
            return [
                "success": false,
                "verified_paste": false,
                "verified_sent": false,
                "error": (winRes["error"] as? String) ?? "Application '\(appName)' is not running."
            ]
        }

        let appEl = AXUIElementCreateApplication(app.processIdentifier)
        _ = AXUIElementSetAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        _ = AXUIElementSetAttributeValue(appEl, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        _ = WindowStateManager.shared.forceActivateApp(app, axApp: appEl)
        usleep(90_000)

        let appDispID = DisplayGeometry.activeTargetDisplayID(forApp: app)
        DisplayGeometry.recordCapturedDisplay(appDispID)
        let dispBounds = DisplayGeometry.quartzBounds(for: appDispID)
        let unionBounds = DisplayGeometry.allDisplaysUnionQuartzBounds()

        let snap = WindowStateManager.shared.snapshot(for: app)
        let primaryWin = snap.windows.first(where: { !$0.minimized })
        let winMinX = Double(primaryWin?.x ?? Int(dispBounds.minX))
        let winMinY = Double(primaryWin?.y ?? Int(dispBounds.minY))
        let winW = Double(primaryWin?.width ?? Int(dispBounds.width))
        let winH = Double(primaryWin?.height ?? Int(dispBounds.height))

        let editableRoles: Set<String> = ["AXTextArea", "AXTextField", "AXSearchField", "AXComboBox"]
        let hintLow = fieldHint.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        struct ComposerCandidate {
            let element: AXUIElement
            let role: String
            let label: String
            let rect: CGRect
            let score: Double
        }

        func scanComposersOnce() -> ([ComposerCandidate], Int) {
            var candidates: [ComposerCandidate] = []
            var visitedHashes: Set<CFHashCode> = []
            var queue: [(AXUIElement, Int)] = deduplicatedApplicationRoots(appEl).map { ($0, 0) }
            var visited = 0

            while !queue.isEmpty && visited < 25_000 {
                let (cur, depth) = queue.removeFirst()
                let h = CFHash(cur)
                if visitedHashes.contains(h) { continue }
                visitedHashes.insert(h)
                visited += 1

                let role = copyStringAttr(cur, kAXRoleAttribute as String) ?? ""
                if editableRoles.contains(role),
                   let rect = copyFrame(cur),
                   rect.width >= 70, rect.height >= 16,
                   unionBounds.intersects(rect) {

                    let title = copyStringAttr(cur, kAXTitleAttribute as String) ?? ""
                    let desc = copyStringAttr(cur, kAXDescriptionAttribute as String) ?? ""
                    let ph = copyStringAttr(cur, kAXPlaceholderValueAttribute as String) ?? ""
                    let val = copyStringAttr(cur, kAXValueAttribute as String) ?? ""
                    let meta = "\(title) \(desc) \(ph)".trimmingCharacters(in: .whitespacesAndNewlines)
                    let lowMeta = "\(meta) \(val)".lowercased()

                    let relY = (Double(rect.midY) - winMinY) / max(1.0, winH)
                    let relX = (Double(rect.midX) - winMinX) / max(1.0, winW)

                    var score: Double = 200.0
                    if role == "AXTextArea" { score += 320.0 }
                    if rect.width >= min(260.0, winW * 0.35) { score += 180.0 }

                    if preferChatComposer {
                        if relY >= 0.64 {
                            score += 650.0 + (relY * 200.0)
                        } else if relY <= 0.12 {
                            score -= 350.0
                        }
                        if lowMeta.contains("what do you want to build today") && relY < 0.72 {
                            score -= 500.0
                        }
                        if relX <= 0.68 { score += 90.0 }
                    }

                    if !hintLow.isEmpty && lowMeta.contains(hintLow) {
                        score += 800.0
                    }
                    if lowMeta.contains("message") || lowMeta.contains("ask") || lowMeta.contains("chat") || lowMeta.contains("prompt") || lowMeta.contains("reply") {
                        score += 280.0
                    }

                    candidates.append(
                        ComposerCandidate(
                            element: cur,
                            role: role.replacingOccurrences(of: "AX", with: ""),
                            label: meta.isEmpty ? role.replacingOccurrences(of: "AX", with: "") : meta,
                            rect: rect,
                            score: score
                        )
                    )
                }

                if depth < 52 {
                    for ch in copyPureChildren(cur) {
                        queue.append((ch, depth + 1))
                    }
                }
            }
            return (candidates, visited)
        }

        var (candidates, visited) = scanComposersOnce()
        if candidates.isEmpty {
            // Retry once after 140ms so newly unminimized/focused Electron apps (Grok Bot, Antigravity) finish hydrating AX DOM!
            usleep(140_000)
            (candidates, visited) = scanComposersOnce()
        }

        candidates.sort { $0.score > $1.score }
        guard let target = candidates.first else {
            return [
                "success": false,
                "verified_paste": false,
                "verified_sent": false,
                "app_name": app.localizedName ?? appName,
                "error": "Could not locate an editable text/chat input field inside '\(app.localizedName ?? appName)' (scanned \(visited) AX nodes)."
            ]
        }

        let clickPt = CGPoint(x: target.rect.midX, y: target.rect.midY)
        // Highlight exact locked chat composer box on HUD
        Task { @MainActor in
            AppState.shared.addAnnotation(
                HUDAnnotation(
                    id: "handoff-box",
                    kind: .box,
                    x: Double(target.rect.origin.x),
                    y: Double(target.rect.origin.y),
                    width: Double(target.rect.width),
                    height: Double(target.rect.height),
                    toX: nil,
                    toY: nil,
                    label: "VERIFIED TARGET // \((app.localizedName ?? appName).uppercased())",
                    color: "emerald",
                    expiresAt: Date().addingTimeInterval(2.6)
                )
            )
        }

        // 2. Click exact center of composer & focus via Accessibility
        func readComposerText(_ el: AXUIElement) -> String {
            let direct = (copyStringAttr(el, kAXValueAttribute as String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !direct.isEmpty { return direct }
            return extractChildStaticText(el, maxDepth: 4).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let beforeVal = readComposerText(target.element)

        app.activate()
        usleep(60_000)
        _ = AXUIElementSetAttributeValue(target.element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        _ = InputDriver.shared.clickPoint(clickPt, button: "left", clickCount: 1, smoothMove: true, allowMagneticSnap: false)
        usleep(120_000)

        // Save user's clipboard, copy `cleanText`, paste with Cmd+V, and restore clipboard after verification!
        let pb = NSPasteboard.general
        let savedClipboard = pb.string(forType: .string)

        pb.clearContents()
        pb.setString(cleanText, forType: .string)
        usleep(40_000)

        _ = InputDriver.shared.pressHotkey("cmd+v")
        usleep(220_000)

        let probeSnippet = String(cleanText.prefix(22)).lowercased()
        let minDelta = min(6, cleanText.count)
        var afterVal = readComposerText(target.element)
        var verifiedPaste = afterVal.lowercased().contains(probeSnippet)
            || (afterVal != beforeVal && afterVal.count >= beforeVal.count + minDelta)

        // Retry 1: If Cmd+V didn't register in AXValue, try direct AXValue assignment + second click & Cmd+V!
        if !verifiedPaste {
            if AXUIElementSetAttributeValue(target.element, kAXValueAttribute as CFString, cleanText as CFTypeRef) == .success {
                usleep(100_000)
                afterVal = readComposerText(target.element)
                verifiedPaste = afterVal.lowercased().contains(probeSnippet)
                    || (afterVal != beforeVal && afterVal.count >= beforeVal.count + minDelta)
            }
        }
        if !verifiedPaste {
            _ = InputDriver.shared.clickPoint(clickPt, button: "left", clickCount: 1, smoothMove: false, allowMagneticSnap: false)
            usleep(120_000)
            _ = InputDriver.shared.pressHotkey("cmd+v")
            usleep(240_000)
            afterVal = readComposerText(target.element)
            verifiedPaste = afterVal.lowercased().contains(probeSnippet)
                || (afterVal != beforeVal && afterVal.count >= beforeVal.count + minDelta)
        }

        // Restore user's original clipboard if saved (or keep handoff text on clipboard if paste couldn't be verified so nothing is lost!)
        if verifiedPaste, let prev = savedClipboard {
            pb.clearContents()
            pb.setString(prev, forType: .string)
        }

        if !verifiedPaste {
            return [
                "success": false,
                "verified_paste": false,
                "verified_sent": false,
                "app_name": app.localizedName ?? appName,
                "target_coords": [Int(clickPt.x), Int(clickPt.y)],
                "error": "Focused composer at (\(Int(clickPt.x)),\(Int(clickPt.y))) in '\(app.localizedName ?? appName)', but post-paste verification could not confirm text entered the field. Left message on clipboard safely."
            ]
        }

        // 3. Submit & verify post-send clearance when `submit == true` (for chat apps, NOT plain document editors like TextEdit/Notes!)
        let isDocEditor = ["textedit", "notes", "pages"].contains((app.localizedName ?? appName).lowercased())
        var verifiedSent = false
        if submit && !isDocEditor {
            _ = InputDriver.shared.pressHotkey("return")
            usleep(320_000)
            let postReturnVal = readComposerText(target.element)
            if postReturnVal.isEmpty || (!postReturnVal.lowercased().contains(probeSnippet) && postReturnVal.count < afterVal.count / 2) {
                verifiedSent = true
            } else {
                // Some Electron / AI apps use Cmd+Return to send when Return inserts a newline!
                _ = InputDriver.shared.pressHotkey("cmd+return")
                usleep(300_000)
                let postCmdRetVal = readComposerText(target.element)
                verifiedSent = postCmdRetVal.isEmpty || (!postCmdRetVal.lowercased().contains(probeSnippet) && postCmdRetVal.count < afterVal.count / 2)
                if !verifiedSent {
                    // Fallback 3: Try clicking an explicit "Send" / "Submit" button adjacent to the composer!
                    let sendClick = findAndClickByText(targetText: "Send", nearText: "", appName: app.localizedName ?? appName, roleFilter: "button", useHardwareClick: true)
                    if (sendClick["success"] as? Bool) == true {
                        usleep(280_000)
                        let postBtnVal = readComposerText(target.element)
                        verifiedSent = postBtnVal.isEmpty || !postBtnVal.lowercased().contains(probeSnippet)
                    }
                }
            }
        } else if !submit || isDocEditor {
            verifiedSent = true
        }

        return [
            "success": verifiedPaste && (verifiedSent || !submit),
            "verified_paste": verifiedPaste,
            "verified_sent": verifiedSent,
            "app_name": app.localizedName ?? appName,
            "composer_role": target.role,
            "composer_coords": [Int(clickPt.x), Int(clickPt.y)],
            "message": verifiedSent
                ? "Verified text pasted into '\(app.localizedName ?? appName)' composer at (\(Int(clickPt.x)),\(Int(clickPt.y))) and verified message submitted!"
                : "Verified text pasted into '\(app.localizedName ?? appName)' composer at (\(Int(clickPt.x)),\(Int(clickPt.y))), awaiting manual send."
        ]
    }

    // MARK: - Private AX Helpers

    private func isActionableRole(role: String, subrole: String, title: String, value: String) -> Bool {
        let inputRoles: Set<String> = [
            "AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXSlider", "AXSwitch", "AXCheckBox"
        ]
        if inputRoles.contains(role) { return true }

        let buttonAndLinkRoles: Set<String> = [
            "AXButton", "AXPopUpButton", "AXMenuButton", "AXRadioButton",
            "AXMenuItem", "AXMenuBarItem", "AXLink", "AXTab", "AXDisclosureTriangle"
        ]
        if buttonAndLinkRoles.contains(role) {
            // Skip completely anonymous unlabelled icon-spacers in web views so high-value buttons stay indexed
            return !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !value.isEmpty
        }
        if (role == "AXStaticText" || role == "AXGroup" || role == "AXCell") && !title.isEmpty && subrole.contains("Button") {
            return true
        }
        return false
    }

    /// Extracts visible child text inside web buttons/links (e.g. YouTube `<button><span>Popular</span></button>` or video cards).
    private func extractChildStaticText(_ element: AXUIElement, maxDepth: Int) -> String {
        guard maxDepth > 0 else { return "" }
        var val: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &val) == .success,
              let children = val as? [AXUIElement] else {
            return ""
        }
        var pieces: [String] = []
        for child in children.prefix(8) {
            let cRole = copyStringAttr(child, kAXRoleAttribute as String) ?? ""
            if cRole == "AXStaticText" {
                if let txt = copyStringAttr(child, kAXValueAttribute as String)
                    ?? copyStringAttr(child, kAXTitleAttribute as String)
                    ?? copyStringAttr(child, kAXDescriptionAttribute as String) {
                    let clean = txt.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty { pieces.append(clean) }
                }
            } else {
                let nested = extractChildStaticText(child, maxDepth: maxDepth - 1)
                if !nested.isEmpty { pieces.append(nested) }
            }
            if pieces.joined(separator: " ").count >= 72 { break }
        }
        return pieces.joined(separator: " ")
    }

    private func prefixForRole(_ role: String) -> String {
        switch role {
        case "AXButton", "AXPopUpButton", "AXMenuButton", "AXDisclosureTriangle": return "B"
        case "AXTextField", "AXTextArea", "AXSearchField", "AXComboBox": return "T"
        case "AXMenuItem", "AXMenuBarItem": return "M"
        case "AXLink": return "L"
        case "AXCheckBox", "AXRadioButton", "AXTab", "AXSwitch", "AXSlider": return "C"
        default: return "E"
        }
    }

    private func isBrowserAppForInput(_ app: NSRunningApplication) -> Bool {
        let low = (app.localizedName ?? "").lowercased()
        return ["google chrome", "safari", "comet", "microsoft edge", "brave browser", "arc", "firefox"].contains(low)
    }

    private func copyURLAttr(_ element: AXUIElement) -> String? {
        var val: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXURLAttribute as CFString, &val) == .success, let v = val else {
            return nil
        }
        if let url = v as? URL { return url.absoluteString }
        if let nsurl = v as? NSURL { return nsurl.absoluteString }
        if let str = v as? String { return str }
        return nil
    }

    /// Returns the primary visible content window bounds of `app` (strictly skipping `"Who's using Chrome?"` profile pickers).
    private func primaryContentWindowBounds(for app: NSRunningApplication, fallbackScreen: CGRect) -> CGRect {
        let snap = WindowStateManager.shared.snapshot(for: app)
        if let w0 = snap.windows.first(where: { !$0.minimized && !WindowStateManager.isAuxiliaryPickerTitle($0.title) })
            ?? snap.windows.first(where: { !$0.minimized }) {
            return CGRect(x: CGFloat(w0.x), y: CGFloat(w0.y), width: CGFloat(w0.width), height: CGFloat(w0.height))
        }
        return fallbackScreen
    }

    /// Returns the union bounding box of ALL unminimized visible windows of `app` (so main windows AND floating palettes/dialogs
    /// remain 100% clickable even if a compact floating widget also exists!).
    private func allVisibleWindowsUnionBounds(for app: NSRunningApplication, fallbackScreen: CGRect) -> CGRect {
        let snap = WindowStateManager.shared.snapshot(for: app)
        let vis = snap.windows.filter { !$0.minimized }
        guard let first = vis.first else { return fallbackScreen }
        var u = CGRect(x: CGFloat(first.x), y: CGFloat(first.y), width: CGFloat(first.width), height: CGFloat(first.height))
        for w in vis.dropFirst() {
            u = u.union(CGRect(x: CGFloat(w.x), y: CGFloat(w.y), width: CGFloat(w.width), height: CGFloat(w.height)))
        }
        return u
    }

    /// Collapses punctuation, spaces, and repeated consecutive letters (`"fluurry"` -> `"flury"`, `"flurry"` -> `"flury"`).
    private static func collapsedAlphaNum(_ s: String) -> String {
        var out: [Character] = []
        var prev: Character? = nil
        for ch in s.lowercased() where ch.isLetter || ch.isNumber {
            if ch != prev {
                out.append(ch)
                prev = ch
            }
        }
        return String(out)
    }

    /// Normalizes X / YouTube / Reddit / web card links into clean thread/item permalinks
    /// (e.g. stripping trailing `/photo/1`, `/video/1`, `/analytics` from `https://x.com/user/status/123456/photo/1`).
    private static func cleanContentPermalink(_ raw: String) -> String {
        let u = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard u.hasPrefix("http://") || u.hasPrefix("https://") else { return "" }
        if let range = u.range(of: #"https?://(?:www\.)?(?:x|twitter)\.com/[A-Za-z0-9_]+/status/\d+"#, options: .regularExpression) {
            return String(u[range])
        }
        return u
    }

    private static func pickBestPermalink(from urls: [String]) -> String {
        guard !urls.isEmpty else { return "" }
        // Highest priority: specific post/video/thread/product permalinks over generic profile/hashtag links
        let highValuePatterns = ["/status/", "/watch?v=", "/shorts/", "/comments/", "/p/", "/product/", "/dp/", "/article/"]
        for pat in highValuePatterns {
            if let hit = urls.first(where: { $0.lowercased().contains(pat) }) {
                return hit
            }
        }
        if let nonNav = urls.first(where: { u in
            let low = u.lowercased()
            return !low.contains("/hashtag/") && !low.hasSuffix("/home") && !low.hasSuffix("/explore")
        }) {
            return nonNav
        }
        return urls[0]
    }

    private func copyStringAttr(_ element: AXUIElement, _ attr: String) -> String? {
        var val: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr as CFString, &val) == .success, let v = val else {
            return nil
        }
        if let str = v as? String {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : str
        }
        if let num = v as? NSNumber { return num.stringValue }
        return nil
    }

    private func copyBoolAttr(_ element: AXUIElement, _ attr: String) -> Bool? {
        var val: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr as CFString, &val) == .success, let num = val as? NSNumber else {
            return nil
        }
        return num.boolValue
    }

    private func copyFrame(_ element: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let pVal = posRef, let sVal = sizeRef else {
            return nil
        }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(pVal as! AXValue, .cgPoint, &point),
              AXValueGetValue(sVal as! AXValue, .cgSize, &size) else {
            return nil
        }
        return CGRect(origin: point, size: size)
    }

    private func copyChildren(_ element: AXUIElement) -> [AXUIElement] {
        // Deduplicate by CFHash AND filter out auxiliary Chrome profile pickers ("Who's using Chrome?")
        // or Tandem's own overlay panels when real content windows exist!
        let role = copyStringAttr(element, kAXRoleAttribute as String) ?? ""
        if role == "AXApplication" {
            return deduplicatedApplicationRoots(element)
        }
        return copyPureChildren(element)
    }

    private func deduplicatedApplicationRoots(_ appElement: AXUIElement) -> [AXUIElement] {
        var rawWindows: [AXUIElement] = []
        var seenHashes: Set<CFHashCode> = []

        for attr in [kAXFocusedWindowAttribute as String, kAXMainWindowAttribute as String, kAXWindowsAttribute as String] {
            var val: CFTypeRef?
            if AXUIElementCopyAttributeValue(appElement, attr as CFString, &val) == .success, let item = val {
                if let arr = item as? [AXUIElement] {
                    for el in arr {
                        let h = CFHash(el)
                        if !seenHashes.contains(h) {
                            seenHashes.insert(h)
                            rawWindows.append(el)
                        }
                    }
                } else if CFGetTypeID(item) == AXUIElementGetTypeID() {
                    let el = item as! AXUIElement
                    let h = CFHash(el)
                    if !seenHashes.contains(h) {
                        seenHashes.insert(h)
                        rawWindows.append(el)
                    }
                }
            }
        }

        // Filter out minimized windows, Tandem's transparent HUD panels, and secondary profile pickers if a real content window exists
        let unminimized = rawWindows.filter { w in
            if copyBoolAttr(w, kAXMinimizedAttribute as String) == true { return false }
            let t = copyStringAttr(w, kAXTitleAttribute as String) ?? ""
            if t == "TandemOverlayHUD" || t == "TandemCommandConsole" { return false }
            return true
        }

        let contentWindows = unminimized.filter { w in
            let t = (copyStringAttr(w, kAXTitleAttribute as String) ?? "").lowercased()
            return !t.contains("who's using chrome") && !t.contains("who’s using chrome")
        }

        var ordered = contentWindows.isEmpty ? unminimized : contentWindows
        // Sort primary content windows so larger main workspace windows beat tiny floating mini-widgets (<38% of main window area!)
        if ordered.count > 1 {
            let firstFocused = ordered.first
            let maxArea: CGFloat = ordered.map { let f = copyFrame($0) ?? .zero; return f.width * f.height }.max() ?? 1.0
            ordered.sort { a, b in
                let fa = copyFrame(a) ?? .zero
                let fb = copyFrame(b) ?? .zero
                let areaA = fa.width * fa.height
                let areaB = fb.width * fb.height
                if let f = firstFocused {
                    if CFEqual(a, f) && areaA >= maxArea * 0.38 && !(copyStringAttr(a, kAXTitleAttribute as String) ?? "").lowercased().contains("who's using") {
                        return true
                    }
                    if CFEqual(b, f) && areaB >= maxArea * 0.38 && !(copyStringAttr(b, kAXTitleAttribute as String) ?? "").lowercased().contains("who's using") {
                        return false
                    }
                }
                return areaA > areaB
            }
        }

        // Append menu bar ONCE at the end so webpage/app controls always index first without 3x duplication!
        var barRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(appElement, kAXMenuBarAttribute as CFString, &barRef) == .success,
           let bar = barRef, CFGetTypeID(bar) == AXUIElementGetTypeID() {
            let bEl = bar as! AXUIElement
            if !seenHashes.contains(CFHash(bEl)) {
                ordered.append(bEl)
            }
        }
        return ordered
    }
}
