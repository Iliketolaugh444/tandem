import Foundation
import AppKit
import CoreGraphics
import ScreenCaptureKit
import Vision

struct CapturedFrameResult {
    let skipped: Bool
    let diffPercent: Double
    let jpegBase64: String?
    let width: Int
    let height: Int
    let screenWidth: Int
    let screenHeight: Int
    let permissionGranted: Bool
    let errorMessage: String?
}

final class ScreenCaptureEngine: @unchecked Sendable {
    static let shared = ScreenCaptureEngine()

    private let lock = NSLock()
    private var previousSignature: [UInt8]? = nil
    private let gridSize = 32 // 32x32x3 = 3072-byte perceptual RGB grid

    private init() {}

    func checkPermission(promptIfNeeded: Bool = false) -> Bool {
        let granted = promptIfNeeded ? CGRequestScreenCaptureAccess() : CGPreflightScreenCaptureAccess()
        Task { @MainActor in
            AppState.shared.screenPermissionGranted = granted
        }
        return granted
    }

    func resetDiffBaseline() {
        lock.lock()
        previousSignature = nil
        lock.unlock()
    }

    /// Captures the main display via ScreenCaptureKit, applies the local M4 perceptual diff gate,
    /// and encodes a compact JPEG only when the screen meaningfully changed (or `force == true`).
    func captureScreenFrame(
        maxDimension: Int = 1024,
        jpegQuality: CGFloat = 0.72,
        diffThreshold: Double = 1.0,
        force: Bool = false
    ) async -> CapturedFrameResult {
        let targetDispID = DisplayGeometry.activeTargetDisplayID()
        let mainBounds = DisplayGeometry.quartzBounds(for: targetDispID)
        let screenW = Int(mainBounds.width)
        let screenH = Int(mainBounds.height)

        guard checkPermission(promptIfNeeded: false) else {
            return CapturedFrameResult(
                skipped: true,
                diffPercent: 0.0,
                jpegBase64: nil,
                width: 0,
                height: 0,
                screenWidth: screenW,
                screenHeight: screenH,
                permissionGranted: false,
                errorMessage: "Screen Recording permission not yet granted in macOS System Settings."
            )
        }

        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first(where: { $0.displayID == targetDispID }) ?? content.displays.first else {
                return CapturedFrameResult(
                    skipped: true,
                    diffPercent: 0.0,
                    jpegBase64: nil,
                    width: 0,
                    height: 0,
                    screenWidth: screenW,
                    screenHeight: screenH,
                    permissionGranted: true,
                    errorMessage: "No active display found."
                )
            }
            DisplayGeometry.recordCapturedDisplay(display.displayID)

            // Exclude Tandem's own floating HUD overlay so Gemini sees clean apps beneath it
            let excludedWindows = content.windows.filter { win in
                win.owningApplication?.bundleIdentifier == Bundle.main.bundleIdentifier &&
                (win.title == "TandemOverlayHUD")
            }
            let filter = SCContentFilter(display: display, excludingWindows: excludedWindows)

            let scale = min(1.0, Double(maxDimension) / Double(max(display.width, display.height)))
            let targetW = max(320, Int(Double(display.width) * scale))
            let targetH = max(200, Int(Double(display.height) * scale))

            let config = SCStreamConfiguration()
            config.width = targetW
            config.height = targetH
            config.showsCursor = true
            config.capturesAudio = false

            let cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)

            let currentSig = computePerceptualSignature(cgImage)
            let (diffPercent, shouldSkip): (Double, Bool) = lock.withLock {
                var computedDiff = 100.0
                var skip = false
                if let prev = previousSignature, prev.count == currentSig.count, !currentSig.isEmpty {
                    var totalDelta: Int = 0
                    for i in 0..<currentSig.count {
                        totalDelta += abs(Int(currentSig[i]) - Int(prev[i]))
                    }
                    computedDiff = (Double(totalDelta) / Double(currentSig.count * 255)) * 100.0
                    if !force && computedDiff < diffThreshold {
                        skip = true
                    } else {
                        previousSignature = currentSig
                    }
                } else {
                    previousSignature = currentSig
                }
                return (computedDiff, skip)
            }

            if shouldSkip {
                await MainActor.run {
                    AppState.shared.framesSkippedByDiff += 1
                    AppState.shared.lastFrameDiffPercent = diffPercent
                    AppState.shared.estimatedTokensSaved += 258
                }
                return CapturedFrameResult(
                    skipped: true,
                    diffPercent: diffPercent,
                    jpegBase64: nil,
                    width: targetW,
                    height: targetH,
                    screenWidth: display.width,
                    screenHeight: display.height,
                    permissionGranted: true,
                    errorMessage: nil
                )
            }

            guard let jpegData = encodeJPEG(cgImage, quality: jpegQuality) else {
                return CapturedFrameResult(
                    skipped: true,
                    diffPercent: diffPercent,
                    jpegBase64: nil,
                    width: targetW,
                    height: targetH,
                    screenWidth: display.width,
                    screenHeight: display.height,
                    permissionGranted: true,
                    errorMessage: "Failed to encode JPEG frame."
                )
            }

            let b64 = jpegData.base64EncodedString()
            await MainActor.run {
                AppState.shared.framesCaptured += 1
                AppState.shared.lastFrameDiffPercent = diffPercent
            }

            return CapturedFrameResult(
                skipped: false,
                diffPercent: diffPercent,
                jpegBase64: b64,
                width: targetW,
                height: targetH,
                screenWidth: display.width,
                screenHeight: display.height,
                permissionGranted: true,
                errorMessage: nil
            )
        } catch {
            return CapturedFrameResult(
                skipped: true,
                diffPercent: 0.0,
                jpegBase64: nil,
                width: 0,
                height: 0,
                screenWidth: screenW,
                screenHeight: screenH,
                permissionGranted: checkPermission(promptIfNeeded: false),
                errorMessage: error.localizedDescription
            )
        }
    }

    /// Foveated High-Resolution Retina Crop of a specific screen region `(x, y, width, height)` in screen points.
    func captureRetinaCrop(x: Double, y: Double, width: Double, height: Double, jpegQuality: CGFloat = 0.85) async -> CapturedFrameResult {
        guard checkPermission(promptIfNeeded: false) else {
            return CapturedFrameResult(
                skipped: true, diffPercent: 0, jpegBase64: nil, width: 0, height: 0,
                screenWidth: 0, screenHeight: 0, permissionGranted: false,
                errorMessage: "Screen Recording permission required."
            )
        }

        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let pointDispID = DisplayGeometry.displayID(containing: CGPoint(x: x, y: y))
            guard let display = content.displays.first(where: { $0.displayID == pointDispID }) ?? content.displays.first else {
                return CapturedFrameResult(
                    skipped: true, diffPercent: 0, jpegBase64: nil, width: 0, height: 0,
                    screenWidth: 0, screenHeight: 0, permissionGranted: true,
                    errorMessage: "No display available."
                )
            }
            let dispBounds = DisplayGeometry.quartzBounds(for: display.displayID)
            let localX = x - Double(dispBounds.minX)
            let localY = y - Double(dispBounds.minY)

            let filter = SCContentFilter(display: display, excludingWindows: [])
            let clampedX = max(0, min(Double(display.width - 16), localX))
            let clampedY = max(0, min(Double(display.height - 16), localY))
            let clampedW = max(32, min(Double(display.width) - clampedX, width))
            let clampedH = max(32, min(Double(display.height) - clampedY, height))

            let config = SCStreamConfiguration()
            config.sourceRect = CGRect(x: clampedX, y: clampedY, width: clampedW, height: clampedH)
            // Capture at 2x Retina clarity for tiny UI controls/text
            config.width = Int(clampedW * 2.0)
            config.height = Int(clampedH * 2.0)
            config.showsCursor = true

            let cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            let jpegData = encodeJPEG(cgImage, quality: jpegQuality)

            return CapturedFrameResult(
                skipped: jpegData == nil,
                diffPercent: 100.0,
                jpegBase64: jpegData?.base64EncodedString(),
                width: cgImage.width,
                height: cgImage.height,
                screenWidth: display.width,
                screenHeight: display.height,
                permissionGranted: true,
                errorMessage: jpegData == nil ? "JPEG encoding failed" : nil
            )
        } catch {
            return CapturedFrameResult(
                skipped: true, diffPercent: 0, jpegBase64: nil, width: 0, height: 0,
                screenWidth: 0, screenHeight: 0, permissionGranted: true,
                errorMessage: error.localizedDescription
            )
        }
    }

    private func computePerceptualSignature(_ image: CGImage) -> [UInt8] {
        let count = gridSize * gridSize * 4
        var raw = [UInt8](repeating: 0, count: count)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &raw,
            width: gridSize,
            height: gridSize,
            bitsPerComponent: 8,
            bytesPerRow: gridSize * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return []
        }
        ctx.interpolationQuality = .low
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: gridSize, height: gridSize))

        var rgb = [UInt8]()
        rgb.reserveCapacity(gridSize * gridSize * 3)
        for i in stride(from: 0, to: count, by: 4) {
            rgb.append(raw[i])
            rgb.append(raw[i + 1])
            rgb.append(raw[i + 2])
        }
        return rgb
    }

    private func encodeJPEG(_ cgImage: CGImage, quality: CGFloat) -> Data? {
        let bitmapRep = NSBitmapImageRep(cgImage: cgImage)
        return bitmapRep.representation(using: .jpeg, properties: [.compressionFactor: quality])
    }

    // MARK: - Universal Apple M4 Neural Engine `Vision` OCR Fallback (`findAndClickByVisionOCR`)

    /// Pure-Pixel Fallback Clicker (`<30ms` on Apple Silicon Neural Engine, 0 API tokens, 100% App-Agnostic!):
    /// Runs ONLY when `AccessibilityMapper.findAndClickByText` comes up empty (e.g. dormant background split-view apps,
    /// custom canvases, games, SDL/CEF apps, PDFs, or unlabelled UI toolkits). If a human can read the words on screen,
    /// `VNRecognizeTextRequest` reads the exact rendered characters & sub-phrase bounding box and clicks dead-center!
    func findAndClickByVisionOCR(
        targetText: String,
        nearText: String = "",
        appName: String = "",
        allowCrossApp: Bool = false
    ) async -> [String: Any] {
        guard checkPermission(promptIfNeeded: false) else {
            return ["success": false, "error": "Screen Recording permission required for Vision OCR fallback."]
        }
        var rawNeedle = targetText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while rawNeedle.hasSuffix("...") || rawNeedle.hasSuffix("…") {
            if rawNeedle.hasSuffix("...") { rawNeedle.removeLast(3) }
            else if rawNeedle.hasSuffix("…") { rawNeedle.removeLast(1) }
            rawNeedle = rawNeedle.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let needle = rawNeedle
        guard needle.count >= 2 else {
            return ["success": false, "error": "target_text too short for Vision OCR."]
        }
        let nearNeedle = nearText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let cleanApp = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetApp: NSRunningApplication? = {
            if cleanApp.isEmpty || cleanApp.lowercased() == "auto" { return nil }
            if cleanApp.lowercased() == "browser" || cleanApp.lowercased() == "auto_browser" {
                return AccessibilityMapper.shared.resolveBrowserApp(preferred: "auto")
            }
            return WindowStateManager.shared.findRunningApp(named: cleanApp)
        }()

        let dispID = DisplayGeometry.activeTargetDisplayID(forApp: targetApp)
        let dispBounds = DisplayGeometry.quartzBounds(for: dispID)

        // Build allowed screen region(s): targetApp's visible window rects first (plus full-screen cross-pane fallback if allowed!)
        var targetAppWindowRects: [CGRect] = []
        if let app = targetApp {
            let snap = WindowStateManager.shared.snapshot(for: app)
            for w in snap.windows where !w.minimized {
                let r = CGRect(x: CGFloat(w.x), y: CGFloat(w.y), width: CGFloat(w.width), height: CGFloat(w.height)).insetBy(dx: -12, dy: -12)
                if r.intersects(dispBounds) {
                    targetAppWindowRects.append(r)
                }
            }
        }

        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first(where: { $0.displayID == dispID }) ?? content.displays.first else {
                return ["success": false, "error": "No active display available for Vision OCR."]
            }

            // Exclude Tandem's own Control Deck & HUD windows so OCR never clicks Tandem's own log text!
            let tandemBundle = Bundle.main.bundleIdentifier
            let excludedWindows = content.windows.filter { $0.owningApplication?.bundleIdentifier == tandemBundle }
            let filter = SCContentFilter(display: display, excludingWindows: excludedWindows)

            let scale = min(1.5, 2560.0 / Double(max(display.width, display.height)))
            let cfg = SCStreamConfiguration()
            cfg.width = max(640, Int(Double(display.width) * scale))
            cfg.height = max(400, Int(Double(display.height) * scale))
            cfg.showsCursor = false
            cfg.capturesAudio = false

            let cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)

            struct OCRHit {
                let label: String
                let rect: CGRect
                var score: Double
                let inPrimaryApp: Bool
            }

            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false

            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            try handler.perform([request])
            let observations = request.results ?? []

            var hits: [OCRHit] = []
            var nearCenters: [CGPoint] = []

            for obs in observations {
                guard let top = obs.topCandidates(1).first else { continue }
                let fullLine = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
                if fullLine.isEmpty { continue }
                let lowLine = fullLine.lowercased()

                let obsBox = obs.boundingBox
                let lineRect = CGRect(
                    x: dispBounds.minX + obsBox.minX * dispBounds.width,
                    y: dispBounds.minY + (1.0 - obsBox.maxY) * dispBounds.height,
                    width: obsBox.width * dispBounds.width,
                    height: obsBox.height * dispBounds.height
                )
                // Skip top 24pt macOS system clock/menu bar unless user explicitly asked for a menu item
                if lineRect.midY < dispBounds.minY + 24.0 { continue }

                if !nearNeedle.isEmpty && lowLine.contains(nearNeedle) {
                    nearCenters.append(CGPoint(x: lineRect.midX, y: lineRect.midY))
                }

                // Check exact, prefix, ellipsis-stem, or substring match
                var baseScore: Double = 0
                var matchedRect = lineRect

                if lowLine == needle {
                    baseScore = 1320
                } else if let range = fullLine.range(of: needle, options: [.caseInsensitive]) {
                    baseScore = (lowLine.hasPrefix(needle) || lowLine.hasSuffix(needle)) ? 940 : 620
                    if let subBox = try? top.boundingBox(for: range) {
                        let sb = subBox.boundingBox
                        if sb.width > 0.002 && sb.height > 0.002 {
                            matchedRect = CGRect(
                                x: dispBounds.minX + sb.minX * dispBounds.width,
                                y: dispBounds.minY + (1.0 - sb.maxY) * dispBounds.height,
                                width: sb.width * dispBounds.width,
                                height: sb.height * dispBounds.height
                            )
                        }
                    }
                } else if (lowLine.hasSuffix("…") || lowLine.hasSuffix("...")), lowLine.count >= 7 {
                    let stem = lowLine.replacingOccurrences(of: "...", with: "").replacingOccurrences(of: "…", with: "").trimmingCharacters(in: .whitespaces)
                    if stem.count >= 6 && needle.hasPrefix(stem) {
                        baseScore = 810
                    }
                }

                guard baseScore > 0, matchedRect.width >= 6, matchedRect.height >= 6 else { continue }
                let center = CGPoint(x: matchedRect.midX, y: matchedRect.midY)

                let insideTargetApp = targetAppWindowRects.isEmpty || targetAppWindowRects.contains(where: { $0.contains(center) })
                if !insideTargetApp && !allowCrossApp {
                    continue
                }

                // Prefer compact button/tab/sidebar labels over long multi-sentence chat paragraphs!
                if fullLine.count <= needle.count + 24 {
                    baseScore += 180
                } else if fullLine.count > needle.count + 48 {
                    baseScore -= 360
                }
                if insideTargetApp && !targetAppWindowRects.isEmpty {
                    baseScore += 240
                }

                hits.append(OCRHit(label: String(fullLine.prefix(90)), rect: matchedRect, score: baseScore, inPrimaryApp: insideTargetApp))
            }

            guard !hits.isEmpty else {
                return ["success": false, "error": "No visible text matching '\(targetText)' found via AX or M4 Vision OCR."]
            }

            for i in 0..<hits.count {
                if !nearCenters.isEmpty {
                    let c = CGPoint(x: hits[i].rect.midX, y: hits[i].rect.midY)
                    let minDist = nearCenters.map { hypot(c.x - $0.x, c.y - $0.y) }.min() ?? 9999
                    hits[i].score += 1400.0 / (1.0 + Double(minDist) / 55.0)
                }
            }

            hits.sort { $0.score > $1.score }
            let winner = hits[0]
            let clickCenter = CGPoint(x: winner.rect.midX, y: winner.rect.midY)
            DisplayGeometry.recordCapturedDisplay(dispID)
            let (normX, normY) = DisplayGeometry.normalize(point: clickCenter, in: dispBounds)

            // Resolve which visible window owns `clickCenter` so we activate the right split-view pane cleanly!
            var resolvedAppName = targetApp?.localizedName ?? cleanApp
            if let app = targetApp, winner.inPrimaryApp {
                _ = WindowStateManager.shared.forceActivateApp(app)
                usleep(20_000)
            } else if let infoList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
                for item in infoList where (item[kCGWindowLayer as String] as? Int) == 0 {
                    guard let b = item[kCGWindowBounds as String] as? [String: Any],
                          let pidNum = item[kCGWindowOwnerPID as String] as? Int32 else { continue }
                    let r = CGRect(
                        x: (b["X"] as? Double) ?? 0,
                        y: (b["Y"] as? Double) ?? 0,
                        width: (b["Width"] as? Double) ?? 0,
                        height: (b["Height"] as? Double) ?? 0
                    )
                    if r.contains(clickCenter),
                       let ownerApp = NSRunningApplication(processIdentifier: pid_t(pidNum)),
                       ownerApp.bundleIdentifier != tandemBundle {
                        resolvedAppName = ownerApp.localizedName ?? resolvedAppName
                        _ = WindowStateManager.shared.forceActivateApp(ownerApp)
                        usleep(20_000)
                        break
                    }
                }
            }

            await MainActor.run {
                AppState.shared.addAnnotation(
                    HUDAnnotation(
                        id: "ocr-\(UUID().uuidString.prefix(5))",
                        kind: .box,
                        x: Double(winner.rect.origin.x),
                        y: Double(winner.rect.origin.y),
                        width: Double(max(24.0, winner.rect.width)),
                        height: Double(max(18.0, winner.rect.height)),
                        toX: nil,
                        toY: nil,
                        label: "VISION LOCK // \(winner.label.prefix(24))",
                        color: "emerald",
                        expiresAt: Date().addingTimeInterval(2.0)
                    )
                )
            }

            let (ok, msg) = InputDriver.shared.clickPoint(clickCenter, button: "left", clickCount: 1, smoothMove: true, allowMagneticSnap: false)
            return [
                "success": ok,
                "matched_label": winner.label,
                "matched_role": "VisionOCR",
                "via_vision_ocr": true,
                "app_name": resolvedAppName,
                "cross_pane_switched": !winner.inPrimaryApp,
                "norm_x": normX,
                "norm_y": normY,
                "screen_x": Int(clickCenter.x),
                "screen_y": Int(clickCenter.y),
                "candidates_found": hits.count,
                "message": "M4 Vision OCR click on '\(winner.label)' -> \(msg)"
            ]
        } catch {
            return ["success": false, "error": "Vision OCR error: \(error.localizedDescription)"]
        }
    }
}
