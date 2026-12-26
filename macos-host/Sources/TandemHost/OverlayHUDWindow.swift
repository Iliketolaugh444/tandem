import SwiftUI
import AppKit

// MARK: - Full-Screen Click-Through Tactical Overlay Window

final class OverlayHUDWindowController: @unchecked Sendable {
    private var panel: NSPanel?
    private var beaconPanel: NSPanel?
    private var consolePanel: NSPanel?
    private var cleanupTimer: Timer?

    @MainActor
    func setup() {
        let screenFrame = NSScreen.main?.frame ?? CGRect(x: 0, y: 0, width: 1920, height: 1080)

        let hudPanel = NSPanel(
            contentRect: screenFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        hudPanel.title = "TandemOverlayHUD"
        hudPanel.isOpaque = false
        hudPanel.backgroundColor = .clear
        hudPanel.hasShadow = false
        hudPanel.hidesOnDeactivate = false
        hudPanel.isFloatingPanel = true
        hudPanel.ignoresMouseEvents = true
        hudPanel.level = .screenSaver
        hudPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        hudPanel.contentView = NSHostingView(rootView: OverlayHUDRootView(state: AppState.shared))
        hudPanel.orderFrontRegardless()
        self.panel = hudPanel

        setupDraggableBeaconPanel()
        setupFloatingCommandConsole()

        AppState.shared.onHUDLayoutChanged = { [weak self] in
            Task { @MainActor in
                self?.applyBeaconDockLayout(resetToDefaultAnchor: true)
            }
        }

        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                if let frame = NSScreen.main?.frame {
                    self?.panel?.setFrame(frame, display: true)
                    self?.applyBeaconDockLayout(resetToDefaultAnchor: false)
                }
            }
        }

        cleanupTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.syncHUDPanelToActiveDisplay()
                AppState.shared.clearExpiredOverlays()
                self?.syncConsoleVisibility()
            }
        }
        syncHUDPanelToActiveDisplay()
    }

    @MainActor
    private func syncHUDPanelToActiveDisplay() {
        let dispID = DisplayGeometry.lastCapturedOrActiveDisplayID()
        let qBounds = DisplayGeometry.quartzBounds(for: dispID)
        if AppState.shared.hudDisplayQuartzOrigin != qBounds.origin {
            AppState.shared.hudDisplayQuartzOrigin = qBounds.origin
        }
        if let scr = DisplayGeometry.nsScreen(for: dispID),
           let hudPanel = self.panel,
           hudPanel.frame != scr.frame {
            hudPanel.setFrame(scr.frame, display: true)
        }
    }

    /// Interactive, non-focus-stealing, freely draggable Command Bar / Side-Column HUD Panel!
    /// Keeps exact 780pt 2-row Top-Bar dimensions in `.topBar` mode AND supports 1-click `.leftColumn` / `.rightColumn` docking!
    @MainActor
    private func setupDraggableBeaconPanel() {
        let initialRect = defaultBeaconRect(for: AppState.shared.hudDockLayout)
        let bPanel = DraggableNonActivatingPanel(
            contentRect: initialRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        bPanel.title = "TandemOverlayHUD" // Excluded from Accessibility app-window scans!
        bPanel.isOpaque = false
        bPanel.backgroundColor = .clear
        bPanel.hasShadow = false
        bPanel.hidesOnDeactivate = false
        bPanel.isFloatingPanel = true
        bPanel.ignoresMouseEvents = false
        bPanel.isMovableByWindowBackground = true
        bPanel.level = .statusBar
        bPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        bPanel.contentView = NSHostingView(rootView: TopStatusBeaconView(state: AppState.shared))
        bPanel.orderFrontRegardless()
        self.beaconPanel = bPanel

        restoreSavedBeaconPositionOrAnchor()

        NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification,
            object: bPanel,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.persistCurrentBeaconOrigin()
            }
        }
    }

    @MainActor
    private func defaultBeaconRect(for layout: HUDDockLayout) -> CGRect {
        let dispID = DisplayGeometry.lastCapturedOrActiveDisplayID()
        let screen = DisplayGeometry.nsScreen(for: dispID)?.visibleFrame ?? NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1920, height: 1055)
        switch layout {
        case .topBar:
            // Keeps 796pt 2-row Top Command Bar on standard/large displays & clamps gracefully on tiny <820pt screens!
            let w: CGFloat = min(796, max(420, screen.width - 20))
            let h: CGFloat = 88
            return CGRect(x: screen.midX - w * 0.5, y: screen.maxY - h - 6, width: w, height: h)
        case .leftColumn:
            let w: CGFloat = 276
            let h: CGFloat = min(330, max(220, screen.height - 40))
            return CGRect(x: screen.minX + 10, y: screen.midY - h * 0.5 + min(110, screen.height * 0.08), width: w, height: h)
        case .rightColumn:
            let w: CGFloat = 276
            let h: CGFloat = min(330, max(220, screen.height - 40))
            return CGRect(x: screen.maxX - w - 10, y: screen.midY - h * 0.5 + min(110, screen.height * 0.08), width: w, height: h)
        }
    }

    @MainActor
    func applyBeaconDockLayout(resetToDefaultAnchor: Bool) {
        guard let bPanel = beaconPanel else { return }
        let target = defaultBeaconRect(for: AppState.shared.hudDockLayout)
        if resetToDefaultAnchor {
            bPanel.setFrame(target, display: true, animate: true)
            persistCurrentBeaconOrigin()
        } else {
            restoreSavedBeaconPositionOrAnchor()
        }
    }

    @MainActor
    private func persistCurrentBeaconOrigin() {
        guard !CommandLine.arguments.contains("--headless-hud"),
              let bPanel = beaconPanel else { return }
        let key = "tandem.beaconOrigin.\(AppState.shared.hudDockLayout.rawValue)"
        let originStr = "\(Int(bPanel.frame.origin.x)),\(Int(bPanel.frame.origin.y))"
        UserDefaults.standard.set(originStr, forKey: key)
    }

    @MainActor
    private func restoreSavedBeaconPositionOrAnchor() {
        guard let bPanel = beaconPanel else { return }
        let layout = AppState.shared.hudDockLayout
        let def = defaultBeaconRect(for: layout)
        let key = "tandem.beaconOrigin.\(layout.rawValue)"
        if !CommandLine.arguments.contains("--headless-hud"),
           let raw = UserDefaults.standard.string(forKey: key) {
            let parts = raw.split(separator: ",").compactMap { Double($0) }
            if parts.count == 2 {
                let screen = NSScreen.main?.frame ?? CGRect(x: 0, y: 0, width: 1920, height: 1080)
                let clampedX = max(screen.minX, min(screen.maxX - def.width, CGFloat(parts[0])))
                let clampedY = max(screen.minY + 20, min(screen.maxY - def.height, CGFloat(parts[1])))
                bPanel.setFrame(CGRect(x: clampedX, y: clampedY, width: def.width, height: def.height), display: true)
                return
            }
        }
        bPanel.setFrame(def, display: true)
    }

    @MainActor
    private func setupFloatingCommandConsole() {
        let screen = NSScreen.main?.frame ?? CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let width: CGFloat = 680
        let height: CGFloat = 82
        let rect = CGRect(
            x: screen.midX - width / 2,
            y: screen.maxY - 220,
            width: width,
            height: height
        )

        let cmdPanel = KeyableFloatingPanel(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        cmdPanel.title = "TandemCommandConsole"
        cmdPanel.isOpaque = false
        cmdPanel.backgroundColor = .clear
        cmdPanel.hasShadow = true
        cmdPanel.level = .floating + 3
        cmdPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        cmdPanel.contentView = NSHostingView(rootView: FloatingCommandConsoleView(state: AppState.shared))
        self.consolePanel = cmdPanel
    }

    @MainActor
    private func syncConsoleVisibility() {
        guard let cmdPanel = consolePanel else { return }
        if AppState.shared.isCommandBarVisible && !cmdPanel.isVisible {
            cmdPanel.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else if !AppState.shared.isCommandBarVisible && cmdPanel.isVisible {
            cmdPanel.orderOut(nil)
        }
    }
}

final class KeyableFloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class DraggableNonActivatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// MARK: - SwiftUI Overlay Canvas & HUD Elements

struct OverlayHUDRootView: View {
    @ObservedObject var state: AppState

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                // 1. Alive Jarvis Vector HUD + Designated AI Ghost Cursor Canvas (30 FPS TimelineView ONLY while overlays exist -> 0% idle GPU!)
                if !state.annotations.isEmpty || state.ghostCursor != nil {
                    TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                        let t = timeline.date.timeIntervalSinceReferenceDate
                        Canvas { context, size in
                            context.translateBy(x: -state.hudDisplayQuartzOrigin.x, y: -state.hudDisplayQuartzOrigin.y)
                            for ann in state.annotations {
                                drawAnnotation(ann, now: timeline.date, phaseTime: t, in: &context, canvasSize: size)
                            }
                            if let gc = state.ghostCursor, state.feedbackMode != .ghost {
                                drawGhostCursor(gc, phaseTime: t, in: &context)
                            }
                        }
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                }

                // 2. High-Risk Safety Shield & Bottom Subtitles (Draggable Top/Side Command Bar lives in `beaconPanel`!)
                VStack(spacing: 10) {
                    Spacer().frame(height: 86)

                    // High-Risk Safety Confirmation Shield (Shows in ALL modes including Ghost Mode!)
                    if let safety = state.activeSafetyPrompt {
                        SafetyShieldBannerView(prompt: safety)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    Spacer()

                    // 3. Bottom-Center Legible Hacker Glass Subtitle Pill (Co-Pilot & Quiet Modes)
                    if !state.activeSubtitle.isEmpty {
                        SubtitlePillView(speaker: state.subtitleSpeaker, text: state.activeSubtitle, accent: state.feedbackMode.accent)
                            .padding(.bottom, 58)
                            .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .animation(.easeOut(duration: 0.16), value: state.activeSubtitle)
                .animation(.spring(response: 0.25, dampingFraction: 0.82), value: state.feedbackMode)
            }
        }
        .ignoresSafeArea()
    }

    private func drawAnnotation(_ ann: HUDAnnotation, now: Date, phaseTime: TimeInterval, in context: inout GraphicsContext, canvasSize: CGSize) {
        let color = HackerTheme.accentColor(named: ann.color)
        let breathe = 0.5 + 0.5 * sin(phaseTime * 5.0)
        let rect = CGRect(x: ann.x, y: ann.y, width: max(12, ann.width), height: max(12, ann.height))

        switch ann.kind {
        case .box:
            // Breathing neon scan fill + animated Jarvis laser sweep line
            let rounded = Path(roundedRect: rect, cornerRadius: 6)
            context.fill(rounded, with: .color(color.opacity(0.07 + 0.06 * breathe)))
            context.stroke(
                rounded,
                with: .color(color.opacity(0.45)),
                style: StrokeStyle(lineWidth: 1.2, dash: [6, 4], dashPhase: CGFloat(-phaseTime * 28.0))
            )

            // Sweeping horizontal laser scanline inside locked hitbox
            let sweepFrac = CGFloat((phaseTime * 0.9).truncatingRemainder(dividingBy: 1.0))
            let scanY = rect.minY + rect.height * sweepFrac
            var scanLine = Path()
            scanLine.move(to: CGPoint(x: rect.minX + 3, y: scanY))
            scanLine.addLine(to: CGPoint(x: rect.maxX - 3, y: scanY))
            context.stroke(scanLine, with: .color(color.opacity(0.42)), lineWidth: 1.4)

            // Breathing cyberpunk corner brackets
            let expand = CGFloat(1.5 * (1.0 - breathe))
            let bRect = rect.insetBy(dx: -expand, dy: -expand)
            let cLen = min(18.0, min(bRect.width, bRect.height) * 0.35)
            var corners = Path()
            // Top-Left
            corners.move(to: CGPoint(x: bRect.minX, y: bRect.minY + cLen))
            corners.addLine(to: CGPoint(x: bRect.minX, y: bRect.minY))
            corners.addLine(to: CGPoint(x: bRect.minX + cLen, y: bRect.minY))
            // Top-Right
            corners.move(to: CGPoint(x: bRect.maxX - cLen, y: bRect.minY))
            corners.addLine(to: CGPoint(x: bRect.maxX, y: bRect.minY))
            corners.addLine(to: CGPoint(x: bRect.maxX, y: bRect.minY + cLen))
            // Bottom-Left
            corners.move(to: CGPoint(x: bRect.minX, y: bRect.maxY - cLen))
            corners.addLine(to: CGPoint(x: bRect.minX, y: bRect.maxY))
            corners.addLine(to: CGPoint(x: bRect.minX + cLen, y: bRect.maxY))
            // Bottom-Right
            corners.move(to: CGPoint(x: bRect.maxX - cLen, y: bRect.maxY))
            corners.addLine(to: CGPoint(x: bRect.maxX, y: bRect.maxY))
            corners.addLine(to: CGPoint(x: bRect.maxX, y: bRect.maxY - cLen))

            context.stroke(corners, with: .color(color.opacity(0.32)), style: StrokeStyle(lineWidth: 6.0, lineCap: .square))
            context.stroke(corners, with: .color(color), style: StrokeStyle(lineWidth: 2.8, lineCap: .square))

            if !ann.label.isEmpty {
                drawBadgeLabel(ann.label, at: CGPoint(x: rect.minX, y: max(18, rect.minY - 24)), color: color, in: &context)
            }

        case .reticle:
            // Counter-rotating dual-arc Jarvis HUD targeting reticle
            let center = CGPoint(x: ann.x, y: ann.y)
            let outerR: CGFloat = 24 + CGFloat(2.0 * breathe)
            let midR: CGFloat = 16
            let innerR: CGFloat = 6.5

            let rot1 = Angle.radians(phaseTime * 2.4)
            let rot2 = Angle.radians(-phaseTime * 3.2)

            for offset in [0.0, .pi] {
                var arc1 = Path()
                arc1.addArc(center: center, radius: outerR, startAngle: rot1 + .radians(offset), endAngle: rot1 + .radians(offset + 1.05), clockwise: false)
                context.stroke(arc1, with: .color(color), style: StrokeStyle(lineWidth: 2.4, lineCap: .round))

                var arc2 = Path()
                arc2.addArc(center: center, radius: midR, startAngle: rot2 + .radians(offset + 0.4), endAngle: rot2 + .radians(offset + 1.4), clockwise: false)
                context.stroke(arc2, with: .color(HackerTheme.electricCyan.opacity(0.85)), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
            }

            let innerCircle = Path(ellipseIn: CGRect(x: center.x - innerR, y: center.y - innerR, width: innerR * 2, height: innerR * 2))
            context.fill(innerCircle, with: .color(color.opacity(0.32 + 0.2 * breathe)))
            context.stroke(innerCircle, with: .color(color), lineWidth: 2.0)

            var cross = Path()
            cross.move(to: CGPoint(x: center.x - 32, y: center.y))
            cross.addLine(to: CGPoint(x: center.x - 13, y: center.y))
            cross.move(to: CGPoint(x: center.x + 13, y: center.y))
            cross.addLine(to: CGPoint(x: center.x + 32, y: center.y))
            cross.move(to: CGPoint(x: center.x, y: center.y - 32))
            cross.addLine(to: CGPoint(x: center.x, y: center.y - 13))
            cross.move(to: CGPoint(x: center.x, y: center.y + 13))
            cross.addLine(to: CGPoint(x: center.x, y: center.y + 32))
            context.stroke(cross, with: .color(color.opacity(0.85)), lineWidth: 1.6)

            if !ann.label.isEmpty {
                drawBadgeLabel(ann.label, at: CGPoint(x: center.x + 28, y: center.y - 12), color: color, in: &context)
            }

        case .arrow:
            let start = CGPoint(x: ann.x, y: ann.y)
            let end = CGPoint(x: ann.toX ?? (ann.x + 80), y: ann.toY ?? (ann.y + 80))
            var line = Path()
            line.move(to: start)
            line.addLine(to: end)
            context.stroke(line, with: .color(color.opacity(0.28)), style: StrokeStyle(lineWidth: 6.5, lineCap: .round))
            context.stroke(
                line,
                with: .color(color),
                style: StrokeStyle(lineWidth: 2.6, lineCap: .round, dash: [10, 6], dashPhase: CGFloat(-phaseTime * 48.0))
            )

            let angle = atan2(end.y - start.y, end.x - start.x)
            let headLen: CGFloat = 15
            var head = Path()
            head.move(to: end)
            head.addLine(to: CGPoint(x: end.x - headLen * cos(angle - .pi / 6), y: end.y - headLen * sin(angle - .pi / 6)))
            head.move(to: end)
            head.addLine(to: CGPoint(x: end.x - headLen * cos(angle + .pi / 6), y: end.y - headLen * sin(angle + .pi / 6)))
            context.stroke(head, with: .color(color), style: StrokeStyle(lineWidth: 2.8, lineCap: .round))

            if !ann.label.isEmpty {
                drawBadgeLabel(ann.label, at: CGPoint(x: start.x, y: max(18, start.y - 26)), color: color, in: &context)
            }

        case .pulse:
            // Expanding Jarvis dual-sonar shockwave ripple on click!
            let center = CGPoint(x: ann.x, y: ann.y)
            let totalDur = max(0.2, ann.expiresAt.timeIntervalSince(ann.createdAt))
            let elapsed = max(0.0, min(1.0, now.timeIntervalSince(ann.createdAt) / totalDur))
            let r1 = CGFloat(8.0 + 36.0 * elapsed)
            let r2 = CGFloat(4.0 + 22.0 * elapsed)
            let fade = max(0.0, 1.0 - elapsed)

            let outerWave = Path(ellipseIn: CGRect(x: center.x - r1, y: center.y - r1, width: r1 * 2, height: r1 * 2))
            let innerWave = Path(ellipseIn: CGRect(x: center.x - r2, y: center.y - r2, width: r2 * 2, height: r2 * 2))
            let core = Path(ellipseIn: CGRect(x: center.x - 4.5, y: center.y - 4.5, width: 9, height: 9))
            context.stroke(outerWave, with: .color(color.opacity(0.92 * fade)), lineWidth: 2.4)
            context.stroke(innerWave, with: .color(HackerTheme.electricCyan.opacity(0.75 * fade)), lineWidth: 1.6)
            context.fill(core, with: .color(color.opacity(fade)))

        case .circle:
            // `x, y` is center; `width, height` is diameter
            let rx = max(12.0, ann.width / 2.0)
            let ry = max(12.0, ann.height / 2.0)
            let ellipseRect = CGRect(x: ann.x - rx, y: ann.y - ry, width: rx * 2.0, height: ry * 2.0)
            let ellipsePath = Path(ellipseIn: ellipseRect)
            context.fill(ellipsePath, with: .color(color.opacity(0.08)))
            context.stroke(ellipsePath, with: .color(color.opacity(0.32)), lineWidth: 7.0)
            context.stroke(ellipsePath, with: .color(color), lineWidth: 2.8)
            if !ann.label.isEmpty {
                drawBadgeLabel(ann.label, at: CGPoint(x: ellipseRect.midX - 40, y: max(18, ellipseRect.minY - 28)), color: color, in: &context)
            }

        case .path:
            if let pts = ann.points, pts.count >= 2 {
                let cgPts = pts.compactMap { $0.count >= 2 ? CGPoint(x: $0[0], y: $0[1]) : nil }
                guard cgPts.count >= 2 else { return }
                var freePath = Path()
                freePath.move(to: cgPts[0])

                if ann.smooth != false && cgPts.count >= 3 {
                    // Midpoint Quadratic Bezier smoothing for organic freeform drawings & curves
                    for i in 1..<(cgPts.count - 1) {
                        let mid = CGPoint(
                            x: (cgPts[i].x + cgPts[i + 1].x) * 0.5,
                            y: (cgPts[i].y + cgPts[i + 1].y) * 0.5
                        )
                        freePath.addQuadCurve(to: mid, control: cgPts[i])
                    }
                    if let last = cgPts.last {
                        freePath.addLine(to: last)
                    }
                } else {
                    for idx in 1..<cgPts.count {
                        freePath.addLine(to: cgPts[idx])
                    }
                }

                if ann.closed == true {
                    freePath.closeSubpath()
                    context.fill(freePath, with: .color(color.opacity(0.08)))
                }
                context.stroke(freePath, with: .color(color.opacity(0.32)), style: StrokeStyle(lineWidth: 8.0, lineCap: .round, lineJoin: .round))
                context.stroke(freePath, with: .color(color), style: StrokeStyle(lineWidth: 3.2, lineCap: .round, lineJoin: .round))
                if !ann.label.isEmpty {
                    drawBadgeLabel(ann.label, at: CGPoint(x: cgPts[0].x, y: max(18, cgPts[0].y - 28)), color: color, in: &context)
                }
            }

        case .pin:
            let anchor = CGPoint(x: ann.x, y: ann.y)
            let dot = Path(ellipseIn: CGRect(x: anchor.x - 7, y: anchor.y - 7, width: 14, height: 14))
            let halo = Path(ellipseIn: CGRect(x: anchor.x - 14, y: anchor.y - 14, width: 28, height: 28))
            context.fill(halo, with: .color(color.opacity(0.24)))
            context.stroke(halo, with: .color(color), lineWidth: 1.8)
            context.fill(dot, with: .color(color))

            var stem = Path()
            stem.move(to: anchor)
            stem.addLine(to: CGPoint(x: anchor.x + 18, y: max(22, anchor.y - 22)))
            context.stroke(stem, with: .color(color), lineWidth: 2.0)

            let text = ann.label.isEmpty ? "TARGET" : ann.label
            drawBadgeLabel(text, at: CGPoint(x: anchor.x + 20, y: max(14, anchor.y - 36)), color: color, in: &context)
        }
    }

    private func drawGhostCursor(_ gc: GhostCursorOverlay, phaseTime: TimeInterval, in context: inout GraphicsContext) {
        let color = HackerTheme.accentColor(named: gc.color)
        let tip = CGPoint(x: gc.x, y: gc.y)
        let breathe = 0.5 + 0.5 * sin(phaseTime * 6.0)

        // Glowing animated energy-flow motion trail from origin -> tip
        if let fx = gc.fromX, let fy = gc.fromY {
            let origin = CGPoint(x: fx, y: fy)
            if hypot(tip.x - origin.x, tip.y - origin.y) > 14 {
                var trail = Path()
                trail.move(to: origin)
                trail.addLine(to: tip)
                context.stroke(
                    trail,
                    with: .linearGradient(
                        Gradient(colors: [color.opacity(0.08), color.opacity(0.75)]),
                        startPoint: origin,
                        endPoint: tip
                    ),
                    style: StrokeStyle(lineWidth: 2.6, lineCap: .round, dash: [8, 5], dashPhase: CGFloat(-phaseTime * 54.0))
                )
            }
        }

        // Subtle Jarvis lock-on halo around cursor tip
        let haloR: CGFloat = 11.0 + CGFloat(3.5 * breathe)
        let halo = Path(ellipseIn: CGRect(x: tip.x - haloR, y: tip.y - haloR, width: haloR * 2, height: haloR * 2))
        context.stroke(halo, with: .color(color.opacity(0.45)), lineWidth: 1.4)

        // Sleek Cyberpunk Vector AI Pointer Arrow
        var pointer = Path()
        pointer.move(to: tip)
        pointer.addLine(to: CGPoint(x: tip.x + 4, y: tip.y + 20))
        pointer.addLine(to: CGPoint(x: tip.x + 9.5, y: tip.y + 14.5))
        pointer.addLine(to: CGPoint(x: tip.x + 17.5, y: tip.y + 15.5))
        pointer.closeSubpath()

        context.fill(pointer, with: .color(HackerTheme.voidBlack.opacity(0.92)))
        context.stroke(pointer, with: .color(color), style: StrokeStyle(lineWidth: 2.2, lineJoin: .round))

        if !gc.label.isEmpty {
            drawBadgeLabel("TNDM • \(gc.label)", at: CGPoint(x: tip.x + 18, y: tip.y + 14), color: color, in: &context)
        }
    }

    private func drawBadgeLabel(_ text: String, at origin: CGPoint, color: Color, in context: inout GraphicsContext) {
        let resolved = context.resolve(
            Text(" \(text) ")
                .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                .foregroundStyle(HackerTheme.textPrimary)
        )
        let size = resolved.measure(in: CGSize(width: 420, height: 32))
        let pillRect = CGRect(x: origin.x, y: origin.y, width: size.width + 10, height: size.height + 6)
        let pillPath = Path(roundedRect: pillRect, cornerRadius: 5)
        context.fill(pillPath, with: .color(HackerTheme.voidBlack.opacity(0.93)))
        context.stroke(pillPath, with: .color(color), lineWidth: 1.4)
        context.draw(resolved, at: CGPoint(x: pillRect.midX, y: pillRect.midY), anchor: .center)
    }
}

struct TopStatusBeaconView: View {
    @ObservedObject var state: AppState

    var body: some View {
        if state.feedbackMode == .ghost {
            // Mode 3: GHOST STEALTH — Ultra-minimal 8px glowing tactical beacon dot
            HStack(spacing: 6) {
                Circle()
                    .fill(state.brainStatus.color)
                    .frame(width: 8, height: 8)
                    .shadow(color: state.brainStatus.color, radius: 6)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Capsule().fill(HackerTheme.voidBlack.opacity(0.85)))
            .overlay(Capsule().strokeBorder(HackerTheme.cyberViolet.opacity(0.5), lineWidth: 1))
        } else {
            // Modes 1 & 2: Draggable 2-Row Top Command Bar OR Left / Right Vertical Column HUD!
            let isTaskRunning = state.activeTaskCount > 0 || !state.activeTaskTitle.isEmpty || !state.activeBuilderTask.isEmpty
            TimelineView(.periodic(from: .now, by: isTaskRunning ? 0.5 : 2.0)) { timeline in
                let now = timeline.date
                let showRecentDone = !isTaskRunning && !state.lastCompletedSummary.isEmpty && now.timeIntervalSince(state.lastCompletedAt) < 7.0

                if state.hudDockLayout == .topBar {
                    horizontalTopBarBody(now: now, isTaskRunning: isTaskRunning, showRecentDone: showRecentDone)
                } else {
                    verticalColumnBody(now: now, isTaskRunning: isTaskRunning, showRecentDone: showRecentDone)
                }
            }
        }
    }

    // Compact 1-click Dock Position Switcher (`◧` Left Column • `▬` Top Bar • `◨` Right Column) + Drag Grip (`⠿`)
    private var dockLayoutControls: some View {
        HStack(spacing: 3) {
            Image(systemName: "circle.grid.2x3.fill")
                .font(.system(size: 8.5))
                .foregroundStyle(HackerTheme.textMuted)
                .help("Drag anywhere on this bar to reposition")

            dockMiniBtn(icon: "sidebar.left", target: .leftColumn, tooltip: "Dock as Left Vertical Column")
            dockMiniBtn(icon: "menubar.rectangle", target: .topBar, tooltip: "Top Horizontal Command Bar")
            dockMiniBtn(icon: "sidebar.right", target: .rightColumn, tooltip: "Dock as Right Vertical Column")
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 2.5)
        .background(RoundedRectangle(cornerRadius: 5).fill(HackerTheme.obsidian))
    }

    private func dockMiniBtn(icon: String, target: HUDDockLayout, tooltip: String) -> some View {
        let active = (state.hudDockLayout == target)
        return Button {
            state.hudDockLayout = target
        } label: {
            Image(systemName: icon)
                .font(.system(size: 9.5, weight: .bold))
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 3.5).fill(active ? HackerTheme.electricCyan.opacity(0.25) : Color.clear))
                .foregroundStyle(active ? HackerTheme.electricCyan : HackerTheme.textMuted)
        }
        .buttonStyle(.plain)
        .help(tooltip)
    }

    @ViewBuilder
    private func horizontalTopBarBody(now: Date, isTaskRunning: Bool, showRecentDone: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
                    // ROW 1: Core Status, Pinned Working App Lock, Control/Feedback Modes, Dock Switcher & Live Voice Waveform
                    HStack(spacing: 9) {
                        dockLayoutControls

                        ZStack {
                            if isTaskRunning {
                                Circle()
                                    .stroke(HackerTheme.electricCyan.opacity(0.65), lineWidth: 1.8)
                                    .frame(width: 15, height: 15)
                            }
                            Circle()
                                .fill(isTaskRunning ? HackerTheme.electricCyan : state.brainStatus.color)
                                .frame(width: 8.5, height: 8.5)
                                .shadow(color: isTaskRunning ? HackerTheme.electricCyan : state.brainStatus.color, radius: 6)
                        }

                        Text("TANDEM")
                            .font(.system(size: 11.5, weight: .black, design: .monospaced))
                            .foregroundStyle(HackerTheme.neonEmerald)

                        Text("//")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundStyle(HackerTheme.textMuted)

                        Text(isTaskRunning ? "WORKING (\(max(1, state.activeTaskCount)) ACTIVE)" : state.brainStatus.rawValue)
                            .font(.system(size: 11, weight: .heavy, design: .monospaced))
                            .foregroundStyle(isTaskRunning ? HackerTheme.electricCyan : HackerTheme.textPrimary)
                            .lineLimit(1)

                        // Pinned Working-App Context Lock Badge
                        HStack(spacing: 4) {
                            Image(systemName: state.pinnedAppName.isEmpty ? "macwindow" : "pin.fill")
                                .font(.system(size: 9.5, weight: .bold))
                            Text(state.pinnedAppName.isEmpty ? "APP: AUTO" : "LOCKED: \(state.pinnedAppName.uppercased())")
                                .font(.system(size: 10, weight: .heavy, design: .monospaced))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill((state.pinnedAppName.isEmpty ? HackerTheme.textMuted : HackerTheme.cyberViolet).opacity(0.24)))
                        .overlay(Capsule().strokeBorder(state.pinnedAppName.isEmpty ? HackerTheme.textMuted.opacity(0.35) : HackerTheme.cyberViolet.opacity(0.85), lineWidth: 1))
                        .foregroundStyle(state.pinnedAppName.isEmpty ? HackerTheme.textSecondary : HackerTheme.textPrimary)

                        if state.isTeachRecording {
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(HackerTheme.dangerCrimson)
                                    .frame(width: 7, height: 7)
                                Text("TEACHING (\(state.teachRecordedStepCount))")
                                    .font(.system(size: 9.5, weight: .black, design: .monospaced))
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(HackerTheme.dangerCrimson.opacity(0.24)))
                            .overlay(Capsule().strokeBorder(HackerTheme.dangerCrimson, lineWidth: 1))
                            .foregroundStyle(HackerTheme.textPrimary)
                        }

                        Spacer(minLength: 4)

                        Text(state.controlMode.title)
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(state.controlMode.accent)

                        Text("•")
                            .foregroundStyle(HackerTheme.textMuted)

                        Text(state.feedbackMode.title)
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(state.feedbackMode.accent)

                        // Live 8-bar mini voice meter
                        HStack(spacing: 1.5) {
                            ForEach(0..<8, id: \.self) { idx in
                                let val = state.waveformBars[min(state.waveformBars.count - 1, idx * 3)]
                                RoundedRectangle(cornerRadius: 1)
                                    .fill(state.isVoiceDetected ? HackerTheme.neonEmerald : HackerTheme.cyberViolet.opacity(0.6))
                                    .frame(width: 2.2, height: max(3, val * 14))
                            }
                        }
                        .frame(height: 14)
                    }

                    Divider()
                        .background(HackerTheme.textMuted.opacity(0.25))

                    // ROW 2: Live Task Progress / Last Heard Voice Instruction / Explicit IDLE Guarantee
                    if isTaskRunning {
                        let elapsed = Int(max(0, now.timeIntervalSince(state.activeTaskStartedAt ?? now)))
                        let stepTag: String = {
                            if state.activeTaskTotalSteps > 0 {
                                return "STEP \(max(1, state.activeTaskStep))/\(state.activeTaskTotalSteps)"
                            }
                            return "RUNNING"
                        }()
                        let titleTxt = !state.activeTaskTitle.isEmpty ? state.activeTaskTitle : state.activeBuilderTask
                        let detailTxt = state.activeTaskDetail

                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 8) {
                                Text("⚡ [\(stepTag) • \(String(format: "%02d:%02d", elapsed / 60, elapsed % 60))]")
                                    .font(.system(size: 11, weight: .black, design: .monospaced))
                                    .foregroundStyle(HackerTheme.electricCyan)

                                Text(titleTxt)
                                    .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                                    .foregroundStyle(HackerTheme.textPrimary)
                                    .lineLimit(1)

                                if !detailTxt.isEmpty {
                                    Text("— \(detailTxt)")
                                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                                        .foregroundStyle(HackerTheme.neonEmerald)
                                        .lineLimit(1)
                                }

                                Spacer(minLength: 4)

                                Text("⎋⎋ STOP")
                                    .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(RoundedRectangle(cornerRadius: 4).fill(HackerTheme.dangerCrimson.opacity(0.25)))
                                    .foregroundStyle(HackerTheme.dangerCrimson)
                            }

                            // Glowing Step Progress Bar
                            GeometryReader { barGeo in
                                let frac: CGFloat = state.activeTaskTotalSteps > 0
                                    ? min(1.0, max(0.12, CGFloat(state.activeTaskStep) / CGFloat(state.activeTaskTotalSteps)))
                                    : CGFloat(0.25 + 0.55 * abs(sin(now.timeIntervalSinceReferenceDate * 1.6)))
                                ZStack(alignment: .leading) {
                                    Capsule()
                                        .fill(HackerTheme.obsidian)
                                        .frame(height: 4)
                                    Capsule()
                                        .fill(
                                            LinearGradient(
                                                colors: [HackerTheme.neonEmerald, HackerTheme.electricCyan, HackerTheme.cyberViolet],
                                                startPoint: .leading,
                                                endPoint: .trailing
                                            )
                                        )
                                        .frame(width: barGeo.size.width * frac, height: 4)
                                }
                            }
                            .frame(height: 4)
                        }
                    } else if showRecentDone {
                        HStack(spacing: 8) {
                            Text("✓ TASK COMPLETE")
                                .font(.system(size: 11, weight: .black, design: .monospaced))
                                .foregroundStyle(HackerTheme.neonEmerald)
                            Text(state.lastCompletedSummary)
                                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(HackerTheme.textPrimary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text("IDLE")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundStyle(HackerTheme.textMuted)
                        }
                    } else if !state.apiKeyConfigured {
                        HStack(spacing: 8) {
                            Text("⚠️ NO API KEY")
                                .font(.system(size: 10.5, weight: .black, design: .monospaced))
                                .foregroundStyle(HackerTheme.warningAmber)
                            Text("• Paste your GEMINI_API_KEY in Tandem Control Deck and click SAVE KEY")
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(HackerTheme.textPrimary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                        }
                    } else {
                        HStack(spacing: 8) {
                            Text("● IDLE (0 TASKS)")
                                .font(.system(size: 10.5, weight: .heavy, design: .monospaced))
                                .foregroundStyle(state.brainStatus == .parked ? HackerTheme.warningAmber : HackerTheme.neonEmerald)

                            if !state.lastHeardCommand.isEmpty {
                                Text("•")
                                    .foregroundStyle(HackerTheme.textMuted)
                                Text("LAST HEARD: \"\(state.lastHeardCommand)\"")
                                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                                    .foregroundStyle(HackerTheme.textSecondary)
                                    .lineLimit(1)
                            } else {
                                Text("• Hands-free voice ready — speak any command")
                                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                                    .foregroundStyle(HackerTheme.textMuted)
                            }
                            Spacer(minLength: 4)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .frame(width: 780)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(HackerTheme.voidBlack.opacity(0.94))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: isTaskRunning
                                    ? [HackerTheme.electricCyan, HackerTheme.neonEmerald]
                                    : [HackerTheme.neonEmerald.opacity(0.65), HackerTheme.cyberViolet.opacity(0.65)],
                                startPoint: .leading,
                                endPoint: .trailing
                            ),
                            lineWidth: isTaskRunning ? 1.8 : 1.2
                        )
                )
                .shadow(color: Color.black.opacity(0.62), radius: 14, x: 0, y: 5)
    }

    // Vertical Side-Column Dock View (`◧` Left Edge or `◨` Right Edge — also freely draggable!)
    @ViewBuilder
    private func verticalColumnBody(now: Date, isTaskRunning: Bool, showRecentDone: Bool) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Circle()
                    .fill(isTaskRunning ? HackerTheme.electricCyan : state.brainStatus.color)
                    .frame(width: 8.5, height: 8.5)
                    .shadow(color: isTaskRunning ? HackerTheme.electricCyan : state.brainStatus.color, radius: 5)
                Text("TANDEM")
                    .font(.system(size: 12, weight: .black, design: .monospaced))
                    .foregroundStyle(HackerTheme.neonEmerald)
                Spacer()
                dockLayoutControls
            }

            Text(isTaskRunning ? "WORKING (\(max(1, state.activeTaskCount)) ACTIVE)" : state.brainStatus.rawValue)
                .font(.system(size: 10.5, weight: .heavy, design: .monospaced))
                .foregroundStyle(isTaskRunning ? HackerTheme.electricCyan : HackerTheme.textPrimary)

            // Locked App Pill
            HStack(spacing: 5) {
                Image(systemName: state.pinnedAppName.isEmpty ? "macwindow" : "pin.fill")
                    .font(.system(size: 9.5, weight: .bold))
                Text(state.pinnedAppName.isEmpty ? "APP: AUTO" : "LOCKED: \(state.pinnedAppName.uppercased())")
                    .font(.system(size: 10, weight: .heavy, design: .monospaced))
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6).fill((state.pinnedAppName.isEmpty ? HackerTheme.textMuted : HackerTheme.cyberViolet).opacity(0.22)))
            .foregroundStyle(HackerTheme.textPrimary)

            // Modes & Draft Gate Badges
            HStack(spacing: 6) {
                Text(state.controlMode.title)
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(state.controlMode.accent)
                Text("•")
                    .foregroundStyle(HackerTheme.textMuted)
                Text(state.feedbackMode.title)
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(state.feedbackMode.accent)
            }

            HStack(spacing: 6) {
                Text(state.confirmBeforeSend ? "✍️ DRAFT GATE: ON" : "⚡ AUTO-SEND: ON")
                    .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                    .foregroundStyle(state.confirmBeforeSend ? HackerTheme.electricCyan : HackerTheme.warningAmber)
                if state.isTeachRecording {
                    Text("• 🔴 TEACH (\(state.teachRecordedStepCount))")
                        .font(.system(size: 9.5, weight: .black, design: .monospaced))
                        .foregroundStyle(HackerTheme.dangerCrimson)
                }
            }

            // Live 16-bar Voice Spectrum
            HStack(alignment: .bottom, spacing: 2.5) {
                ForEach(0..<16, id: \.self) { idx in
                    let val = state.waveformBars[min(state.waveformBars.count - 1, Int(Double(idx) * 1.4))]
                    RoundedRectangle(cornerRadius: 1)
                        .fill(state.isVoiceDetected ? HackerTheme.neonEmerald : HackerTheme.cyberViolet.opacity(0.55))
                        .frame(maxWidth: .infinity)
                        .frame(height: max(3, val * 22))
                }
            }
            .frame(height: 24)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6).fill(HackerTheme.obsidian))

            Divider().background(HackerTheme.textMuted.opacity(0.25))

            if isTaskRunning {
                let elapsed = Int(max(0, now.timeIntervalSince(state.activeTaskStartedAt ?? now)))
                let stepTag = state.activeTaskTotalSteps > 0
                    ? "STEP \(max(1, state.activeTaskStep))/\(state.activeTaskTotalSteps)"
                    : "RUNNING"
                let titleTxt = !state.activeTaskTitle.isEmpty ? state.activeTaskTitle : state.activeBuilderTask
                Text("⚡ [\(stepTag) • \(String(format: "%02d:%02d", elapsed / 60, elapsed % 60))]")
                    .font(.system(size: 10.5, weight: .black, design: .monospaced))
                    .foregroundStyle(HackerTheme.electricCyan)
                Text(titleTxt)
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(HackerTheme.textPrimary)
                    .lineLimit(2)
                if !state.activeTaskDetail.isEmpty {
                    Text(state.activeTaskDetail)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(HackerTheme.neonEmerald)
                        .lineLimit(2)
                }
            } else if showRecentDone {
                Text("✓ TASK COMPLETE")
                    .font(.system(size: 10.5, weight: .black, design: .monospaced))
                    .foregroundStyle(HackerTheme.neonEmerald)
                Text(state.lastCompletedSummary)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(HackerTheme.textPrimary)
                    .lineLimit(3)
            } else {
                Text("● IDLE (0 TASKS)")
                    .font(.system(size: 10.5, weight: .heavy, design: .monospaced))
                    .foregroundStyle(state.brainStatus == .parked ? HackerTheme.warningAmber : HackerTheme.neonEmerald)
                if !state.lastHeardCommand.isEmpty {
                    Text("HEARD: \"\(state.lastHeardCommand)\"")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(HackerTheme.textSecondary)
                        .lineLimit(3)
                }
            }
        }
        .padding(13)
        .frame(width: 262)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(HackerTheme.voidBlack.opacity(0.95))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: isTaskRunning
                            ? [HackerTheme.electricCyan, HackerTheme.neonEmerald]
                            : [HackerTheme.neonEmerald.opacity(0.65), HackerTheme.cyberViolet.opacity(0.65)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: isTaskRunning ? 1.8 : 1.2
                )
        )
        .shadow(color: Color.black.opacity(0.65), radius: 14, x: 0, y: 5)
    }
}

struct SubtitlePillView: View {
    let speaker: String
    let text: String
    let accent: Color

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("[\(speaker)]")
                .font(.system(size: 12.5, weight: .heavy, design: .monospaced))
                .foregroundStyle(accent)

            Text(text)
                .font(.system(size: 15.5, weight: .medium, design: .default))
                .foregroundStyle(HackerTheme.textPrimary)
                .multilineTextAlignment(.leading)
                .lineLimit(4)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .frame(maxWidth: 820)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(HackerTheme.voidBlack.opacity(0.94))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [accent.opacity(0.85), HackerTheme.cyberViolet.opacity(0.65)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.5
                )
        )
        .shadow(color: Color.black.opacity(0.65), radius: 18, x: 0, y: 6)
    }
}

struct SafetyShieldBannerView: View {
    let prompt: SafetyPrompt

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "exclamationmark.shield.fill")
                    .foregroundStyle(HackerTheme.dangerCrimson)
                Text("HIGH-RISK ACTION INTERCEPTED // HUMAN CONFIRMATION REQUIRED")
                    .font(.system(size: 11.5, weight: .heavy, design: .monospaced))
                    .foregroundStyle(HackerTheme.dangerCrimson)
            }

            Text(prompt.actionSummary)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(HackerTheme.textPrimary)

            if !prompt.commandPreview.isEmpty {
                Text(prompt.commandPreview)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(HackerTheme.warningAmber)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 6).fill(HackerTheme.obsidian))
            }

            HStack(spacing: 16) {
                Text("[↵ RETURN] AUTHORIZE")
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundStyle(HackerTheme.neonEmerald)
                Text("[⎋ ESC] ABORT")
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundStyle(HackerTheme.dangerCrimson)
                Spacer()
                Text(prompt.riskReason)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(HackerTheme.textSecondary)
            }
        }
        .padding(16)
        .frame(width: 620)
        .background(RoundedRectangle(cornerRadius: 12).fill(HackerTheme.voidBlack.opacity(0.96)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(HackerTheme.dangerCrimson, lineWidth: 2))
        .shadow(color: HackerTheme.dangerCrimson.opacity(0.35), radius: 20)
    }
}

// MARK: - Floating Spotlight-Style Cyberpunk Command Bar (Cmd + Shift + Space)

struct FloatingCommandConsoleView: View {
    @ObservedObject var state: AppState
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 12) {
            Text("TANDEM>")
                .font(.system(size: 14, weight: .heavy, design: .monospaced))
                .foregroundStyle(HackerTheme.neonEmerald)

            TextField("Issue tactical command or co-build instruction (Enter to send, Esc to close)...", text: $state.commandBarText)
                .textFieldStyle(.plain)
                .font(.system(size: 15, weight: .medium, design: .monospaced))
                .foregroundStyle(HackerTheme.textPrimary)
                .focused($focused)
                .onSubmit {
                    let trimmed = state.commandBarText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    state.commandBarText = ""
                    state.isCommandBarVisible = false
                    state.log(.voice, "Console > \(trimmed)")
                    state.onUserCommandSubmitted?(trimmed)
                }

            Text(state.controlMode == .split ? "SPLIT" : "FULL")
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(state.controlMode.accent.opacity(0.18)))
                .foregroundStyle(state.controlMode.accent)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(HackerTheme.voidBlack.opacity(0.96))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [HackerTheme.neonEmerald, HackerTheme.cyberViolet],
                        startPoint: .leading,
                        endPoint: .trailing
                    ),
                    lineWidth: 1.8
                )
        )
        .onAppear {
            focused = true
        }
    }
}
