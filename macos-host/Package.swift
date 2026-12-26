// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "TandemHost",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "TandemHost", targets: ["TandemHost"])
    ],
    targets: [
        .executableTarget(
            name: "TandemHost",
            path: "Sources/TandemHost",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("Network"),
                .linkedFramework("Carbon")
            ]
        )
    ]
)
