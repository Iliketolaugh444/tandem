import Foundation
import Network
import AppKit

/// High-speed localhost NDJSON RPC & Event Stream Server (`127.0.0.1:47777`).
/// Connects `Tandem.app` (Swift native ScreenCaptureKit + AXUIElement + CGEvent + HUD + M4 Audio)
/// concurrently to both `tandem_core` (Gemini Live + Antigravity SDK) and `tandem_mcp` (Antigravity App/CLI MCP).
final class LocalBridgeServer: @unchecked Sendable {
    static let shared = LocalBridgeServer()

    private let serverQueue = DispatchQueue(label: "dev.tandem.bridge", qos: .userInteractive)
    private var listener: NWListener?
    private var clients: [UUID: ClientSession] = [:]
    private var authToken: String = ""
    private var pendingSafetyCallbacks: [String: (Bool) -> Void] = [:]

    final class ClientSession: @unchecked Sendable {
        let id = UUID()
        let connection: NWConnection
        var isAuthenticated = false
        var subscribesToEvents = false
        var receiveBuffer = Data()

        init(connection: NWConnection) {
            self.connection = connection
        }
    }

    private init() {}

    func start(port: UInt16 = 47777) {
        prepareLocalAuthToken(port: port)

        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            guard let nwPort = NWEndpoint.Port(rawValue: port) else { return }
            let nwListener = try NWListener(using: params, on: nwPort)

            nwListener.newConnectionHandler = { [weak self] conn in
                self?.acceptConnection(conn)
            }

            nwListener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    Task { @MainActor in
                        AppState.shared.bridgePort = port
                        AppState.shared.log(.system, "Local IPC Bridge listening on 127.0.0.1:\(port)")
                    }
                case .failed(let err):
                    Task { @MainActor in
                        AppState.shared.log(.shield, "Bridge listener error: \(err.localizedDescription)")
                    }
                default:
                    break
                }
            }

            nwListener.start(queue: serverQueue)
            self.listener = nwListener
            wireAppStateHooks()
        } catch {
            Task { @MainActor in
                AppState.shared.log(.shield, "Failed to start LocalBridgeServer: \(error.localizedDescription)")
            }
        }
    }

    private func prepareLocalAuthToken(port: UInt16) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let dir = home.appendingPathComponent(".tandem", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let tokenFile = dir.appendingPathComponent("bridge.token")
        if let existing = try? String(contentsOf: tokenFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           existing.count >= 24 {
            self.authToken = existing
        } else {
            let fresh = UUID().uuidString.replacingOccurrences(of: "-", with: "") + UUID().uuidString.replacingOccurrences(of: "-", with: "")
            self.authToken = fresh
            try? fresh.write(to: tokenFile, atomically: true, encoding: .utf8)
            chmod(tokenFile.path, 0o600)
        }

        // Do not overwrite primary `bridge.json` when running isolated headless unit tests on custom ports
        if port == 47777 || !CommandLine.arguments.contains("--headless-hud") {
            let metaFile = dir.appendingPathComponent("bridge.json")
            let meta: [String: Any] = [
                "host": "127.0.0.1",
                "port": Int(port),
                "token_path": tokenFile.path,
                "pid": ProcessInfo.processInfo.processIdentifier
            ]
            if let data = try? JSONSerialization.data(withJSONObject: meta, options: [.prettyPrinted]) {
                try? data.write(to: metaFile, options: .atomic)
                chmod(metaFile.path, 0o600)
            }
        }
    }

    private func wireAppStateHooks() {
        AudioEngineManager.shared.onCapturedPCMChunk = { [weak self] pcmB64, isWakeBurst in
            self?.broadcastEvent(type: "audio_chunk", payload: [
                "pcm_base64": pcmB64,
                "is_wake_burst": isWakeBurst
            ])
        }

        Task { @MainActor in
            AppState.shared.onUserCommandSubmitted = { [weak self] text in
                self?.broadcastEvent(type: "user_command", payload: ["text": text])
            }
            AppState.shared.onModeChanged = { [weak self] in
                Task { @MainActor in
                    self?.broadcastEvent(type: "mode_changed", payload: [
                        "feedback_mode": AppState.shared.feedbackMode.rawValue,
                        "control_mode": AppState.shared.controlMode.rawValue,
                        "mic_mode": AppState.shared.micMode.rawValue,
                        "voice_name": AppState.shared.selectedVoice.rawValue,
                        "confirm_before_send": AppState.shared.confirmBeforeSend,
                        "hud_dock_layout": AppState.shared.hudDockLayout.rawValue
                    ])
                }
            }
            AppState.shared.onEmergencyKill = { [weak self] in
                self?.broadcastEvent(type: "emergency_kill", payload: [
                    "timestamp": Date().timeIntervalSince1970
                ])
            }
            AppState.shared.onSafetyDecision = { [weak self] promptId, approved in
                self?.serverQueue.async {
                    if let cb = self?.pendingSafetyCallbacks.removeValue(forKey: promptId) {
                        cb(approved)
                    }
                }
                self?.broadcastEvent(type: "safety_decision", payload: [
                    "prompt_id": promptId,
                    "approved": approved
                ])
            }
        }
    }

    private func acceptConnection(_ connection: NWConnection) {
        // Enforce loopback-only check
        if case .hostPort(let host, _) = connection.endpoint {
            let h = "\(host)"
            if h != "127.0.0.1" && h != "::1" && !h.contains("127.0.0.1") {
                connection.cancel()
                return
            }
        }

        let session = ClientSession(connection: connection)
        clients[session.id] = session

        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.serverQueue.async {
                    let wasSubscribed = self?.clients[session.id]?.subscribesToEvents ?? false
                    self?.clients.removeValue(forKey: session.id)
                    if wasSubscribed {
                        let anyLeft = self?.clients.values.contains(where: { $0.subscribesToEvents }) ?? false
                        Task { @MainActor in
                            AppState.shared.pythonCoreConnected = anyLeft
                        }
                    }
                }
            default:
                break
            }
        }

        connection.start(queue: serverQueue)
        receiveNextChunk(session)
    }

    private func receiveNextChunk(_ session: ClientSession) {
        session.connection.receive(minimumIncompleteLength: 1, maximumLength: 262_144) { [weak self] data, _, isComplete, error in
            guard let self = self else { return }
            if let chunk = data, !chunk.isEmpty {
                session.receiveBuffer.append(chunk)
                while let newlineRange = session.receiveBuffer.range(of: Data([0x0A])) {
                    let lineData = session.receiveBuffer.subdata(in: 0..<newlineRange.lowerBound)
                    session.receiveBuffer.removeSubrange(0..<newlineRange.upperBound)
                    if !lineData.isEmpty {
                        self.handleLine(lineData, from: session)
                    }
                }
            }
            if isComplete || error != nil {
                session.connection.cancel()
                return
            }
            self.receiveNextChunk(session)
        }
    }

    private func sendJSON(_ object: [String: Any], to session: ClientSession) {
        guard var data = try? JSONSerialization.data(withJSONObject: object, options: []) else { return }
        data.append(0x0A)
        session.connection.send(content: data, completion: .contentProcessed({ _ in }))
    }

    func broadcastEvent(type: String, payload: [String: Any]) {
        serverQueue.async { [weak self] in
            guard let self = self else { return }
            let msg: [String: Any] = [
                "kind": "event",
                "event": type,
                "payload": payload
            ]
            for client in self.clients.values where client.isAuthenticated && client.subscribesToEvents {
                self.sendJSON(msg, to: client)
            }
        }
    }

    private func handleLine(_ data: Data, from session: ClientSession) {
        guard let req = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }
        let reqId = req["id"] as? String ?? UUID().uuidString
        let method = req["method"] as? String ?? ""
        let params = req["params"] as? [String: Any] ?? [:]

        if method == "auth" {
            let provided = params["token"] as? String ?? ""
            let subscribe = params["subscribe_events"] as? Bool ?? false
            if provided == self.authToken {
                session.isAuthenticated = true
                session.subscribesToEvents = subscribe
                if subscribe {
                    Task { @MainActor in
                        AppState.shared.pythonCoreConnected = true
                        AppState.shared.log(.system, "Tandem Python Core authenticated & linked.")
                    }
                }
                sendJSON(["id": reqId, "ok": true, "result": ["authenticated": true]], to: session)
            } else {
                sendJSON(["id": reqId, "ok": false, "error": "Invalid local bridge token."], to: session)
                session.connection.cancel()
            }
            return
        }

        // Allow token inline on stateless one-shot calls too
        if !session.isAuthenticated {
            let inlineToken = req["token"] as? String ?? ""
            if inlineToken == self.authToken {
                session.isAuthenticated = true
            } else {
                sendJSON(["id": reqId, "ok": false, "error": "Unauthorized: authenticate first."], to: session)
                return
            }
        }

        Task {
            let response = await self.dispatchRPC(method: method, params: params)
            self.serverQueue.async {
                var packet: [String: Any] = ["id": reqId]
                if let err = response["__error__"] as? String {
                    packet["ok"] = false
                    packet["error"] = err
                } else {
                    packet["ok"] = true
                    packet["result"] = response
                }
                self.sendJSON(packet, to: session)
            }
        }
    }

    // MARK: - RPC Command Dispatcher

    private func dispatchRPC(method: String, params: [String: Any]) async -> [String: Any] {
        switch method {
        case "ping", "get_status":
            return await MainActor.run {
                let dispID = DisplayGeometry.lastCapturedOrActiveDisplayID()
                let qFull = DisplayGeometry.quartzBounds(for: dispID)
                let qVis = DisplayGeometry.quartzVisibleBounds(for: dispID)
                return [
                    "feedback_mode": AppState.shared.feedbackMode.rawValue,
                    "control_mode": AppState.shared.controlMode.rawValue,
                    "mic_mode": AppState.shared.micMode.rawValue,
                    "voice_name": AppState.shared.selectedVoice.rawValue,
                    "confirm_before_send": AppState.shared.confirmBeforeSend,
                    "hud_dock_layout": AppState.shared.hudDockLayout.rawValue,
                    "brain_status": AppState.shared.brainStatus.rawValue,
                    "mic_connected": AppState.shared.micConnected,
                    "mic_device": AppState.shared.micDeviceName,
                    "screen_permission": ScreenCaptureEngine.shared.checkPermission(promptIfNeeded: false),
                    "accessibility_permission": AccessibilityMapper.shared.checkPermission(prompt: false),
                    "frames_captured": AppState.shared.framesCaptured,
                    "frames_skipped": AppState.shared.framesSkippedByDiff,
                    "tokens_saved": AppState.shared.estimatedTokensSaved,
                    "frontmost_app": NSWorkspace.shared.frontmostApplication?.localizedName ?? "Finder",
                    "screen_x": Int(qFull.minX),
                    "screen_y": Int(qFull.minY),
                    "screen_width": Int(qFull.width),
                    "screen_height": Int(qFull.height),
                    "visible_x": Int(qVis.minX),
                    "visible_y": Int(qVis.minY),
                    "visible_width": Int(qVis.width),
                    "visible_height": Int(qVis.height)
                ]
            }

        case "capture_frame":
            let maxDim = params["max_dimension"] as? Int ?? 1024
            let quality = CGFloat(params["jpeg_quality"] as? Double ?? 0.72)
            let threshold = params["diff_threshold"] as? Double ?? 1.0
            let force = params["force"] as? Bool ?? false
            let res = await ScreenCaptureEngine.shared.captureScreenFrame(
                maxDimension: maxDim,
                jpegQuality: quality,
                diffThreshold: threshold,
                force: force
            )
            return [
                "skipped": res.skipped,
                "diff_percent": res.diffPercent,
                "jpeg_base64": res.jpegBase64 as Any,
                "width": res.width,
                "height": res.height,
                "screen_width": res.screenWidth,
                "screen_height": res.screenHeight,
                "permission_granted": res.permissionGranted,
                "error": res.errorMessage as Any
            ]

        case "capture_crop":
            let x = params["x"] as? Double ?? 0
            let y = params["y"] as? Double ?? 0
            let w = params["width"] as? Double ?? 400
            let h = params["height"] as? Double ?? 300
            let normalized = params["normalized"] as? Bool ?? false
            let pt = InputDriver.shared.denormalizePoint(x: x, y: y, normalized: normalized)
            let sizePt = InputDriver.shared.denormalizeSize(width: w, height: h, normalized: normalized)
            let res = await ScreenCaptureEngine.shared.captureRetinaCrop(
                x: Double(pt.x), y: Double(pt.y), width: Double(sizePt.x), height: Double(sizePt.y)
            )
            return [
                "skipped": res.skipped,
                "jpeg_base64": res.jpegBase64 as Any,
                "width": res.width,
                "height": res.height,
                "permission_granted": res.permissionGranted,
                "error": res.errorMessage as Any
            ]

        case "inspect_ui_tree":
            let appName = params["app_name"] as? String
            let maxNodes = params["max_nodes"] as? Int ?? 100
            let nodes = AccessibilityMapper.shared.scanApplication(appName: appName, maxNodes: maxNodes)
            let encoded: [[String: Any]] = nodes.map { n in
                [
                    "id": n.id,
                    "role": n.role,
                    "title": n.title,
                    "value": n.value,
                    "enabled": n.enabled,
                    "focused": n.focused,
                    "x": Int(n.x),
                    "y": Int(n.y),
                    "width": Int(n.width),
                    "height": Int(n.height),
                    "norm_x": n.normX,
                    "norm_y": n.normY,
                    "app_name": n.appName,
                    "pid": Int(n.pid)
                ]
            }
            return [
                "count": nodes.count,
                "app_name": nodes.first?.appName ?? (appName ?? "Frontmost"),
                "elements": encoded
            ]

        case "ax_action":
            let elemId = params["element_id"] as? String ?? ""
            let action = params["action"] as? String ?? "press"
            let value = params["value"] as? String
            let (ok, msg, node) = AccessibilityMapper.shared.performAction(id: elemId, action: action, value: value)
            if let n = node {
                InputDriver.shared.updateGhostCursor(
                    at: CGPoint(x: n.x + n.width * 0.5, y: n.y + n.height * 0.5),
                    label: "SPLIT • \(n.id)",
                    color: ok ? "violet" : "crimson",
                    ttl: 1.8
                )
                await MainActor.run {
                    let box = HUDAnnotation(
                        id: "ax-\(n.id)",
                        kind: .box,
                        x: n.x, y: n.y, width: n.width, height: n.height,
                        toX: nil, toY: nil,
                        label: "SPLIT // \(n.id) \(n.title)",
                        color: ok ? "violet" : "crimson",
                        expiresAt: Date().addingTimeInterval(1.8)
                    )
                    AppState.shared.addAnnotation(box)
                    AppState.shared.log(.reflex, msg)
                }
            }
            return ["success": ok, "message": msg]

        case "click_point":
            let x = params["x"] as? Double ?? 500
            let y = params["y"] as? Double ?? 500
            let normalized = params["normalized"] as? Bool ?? true
            let button = params["button"] as? String ?? "left"
            let clicks = params["click_count"] as? Int ?? 1
            let modifiers = params["modifiers"] as? [String] ?? []
            let smooth = params["smooth"] as? Bool ?? true
            let labelHint = params["label"] as? String ?? ""
            let snap = params["magnetic_snap"] as? Bool ?? true
            let pt = InputDriver.shared.denormalizePoint(x: x, y: y, normalized: normalized)
            let (ok, msg) = InputDriver.shared.clickPoint(
                pt,
                button: button,
                clickCount: clicks,
                modifiers: modifiers,
                smoothMove: smooth,
                labelHint: labelHint,
                allowMagneticSnap: snap
            )
            await MainActor.run { AppState.shared.log(.reflex, msg) }
            return ["success": ok, "message": msg, "screen_x": Int(pt.x), "screen_y": Int(pt.y)]

        case "click_by_text":
            let targetText = params["target_text"] as? String ?? ""
            let nearText = params["near_text"] as? String ?? ""
            let appName = params["app_name"] as? String ?? ""
            let roleFilter = params["role_filter"] as? String ?? ""
            let hwClick = params["hardware_click"] as? Bool ?? true
            let webOnly = params["web_content_only"] as? Bool ?? false
            let allowCross = params["allow_cross_app"] as? Bool ?? false
            var res = AccessibilityMapper.shared.findAndClickByText(
                targetText: targetText,
                nearText: nearText,
                appName: appName,
                roleFilter: roleFilter,
                useHardwareClick: hwClick,
                webContentOnly: webOnly,
                allowCrossAppFallback: allowCross
            )
            // Universal Apple M4 Neural Engine Vision OCR Fallback (strictly when AX comes up empty & hardware click is active!):
            // Handles unfocused background Electron windows, custom canvases, games, SDL/CEF, profile pickers, and unlabelled toolkits!
            if (res["success"] as? Bool) != true && hwClick {
                let ocrRes = await ScreenCaptureEngine.shared.findAndClickByVisionOCR(
                    targetText: targetText,
                    nearText: nearText,
                    appName: appName,
                    allowCrossApp: allowCross
                )
                if (ocrRes["success"] as? Bool) == true {
                    res = ocrRes
                }
            }
            let logMsg = (res["message"] as? String) ?? (res["error"] as? String) ?? "click_by_text '\(targetText)'"
            await MainActor.run { AppState.shared.log(.reflex, logMsg) }
            return res

        case "inspect_browser_dom":
            let browserName = params["browser"] as? String
            let filterQuery = params["filter_query"] as? String ?? ""
            let maxNodes = params["max_nodes"] as? Int ?? 180
            return AccessibilityMapper.shared.inspectBrowserDOM(
                browserName: browserName,
                filterQuery: filterQuery,
                maxNodes: maxNodes
            )

        case "focus_input":
            let fieldHint = params["field_hint"] as? String ?? "Search"
            let appName = params["app_name"] as? String ?? ""
            let excludeOmnibox = params["exclude_address_bar"] as? Bool ?? true
            let res = AccessibilityMapper.shared.focusEditableInput(
                fieldHint: fieldHint,
                appName: appName,
                excludeBrowserAddressBar: excludeOmnibox
            )
            if let msg = res["message"] as? String {
                await MainActor.run { AppState.shared.log(.reflex, msg) }
            }
            return res

        case "harvest_content":
            let appName = params["app_name"] as? String ?? ""
            let maxBlocks = params["max_blocks"] as? Int ?? 45
            return AccessibilityMapper.shared.harvestVisibleContent(appName: appName, maxBlocks: maxBlocks)

        case "verified_paste":
            let appName = params["app_name"] as? String ?? "Antigravity"
            let text = params["text"] as? String ?? ""
            let fieldHint = params["field_hint"] as? String ?? ""
            let preferChat = params["prefer_chat_composer"] as? Bool ?? true
            let submit = params["submit"] as? Bool ?? true
            let res = AccessibilityMapper.shared.verifiedPasteAndSend(
                appName: appName,
                text: text,
                fieldHint: fieldHint,
                preferChatComposer: preferChat,
                submit: submit
            )
            let logMsg = (res["message"] as? String) ?? (res["error"] as? String) ?? "verified_paste -> \(appName)"
            await MainActor.run { AppState.shared.log(.reflex, logMsg) }
            return res

        case "workflow_recorder":
            let op = (params["operation"] as? String ?? "status").lowercased()
            if op == "start" {
                let clear = params["clear"] as? Bool ?? true
                WorkflowRecorder.shared.startRecording(clearExisting: clear)
                return ["success": true, "recording": true]
            } else if op == "stop" {
                let steps = WorkflowRecorder.shared.stopRecording()
                return ["success": true, "recording": false, "step_count": steps.count, "steps": steps]
            } else if op == "append", let step = params["step"] as? [String: Any] {
                WorkflowRecorder.shared.appendStep(step)
                let steps = WorkflowRecorder.shared.currentSteps()
                return ["success": true, "recording": WorkflowRecorder.shared.isRecording, "step_count": steps.count]
            } else {
                let steps = WorkflowRecorder.shared.currentSteps()
                return ["success": true, "recording": WorkflowRecorder.shared.isRecording, "step_count": steps.count, "steps": steps]
            }

        case "resolve_safety":
            let approved = params["approved"] as? Bool ?? false
            let promptId = await MainActor.run { () -> String? in
                guard let prompt = AppState.shared.activeSafetyPrompt else { return nil }
                let pid = prompt.id
                AppState.shared.activeSafetyPrompt = nil
                AppState.shared.log(.shield, "\(approved ? "VOICE-AUTHORIZED" : "VOICE-ABORTED") action [\(prompt.actionSummary)]")
                AppState.shared.onSafetyDecision?(pid, approved)
                return pid
            }
            return ["success": promptId != nil, "resolved_id": promptId as Any, "approved": approved]

        case "drag_mouse":
            let fx = params["from_x"] as? Double ?? 400
            let fy = params["from_y"] as? Double ?? 400
            let tx = params["to_x"] as? Double ?? 600
            let ty = params["to_y"] as? Double ?? 400
            let normalized = params["normalized"] as? Bool ?? true
            let button = params["button"] as? String ?? "left"
            let modifiers = params["modifiers"] as? [String] ?? []
            let steps = params["steps"] as? Int ?? 18
            let startPt = InputDriver.shared.denormalizePoint(x: fx, y: fy, normalized: normalized)
            let endPt = InputDriver.shared.denormalizePoint(x: tx, y: ty, normalized: normalized)
            let (ok, msg) = InputDriver.shared.dragMouse(from: startPt, to: endPt, button: button, modifiers: modifiers, steps: steps)
            await MainActor.run { AppState.shared.log(.reflex, msg) }
            return ["success": ok, "message": msg]

        case "move_cursor":
            let x = params["x"] as? Double ?? 500
            let y = params["y"] as? Double ?? 500
            let normalized = params["normalized"] as? Bool ?? true
            let smooth = params["smooth"] as? Bool ?? true
            let pt = InputDriver.shared.denormalizePoint(x: x, y: y, normalized: normalized)
            let ok = InputDriver.shared.moveCursor(to: pt, smooth: smooth)
            return ["success": ok, "screen_x": Int(pt.x), "screen_y": Int(pt.y)]

        case "list_windows":
            if let appName = params["app_name"] as? String, !appName.trimmingCharacters(in: .whitespaces).isEmpty {
                return WindowStateManager.shared.inspectAppState(appName: appName)
            }
            let apps = WindowStateManager.shared.listAllDesktopApps()
            return ["success": true, "count": apps.count, "apps": apps]

        case "manage_window":
            let appName = params["app_name"] as? String ?? "Finder"
            let action = params["action"] as? String ?? "open_or_focus"
            let fg = params["foreground"] as? Bool ?? true
            let forceQuit = params["force"] as? Bool ?? false
            let winTitle = params["window_title"] as? String ?? ""
            var rect: CGRect? = nil
            if let bx = params["x"] as? Double,
               let by = params["y"] as? Double,
               let bw = params["width"] as? Double,
               let bh = params["height"] as? Double {
                rect = CGRect(x: bx, y: by, width: bw, height: bh)
            }
            let res = WindowStateManager.shared.manageAppWindow(
                appName: appName,
                action: action,
                foreground: fg,
                bounds: rect,
                forceQuit: forceQuit,
                windowTitle: winTitle
            )
            let logMsg = (res["message"] as? String) ?? (res["error"] as? String) ?? "\(action) \(appName)"
            await MainActor.run { AppState.shared.log(.reflex, logMsg) }
            return res

        case "list_menus":
            let appName = params["app_name"] as? String
            let maxItems = params["max_items"] as? Int ?? 28
            return AccessibilityMapper.shared.listMenuBar(appName: appName, maxItemsPerMenu: maxItems)

        case "trigger_menu":
            let appName = params["app_name"] as? String
            let menuPath = params["menu_path"] as? String ?? ""
            let (ok, msg) = AccessibilityMapper.shared.triggerMenuItem(appName: appName, menuPath: menuPath)
            await MainActor.run { AppState.shared.log(.reflex, msg) }
            return ["success": ok, "message": msg]

        case "skyshot_context":
            return AccessibilityMapper.shared.inspectSkyshotContext()

        case "scroll":
            let dx = Int32(params["dx"] as? Int ?? 0)
            let dy = Int32(params["dy"] as? Int ?? -240)
            var pt: CGPoint? = nil
            if let x = params["x"] as? Double, let y = params["y"] as? Double {
                let normalized = params["normalized"] as? Bool ?? true
                pt = InputDriver.shared.denormalizePoint(x: x, y: y, normalized: normalized)
            }
            let (ok, msg) = InputDriver.shared.scroll(deltaX: dx, deltaY: dy, at: pt)
            return ["success": ok, "message": msg]

        case "type_text":
            let text = params["text"] as? String ?? ""
            let pidVal = (params["pid"] as? Int).map { pid_t($0) }
            let (ok, msg) = InputDriver.shared.typeText(text, targetPid: pidVal)
            await MainActor.run { AppState.shared.log(.reflex, msg) }
            return ["success": ok, "message": msg]

        case "press_hotkey":
            let chord = params["chord"] as? String ?? ""
            let pidVal = (params["pid"] as? Int).map { pid_t($0) }
            let (ok, msg) = InputDriver.shared.pressHotkey(chord, targetPid: pidVal)
            await MainActor.run { AppState.shared.log(.reflex, msg) }
            return ["success": ok, "message": msg]

        case "focus_app":
            let name = params["name"] as? String ?? "Finder"
            let fg = params["foreground"] as? Bool ?? true
            let launchIfMissing = params["launch_if_missing"] as? Bool ?? true
            let winTitle = params["window_title"] as? String ?? ""
            if fg && launchIfMissing {
                let res = WindowStateManager.shared.manageAppWindow(appName: name, action: "open_or_focus", foreground: true, windowTitle: winTitle)
                let msg = (res["message"] as? String) ?? "Focused \(name)"
                await MainActor.run { AppState.shared.log(.reflex, msg) }
                return res
            }
            let (ok, msg, pid) = InputDriver.shared.focusOrLaunchApp(name: name, activateForeground: fg, launchIfMissing: launchIfMissing)
            await MainActor.run { AppState.shared.log(.reflex, msg) }
            return ["success": ok, "message": msg, "pid": pid as Any]

        case "run_applescript":
            let script = params["script"] as? String ?? ""
            let (ok, out) = InputDriver.shared.runAppleScript(script)
            await MainActor.run { AppState.shared.log(.reflex, "AppleScript -> \(ok ? "OK" : "ERR")") }
            return ["success": ok, "output": out]

        case "draw_hud":
            let id = params["id"] as? String ?? UUID().uuidString.prefix(8).description
            let kindStr = params["kind"] as? String ?? "box"
            let kind = HUDAnnotation.Kind(rawValue: kindStr) ?? .box
            let normalized = params["normalized"] as? Bool ?? true
            let rawX = params["x"] as? Double ?? 400
            let rawY = params["y"] as? Double ?? 300
            let rawW = params["width"] as? Double ?? 160
            let rawH = params["height"] as? Double ?? 56
            let pt = InputDriver.shared.denormalizePoint(x: rawX, y: rawY, normalized: normalized)
            let sizePt = InputDriver.shared.denormalizeSize(width: rawW, height: rawH, normalized: normalized)

            let toPt: CGPoint? = {
                if let tx = params["to_x"] as? Double, let ty = params["to_y"] as? Double {
                    return InputDriver.shared.denormalizePoint(x: tx, y: ty, normalized: normalized)
                }
                return nil
            }()
            let denormPoints: [[Double]]? = {
                guard let rawPts = params["points"] as? [[Any]] else { return nil }
                var out: [[Double]] = []
                for pair in rawPts where pair.count >= 2 {
                    let px = (pair[0] as? NSNumber)?.doubleValue ?? 0
                    let py = (pair[1] as? NSNumber)?.doubleValue ?? 0
                    let dp = InputDriver.shared.denormalizePoint(x: px, y: py, normalized: normalized)
                    out.append([Double(dp.x), Double(dp.y)])
                }
                return out.isEmpty ? nil : out
            }()
            let isClosed = params["closed"] as? Bool
            let isSmooth = params["smooth"] as? Bool
            let label = params["label"] as? String ?? ""
            let color = params["color"] as? String ?? "emerald"
            let ttl = params["ttl"] as? Double ?? 4.0

            await MainActor.run {
                let ann = HUDAnnotation(
                    id: id,
                    kind: kind,
                    x: Double(pt.x),
                    y: Double(pt.y),
                    width: Double(sizePt.x),
                    height: Double(sizePt.y),
                    toX: toPt.map { Double($0.x) },
                    toY: toPt.map { Double($0.y) },
                    points: denormPoints,
                    closed: isClosed,
                    smooth: isSmooth,
                    label: label,
                    color: color,
                    expiresAt: Date().addingTimeInterval(ttl)
                )
                AppState.shared.addAnnotation(ann)
            }
            return ["success": true, "id": id]

        case "clear_hud":
            await MainActor.run {
                AppState.shared.annotations.removeAll()
                AppState.shared.activeSubtitle = ""
            }
            return ["success": true]

        case "show_subtitle":
            let text = params["text"] as? String ?? ""
            let speaker = params["speaker"] as? String ?? "TANDEM"
            let duration = params["duration"] as? Double ?? 5.5
            await MainActor.run {
                AppState.shared.showSubtitle(text, speaker: speaker, duration: duration)
            }
            return ["success": true]

        case "play_audio":
            if let pcmB64 = params["pcm_base64"] as? String {
                let shouldPlay = await MainActor.run { AppState.shared.feedbackMode == .copilot }
                if shouldPlay {
                    AudioEngineManager.shared.enqueueGeminiAudio(pcm24kInt16Base64: pcmB64)
                }
            }
            return ["success": true]

        case "flush_audio":
            AudioEngineManager.shared.flushPlayback()
            return ["success": true]

        case "set_modes":
            await MainActor.run {
                if let fm = params["feedback_mode"] as? String, let mode = FeedbackMode(rawValue: fm) {
                    AppState.shared.feedbackMode = mode
                    if mode != .copilot { AudioEngineManager.shared.flushPlayback() }
                }
                if let cm = params["control_mode"] as? String, let mode = ControlMode(rawValue: cm) {
                    AppState.shared.controlMode = mode
                }
                if let mm = params["mic_mode"] as? String, let mode = MicMode(rawValue: mm) {
                    AppState.shared.micMode = mode
                }
                if let cs = params["cursor_speed"] as? String, let spd = CursorSpeed(rawValue: cs.lowercased()) {
                    AppState.shared.cursorSpeed = spd
                }
                if let hl = params["hud_dock_layout"] as? String, let layout = HUDDockLayout(rawValue: hl.lowercased()) {
                    AppState.shared.hudDockLayout = layout
                }
                if let cbs = params["confirm_before_send"] as? Bool {
                    AppState.shared.confirmBeforeSend = cbs
                }
                if let vName = params["obsidian_vault_name"] as? String {
                    AppState.shared.linkedObsidianVaultName = vName
                }
                if let vNotes = params["obsidian_note_count"] as? Int {
                    AppState.shared.linkedObsidianNoteCount = vNotes
                }
                if let mCount = params["memory_fact_count"] as? Int {
                    AppState.shared.memoryFactCount = mCount
                }
                if let vn = params["voice_name"] as? String,
                   let v = GeminiVoice.allCases.first(where: { $0.rawValue.caseInsensitiveCompare(vn) == .orderedSame }) {
                    AppState.shared.selectedVoice = v
                    if AppState.shared.activeKeyProvider == "GEMINI" {
                        AppState.shared.activeVoiceDisplay = v.rawValue.uppercased()
                    }
                }
                if let kp = params["key_provider"] as? String {
                    AppState.shared.activeKeyProvider = kp
                }
                if let vd = params["voice_display"] as? String {
                    AppState.shared.activeVoiceDisplay = vd
                }
                if let bs = params["brain_status"] as? String {
                    switch bs.lowercased() {
                    case "parked": AppState.shared.brainStatus = .parked
                    case "listening": AppState.shared.brainStatus = .listening
                    case "thinking": AppState.shared.brainStatus = .thinking
                    case "acting": AppState.shared.brainStatus = .acting
                    case "building": AppState.shared.brainStatus = .building
                    case "confirm": AppState.shared.brainStatus = .awaitingConfirmation
                    case "halted": AppState.shared.brainStatus = .halted
                    case "demo": AppState.shared.brainStatus = .demo
                    default: break
                    }
                }
                if let model = params["live_model"] as? String {
                    AppState.shared.activeLiveModel = model
                }
                if let navModel = params["navigator_model"] as? String {
                    AppState.shared.activeNavigatorModel = navModel
                }
                if let mcpCount = params["mcp_count"] as? Int {
                    AppState.shared.activeMCPCount = mcpCount
                }
                if let mcpSummary = params["mcp_summary"] as? String {
                    AppState.shared.activeMCPSummary = mcpSummary
                }
                if let pinned = params["pinned_app"] as? String {
                    AppState.shared.pinnedAppName = pinned
                }
                if let heard = params["last_heard"] as? String {
                    AppState.shared.lastHeardCommand = heard
                }
                if let tCount = params["active_task_count"] as? Int {
                    AppState.shared.activeTaskCount = max(0, tCount)
                }
                if let tTitle = params["task_title"] as? String {
                    if !tTitle.isEmpty && AppState.shared.activeTaskTitle.isEmpty {
                        AppState.shared.activeTaskStartedAt = Date()
                    } else if tTitle.isEmpty {
                        AppState.shared.activeTaskStartedAt = nil
                    }
                    AppState.shared.activeTaskTitle = tTitle
                }
                if let tDetail = params["task_detail"] as? String {
                    AppState.shared.activeTaskDetail = tDetail
                }
                if let tStep = params["task_step"] as? Int {
                    AppState.shared.activeTaskStep = tStep
                }
                if let tTotal = params["task_total_steps"] as? Int {
                    AppState.shared.activeTaskTotalSteps = tTotal
                }
                if let doneMsg = params["task_completed_summary"] as? String, !doneMsg.isEmpty {
                    AppState.shared.lastCompletedSummary = doneMsg
                    AppState.shared.lastCompletedAt = Date()
                }
                if let builder = params["builder_task"] as? String {
                    AppState.shared.activeBuilderTask = builder
                }
                if let lat = params["latency_ms"] as? Int {
                    AppState.shared.lastReflexLatencyMs = lat
                }
                if let hasKey = params["api_key_configured"] as? Bool {
                    AppState.shared.apiKeyConfigured = hasKey
                }
            }
            return ["success": true]

        case "prompt_safety":
            let id = params["id"] as? String ?? UUID().uuidString
            let summary = params["summary"] as? String ?? "Sensitive System Action"
            let reason = params["reason"] as? String ?? "High-Risk Guardrail"
            let preview = params["preview"] as? String ?? ""
            let timeoutSec = params["timeout"] as? Double ?? 25.0

            final class OnceBox: @unchecked Sendable {
                private let lock = NSLock()
                private var done = false
                func tryComplete() -> Bool {
                    lock.withLock {
                        if done { return false }
                        done = true
                        return true
                    }
                }
            }

            let approved: Bool = await withCheckedContinuation { continuation in
                let once = OnceBox()
                let finish: @Sendable (Bool) -> Void = { decision in
                    if once.tryComplete() {
                        continuation.resume(returning: decision)
                    }
                }
                self.serverQueue.async {
                    self.pendingSafetyCallbacks[id] = finish
                }
                Task { @MainActor in
                    AppState.shared.brainStatus = .awaitingConfirmation
                    AppState.shared.activeSafetyPrompt = SafetyPrompt(
                        id: id,
                        actionSummary: summary,
                        riskReason: reason,
                        commandPreview: preview,
                        createdAt: Date()
                    )
                    AppState.shared.log(.shield, "Awaiting confirmation: \(summary)")
                }
                self.serverQueue.asyncAfter(deadline: .now() + timeoutSec) { [weak self] in
                    if let cb = self?.pendingSafetyCallbacks.removeValue(forKey: id) {
                        Task { @MainActor in
                            if AppState.shared.activeSafetyPrompt?.id == id {
                                AppState.shared.activeSafetyPrompt = nil
                            }
                        }
                        cb(false)
                    }
                }
            }
            return ["approved": approved, "id": id]

        case "append_log":
            let catRaw = (params["category"] as? String ?? "SYS").uppercased()
            let msg = params["message"] as? String ?? ""
            let cat = ActivityLogEntry.Category(rawValue: catRaw) ?? .system
            await MainActor.run {
                AppState.shared.log(cat, msg)
            }
            return ["success": true]

        case "trigger_demo":
            await DemoShowcase.runVisualHUDShowcase()
            return ["success": true]

        default:
            return ["__error__": "Unknown RPC method '\(method)'"]
        }
    }
}
