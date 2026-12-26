import SwiftUI
import AppKit

/// High-contrast Cyberpunk / Tactical Hacker palette designed for deep dark surfaces
/// with crisp, effortless legibility on both opaque panels and transparent screen HUDs.
enum HackerTheme {
    // MARK: - Core Surfaces
    static let voidBlack      = Color(red: 0.024, green: 0.028, blue: 0.045) // #06070B
    static let obsidian       = Color(red: 0.047, green: 0.059, blue: 0.094) // #0C0F18
    static let panelBg        = Color(red: 0.067, green: 0.082, blue: 0.133) // #111522
    static let elevatedBg     = Color(red: 0.094, green: 0.118, blue: 0.188) // #181E30
    static let hudGlass       = Color(red: 0.031, green: 0.039, blue: 0.067).opacity(0.92)

    // MARK: - Signature Neon Accents
    static let neonEmerald    = Color(red: 0.000, green: 1.000, blue: 0.616) // #00FF9D
    static let matrixGreen    = Color(red: 0.086, green: 0.914, blue: 0.506) // #16E981
    static let cyberViolet    = Color(red: 0.678, green: 0.345, blue: 0.988) // #AD58FC
    static let deepPurple     = Color(red: 0.420, green: 0.165, blue: 0.851) // #6B2AD9
    static let electricCyan   = Color(red: 0.133, green: 0.827, blue: 0.933) // #22D3EE
    static let warningAmber   = Color(red: 0.984, green: 0.749, blue: 0.141) // #FBBF24
    static let dangerCrimson  = Color(red: 1.000, green: 0.200, blue: 0.400) // #FF3366

    // MARK: - High-Legibility Text Hierarchy
    static let textPrimary    = Color(red: 0.945, green: 0.965, blue: 0.988) // #F1F6FC (18:1 contrast)
    static let textSecondary  = Color(red: 0.631, green: 0.686, blue: 0.784) // #A1AFC8
    static let textMuted      = Color(red: 0.412, green: 0.471, blue: 0.580) // #697894

    // MARK: - NSColor Helpers for CoreGraphics / AppKit Drawing
    static let nsEmerald      = NSColor(calibratedRed: 0.000, green: 1.000, blue: 0.616, alpha: 1.0)
    static let nsViolet       = NSColor(calibratedRed: 0.678, green: 0.345, blue: 0.988, alpha: 1.0)
    static let nsCyan         = NSColor(calibratedRed: 0.133, green: 0.827, blue: 0.933, alpha: 1.0)
    static let nsAmber        = NSColor(calibratedRed: 0.984, green: 0.749, blue: 0.141, alpha: 1.0)
    static let nsCrimson      = NSColor(calibratedRed: 1.000, green: 0.200, blue: 0.400, alpha: 1.0)
    static let nsVoid         = NSColor(calibratedRed: 0.024, green: 0.028, blue: 0.045, alpha: 0.94)

    static func accentColor(named name: String) -> Color {
        switch name.lowercased() {
        case "violet", "purple": return cyberViolet
        case "cyan", "blue": return electricCyan
        case "amber", "yellow", "warning": return warningAmber
        case "crimson", "red", "danger": return dangerCrimson
        default: return neonEmerald
        }
    }

    static let cyberGradient = LinearGradient(
        colors: [neonEmerald.opacity(0.85), electricCyan.opacity(0.75), cyberViolet.opacity(0.85)],
        startPoint: .leading,
        endPoint: .trailing
    )

    static let cardBorderGradient = LinearGradient(
        colors: [neonEmerald.opacity(0.35), cyberViolet.opacity(0.35)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

struct HackerCardModifier: ViewModifier {
    var accent: Color = HackerTheme.neonEmerald
    var glowOpacity: Double = 0.14

    func body(content: Content) -> some View {
        content
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(HackerTheme.panelBg)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [accent.opacity(0.55), HackerTheme.cyberViolet.opacity(0.30)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
            )
            .shadow(color: accent.opacity(glowOpacity), radius: 10, x: 0, y: 2)
    }
}

extension View {
    func hackerCard(accent: Color = HackerTheme.neonEmerald, glow: Double = 0.14) -> some View {
        modifier(HackerCardModifier(accent: accent, glowOpacity: glow))
    }
}
