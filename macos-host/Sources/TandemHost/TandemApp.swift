import SwiftUI
import AppKit

@main
struct TandemHostApp: App {
    @NSApplicationDelegateAdaptor(TandemAppDelegate.self) var appDelegate
    @StateObject private var state = AppState.shared

    var body: some Scene {
        Window("Tandem // Neural Control Deck", id: "control-deck") {
            ControlDeckView(state: state)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1360, height: 860)

        MenuBarExtra {
            MenuBarQuickMenuView(state: state)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: state.feedbackMode == .ghost ? "eye.slash.circle.fill" : "bolt.horizontal.circle.fill")
                Text("TNDM")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
            }
        }
    }
}

final class TandemAppDelegate: NSObject, NSApplicationDelegate {
    private let overlayController = OverlayHUDWindowController()
    private var permissionWatchTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let headlessDaemon = CommandLine.arguments.contains("--headless-hud")
        NSApp.setActivationPolicy(headlessDaemon ? .accessory : .regular)

        let portArg: UInt16 = {
            if let idx = CommandLine.arguments.firstIndex(of: "--port"),
               idx + 1 < CommandLine.arguments.count,
               let p = UInt16(CommandLine.arguments[idx + 1]) {
                return p
            }
            return 47777
        }()

        Task { @MainActor in
            overlayController.setup()
            self.ensureLegibleControlDeckWindowFrame()
            _ = ScreenCaptureEngine.shared.checkPermission(promptIfNeeded: false)
            _ = AccessibilityMapper.shared.checkPermission(prompt: false)
        }

        // Live-refresh macOS Privacy & Security badges every 1.5s and whenever app regains focus!
        permissionWatchTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { _ in
            _ = ScreenCaptureEngine.shared.checkPermission(promptIfNeeded: false)
            _ = AccessibilityMapper.shared.checkPermission(prompt: false)
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { _ in
            _ = ScreenCaptureEngine.shared.checkPermission(promptIfNeeded: false)
            _ = AccessibilityMapper.shared.checkPermission(prompt: false)
        }

        InputDriver.shared.installHardwareMonitors()
        LocalBridgeServer.shared.start(port: portArg)
        AudioEngineManager.shared.startMicrophoneCaptureIfAvailable()

        // Zero-Terminal Auto-Start: launch embedded Python Neural Engine automatically when API key is configured!
        if !headlessDaemon && !CommandLine.arguments.contains("--no-autostart") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.85) {
                if !AppState.shared.pythonCoreConnected && CoreProcessManager.shared.hasConfiguredAPIKey() {
                    CoreProcessManager.shared.startEngineInBackground()
                }
            }
        }

        if CommandLine.arguments.contains("--demo") {
            Task {
                try? await Task.sleep(nanoseconds: 600_000_000)
                await DemoShowcase.runVisualHUDShowcase()
            }
        }
    }

    /// Guarantees the main Tandem Control Deck opens spacious, un-condensed, and centered (`1360×860` on desktop displays)
    /// even if macOS `UserDefaults` cached a smaller resized frame from an earlier session.
    @MainActor
    private func ensureLegibleControlDeckWindowFrame() {
        guard !CommandLine.arguments.contains("--headless-hud") else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            let screenVis = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1920, height: 1080)
            let desiredW = min(max(1180.0, 1360.0), screenVis.width * 0.92)
            let desiredH = min(max(780.0, 860.0), screenVis.height * 0.90)

            for win in NSApp.windows {
                if win.title == "TandemOverlayHUD" || win.title == "TandemCommandConsole" { continue }
                if win is NSPanel { continue }
                if win.frame.width < desiredW - 40.0 || win.frame.height < desiredH - 40.0 {
                    let newX = screenVis.midX - desiredW * 0.5
                    let newY = screenVis.midY - desiredH * 0.5
                    win.setFrame(CGRect(x: newX, y: newY, width: desiredW, height: desiredH), display: true, animate: false)
                }
                win.minSize = NSSize(width: min(1140.0, screenVis.width * 0.85), height: min(760.0, screenVis.height * 0.85))
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        permissionWatchTimer?.invalidate()
        if CoreProcessManager.shared.isManagedProcessRunning {
            CoreProcessManager.shared.stopEngine(silent: true)
        }
    }
}

struct MenuBarQuickMenuView: View {
    @ObservedObject var state: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("TANDEM // \(state.brainStatus.rawValue)")
                .font(.system(.caption, design: .monospaced))

            Divider()

            Button("Open Neural Control Deck") {
                openWindow(id: "control-deck")
                NSApp.activate(ignoringOtherApps: true)
            }

            if state.pythonCoreConnected || state.managedEngineRunning {
                Button("Stop Tandem Engine") {
                    CoreProcessManager.shared.stopEngine()
                }
                Button("Restart Tandem Engine") {
                    CoreProcessManager.shared.restartEngine()
                }
            } else {
                Button("Start Tandem Engine (Built-In)") {
                    CoreProcessManager.shared.startEngineInBackground()
                }
            }

            Button("Launch Engine in Terminal.app") {
                CoreProcessManager.shared.launchInTerminalWindow()
            }

            Button("Summon Command Console (⌘⇧Space)") {
                state.isCommandBarVisible = true
            }

            Button("Run Tactical HUD Demo") {
                Task { await DemoShowcase.runVisualHUDShowcase() }
            }

            Divider()

            Menu("Feedback Mode: \(state.feedbackMode.title)") {
                ForEach(FeedbackMode.allCases) { mode in
                    Button(mode.title) {
                        state.feedbackMode = mode
                        state.onModeChanged?()
                    }
                }
            }

            Menu("Control Mode: \(state.controlMode.title)") {
                ForEach(ControlMode.allCases) { mode in
                    Button(mode.title) {
                        state.controlMode = mode
                        state.onModeChanged?()
                    }
                }
            }

            Menu("Mic Gate: \(state.micMode.title)") {
                ForEach(MicMode.allCases) { mode in
                    Button(mode.title) {
                        state.micMode = mode
                        state.onModeChanged?()
                    }
                }
            }

            Menu("AI Voice: \(state.selectedVoice.rawValue)") {
                ForEach(GeminiVoice.allCases) { v in
                    Button(v.label) {
                        state.persistVoiceToEnv(v)
                    }
                }
            }

            Divider()

            Button("Emergency Halt / Clear HUD (⎋⎋)") {
                InputDriver.shared.triggerHumanOverride(reason: "Menu-bar manual halt.")
            }

            Button("Quit Tandem") {
                NSApplication.shared.terminate(nil)
            }
        }
    }
}
