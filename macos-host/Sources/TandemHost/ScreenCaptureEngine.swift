import Foundation
import AppKit
import CoreGraphics
import ScreenCaptureKit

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
}
