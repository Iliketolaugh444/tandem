import Foundation
import AppKit

/// Built-in zero-token visual diagnostic & cyberpunk HUD showcase.
/// Allows testing all HUD overlays, modes, subtitles, and live Accessibility mapping offline before adding an API key.
enum DemoShowcase {
    static func runVisualHUDShowcase() async {
        let screen = await MainActor.run {
            NSScreen.main?.frame ?? CGRect(x: 0, y: 0, width: 1920, height: 1080)
        }
        let w = Double(screen.width)
        let h = Double(screen.height)

        await MainActor.run {
            AppState.shared.brainStatus = .demo
            AppState.shared.log(.system, "Launching Tandem Tactical HUD & Accessibility Showcase...")
            AppState.shared.showSubtitle(
                "TANDEM HUD ONLINE // Scanning active macOS desktop geometry & Accessibility nodes...",
                speaker: "TANDEM",
                duration: 3.5
            )
        }

        // Scan real Accessibility elements if permission is granted
        let scanned = AccessibilityMapper.shared.scanApplication(maxNodes: 25)
        if !scanned.isEmpty {
            await MainActor.run {
                AppState.shared.log(.vision, "Indexed \(scanned.count) live AX elements in \(scanned.first?.appName ?? "desktop").")
                for node in scanned.prefix(5) {
                    AppState.shared.addAnnotation(HUDAnnotation(
                        id: "demo-\(node.id)",
                        kind: .box,
                        x: node.x,
                        y: node.y,
                        width: max(28, node.width),
                        height: max(22, node.height),
                        toX: nil,
                        toY: nil,
                        label: "\(node.id) // \(node.title.isEmpty ? node.role : node.title)",
                        color: "emerald",
                        expiresAt: Date().addingTimeInterval(3.8)
                    ))
                }
            }
        } else {
            // Draw crisp geometric demo overlays across screen quadrants
            await MainActor.run {
                AppState.shared.addAnnotation(HUDAnnotation(
                    id: "demo-box-1",
                    kind: .box,
                    x: w * 0.16,
                    y: h * 0.22,
                    width: 260,
                    height: 92,
                    toX: nil,
                    toY: nil,
                    label: "[B1] SPLIT-CONTROL TARGET // ZERO FOCUS STEAL",
                    color: "emerald",
                    expiresAt: Date().addingTimeInterval(4.0)
                ))
                AppState.shared.addAnnotation(HUDAnnotation(
                    id: "demo-box-2",
                    kind: .box,
                    x: w * 0.62,
                    y: h * 0.30,
                    width: 290,
                    height: 110,
                    toX: nil,
                    toY: nil,
                    label: "[AGY] ANTIGRAVITY CO-BUILDER // ASYNC",
                    color: "violet",
                    expiresAt: Date().addingTimeInterval(4.0)
                ))
            }
        }

        // Tactical vector arrow + reticle
        try? await Task.sleep(nanoseconds: 900_000_000)
        await MainActor.run {
            AppState.shared.addAnnotation(HUDAnnotation(
                id: "demo-arrow",
                kind: .arrow,
                x: w * 0.32,
                y: h * 0.48,
                width: 0,
                height: 0,
                toX: w * 0.52,
                toY: h * 0.38,
                label: "REFLEX VECTOR // <450ms",
                color: "cyan",
                expiresAt: Date().addingTimeInterval(3.2)
            ))
            AppState.shared.addAnnotation(HUDAnnotation(
                id: "demo-reticle",
                kind: .reticle,
                x: w * 0.52,
                y: h * 0.38,
                width: 48,
                height: 48,
                toX: nil,
                toY: nil,
                label: "LOCKED (520, 380)",
                color: "emerald",
                expiresAt: Date().addingTimeInterval(3.2)
            ))
            AppState.shared.showSubtitle(
                "Modes ready: ⌘⇧M cycles Voice / Quiet Subtitles / Ghost Stealth • ⌘⇧K toggles Split vs Full Control • Esc×2 Halts.",
                speaker: "SYS",
                duration: 4.5
            )
        }

        // Test ScreenCaptureKit frame diff gate
        _ = await ScreenCaptureEngine.shared.captureScreenFrame(force: true)
        _ = await ScreenCaptureEngine.shared.captureScreenFrame(force: false)

        try? await Task.sleep(nanoseconds: 3_400_000_000)
        await MainActor.run {
            AppState.shared.brainStatus = AppState.shared.pythonCoreConnected ? .listening : .parked
            AppState.shared.log(.system, "HUD Showcase complete. Zero cloud tokens consumed.")
        }
    }
}
