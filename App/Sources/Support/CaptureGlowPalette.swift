// App/Sources/Support/CaptureGlowPalette.swift
import AppKit
import SharedKit
import SwiftUI

/// Visual tokens resolved from a `CaptureGlowTheme` so every capture surface
/// (selection frame, Prism Blade flash, glow cursor, Quick Access tray,
/// recording border, and floating controls ring) shares one cohesive palette.
struct CaptureGlowPalette {
    let theme: CaptureGlowTheme
    /// Primary crisp stroke / core light color.
    let coreNSColor: NSColor
    /// Outer bloom / aura color behind the core.
    let glowNSColor: NSColor
    /// Contrast under-stroke / halo so the light stays legible on any wallpaper.
    let shadeNSColor: NSColor
    /// Shadow color of the contrast under-stroke.
    let shadeShadowNSColor: NSColor
    /// Subtle fill tint used inside a dragged selection rectangle.
    let selectionFillNSColor: NSColor
    /// Subtle inner hairline inside the selection rectangle.
    let selectionInnerStrokeNSColor: NSColor
    /// Conic / angular gradient colors for circling borders, rings, and rainbow streaks.
    let ringNSColors: [NSColor]
    /// True for `.obsidian`, where the core is glossy dark and highlights are metallic silver.
    let isDarkCore: Bool
    /// True for `.rainbow`, where animated multi-hue spectrum strokes are used.
    let isRainbow: Bool

    var coreColor: Color { Color(nsColor: coreNSColor) }
    var glowColor: Color { Color(nsColor: glowNSColor) }
    var shadeColor: Color { Color(nsColor: shadeNSColor) }
    var ringColors: [Color] { ringNSColors.map(Color.init(nsColor:)) }
    var ringCGColors: [CGColor] { ringNSColors.map(\.cgColor) }

    /// Current screenshot theme palette from `AppSettings`.
    static var currentScreenshot: CaptureGlowPalette {
        CaptureGlowPalette(theme: AppSettings().screenshotGlowTheme)
    }

    /// Current recording theme palette from `AppSettings`.
    static var currentRecording: CaptureGlowPalette {
        CaptureGlowPalette(theme: AppSettings().recordingGlowTheme)
    }

    init(theme: CaptureGlowTheme) {
        self.theme = theme
        switch theme {
        case .white:
            coreNSColor = .white
            glowNSColor = NSColor(srgbRed: 0.84, green: 0.94, blue: 1.00, alpha: 1)
            shadeNSColor = NSColor.black.withAlphaComponent(0.45)
            shadeShadowNSColor = .black
            selectionFillNSColor = NSColor(white: 0.78, alpha: 0.18)
            selectionInnerStrokeNSColor = NSColor.white.withAlphaComponent(0.32)
            ringNSColors = [
                NSColor(srgbRed: 0.74, green: 0.80, blue: 0.88, alpha: 0.92),
                NSColor(srgbRed: 0.92, green: 0.96, blue: 1.00, alpha: 1.00),
                .white,
                NSColor(srgbRed: 0.80, green: 0.88, blue: 0.98, alpha: 0.95),
                NSColor(srgbRed: 0.74, green: 0.80, blue: 0.88, alpha: 0.92),
            ]
            isDarkCore = false
            isRainbow = false

        case .obsidian:
            // Glossy obsidian black with liquid-silver specular rim & sheen.
            coreNSColor = NSColor(srgbRed: 0.06, green: 0.07, blue: 0.10, alpha: 1)
            glowNSColor = NSColor(srgbRed: 0.86, green: 0.91, blue: 0.98, alpha: 1)
            shadeNSColor = NSColor(srgbRed: 0.94, green: 0.96, blue: 1.00, alpha: 0.78)
            shadeShadowNSColor = NSColor(srgbRed: 0.88, green: 0.93, blue: 1.00, alpha: 1)
            selectionFillNSColor = NSColor(srgbRed: 0.05, green: 0.06, blue: 0.09, alpha: 0.16)
            selectionInnerStrokeNSColor = NSColor(srgbRed: 0.92, green: 0.95, blue: 1.00, alpha: 0.55)
            ringNSColors = [
                NSColor(srgbRed: 0.05, green: 0.06, blue: 0.09, alpha: 1),
                NSColor(srgbRed: 0.14, green: 0.16, blue: 0.22, alpha: 1),
                NSColor(srgbRed: 0.94, green: 0.96, blue: 1.00, alpha: 1),
                NSColor(srgbRed: 0.18, green: 0.20, blue: 0.27, alpha: 1),
                NSColor(srgbRed: 0.04, green: 0.05, blue: 0.08, alpha: 1),
                NSColor(srgbRed: 0.58, green: 0.64, blue: 0.74, alpha: 1),
                NSColor(srgbRed: 0.05, green: 0.06, blue: 0.09, alpha: 1),
            ]
            isDarkCore = true
            isRainbow = false

        case .purple:
            coreNSColor = NSColor(srgbRed: 0.78, green: 0.56, blue: 1.00, alpha: 1)
            glowNSColor = NSColor(srgbRed: 0.58, green: 0.24, blue: 0.98, alpha: 1)
            shadeNSColor = NSColor.black.withAlphaComponent(0.50)
            shadeShadowNSColor = .black
            selectionFillNSColor = NSColor(srgbRed: 0.58, green: 0.24, blue: 0.98, alpha: 0.13)
            selectionInnerStrokeNSColor = NSColor(srgbRed: 0.88, green: 0.74, blue: 1.00, alpha: 0.42)
            ringNSColors = [
                NSColor(srgbRed: 0.42, green: 0.16, blue: 0.82, alpha: 1),
                NSColor(srgbRed: 0.66, green: 0.34, blue: 1.00, alpha: 1),
                NSColor(srgbRed: 0.92, green: 0.78, blue: 1.00, alpha: 1),
                NSColor(srgbRed: 0.74, green: 0.28, blue: 0.96, alpha: 1),
                NSColor(srgbRed: 0.42, green: 0.16, blue: 0.82, alpha: 1),
            ]
            isDarkCore = false
            isRainbow = false

        case .deepBlue:
            coreNSColor = NSColor(srgbRed: 0.26, green: 0.52, blue: 1.00, alpha: 1)
            glowNSColor = NSColor(srgbRed: 0.08, green: 0.28, blue: 0.82, alpha: 1)
            shadeNSColor = NSColor(srgbRed: 0.02, green: 0.06, blue: 0.18, alpha: 0.62)
            shadeShadowNSColor = NSColor(srgbRed: 0.02, green: 0.06, blue: 0.18, alpha: 1)
            selectionFillNSColor = NSColor(srgbRed: 0.08, green: 0.24, blue: 0.72, alpha: 0.15)
            selectionInnerStrokeNSColor = NSColor(srgbRed: 0.54, green: 0.74, blue: 1.00, alpha: 0.42)
            ringNSColors = [
                NSColor(srgbRed: 0.05, green: 0.16, blue: 0.52, alpha: 1),
                NSColor(srgbRed: 0.14, green: 0.38, blue: 0.92, alpha: 1),
                NSColor(srgbRed: 0.62, green: 0.82, blue: 1.00, alpha: 1),
                NSColor(srgbRed: 0.12, green: 0.28, blue: 0.78, alpha: 1),
                NSColor(srgbRed: 0.05, green: 0.16, blue: 0.52, alpha: 1),
            ]
            isDarkCore = false
            isRainbow = false

        case .yellow:
            coreNSColor = NSColor(srgbRed: 1.00, green: 0.91, blue: 0.32, alpha: 1)
            glowNSColor = NSColor(srgbRed: 1.00, green: 0.74, blue: 0.06, alpha: 1)
            shadeNSColor = NSColor.black.withAlphaComponent(0.54)
            shadeShadowNSColor = .black
            selectionFillNSColor = NSColor(srgbRed: 1.00, green: 0.82, blue: 0.14, alpha: 0.13)
            selectionInnerStrokeNSColor = NSColor(srgbRed: 1.00, green: 0.96, blue: 0.70, alpha: 0.45)
            ringNSColors = [
                NSColor(srgbRed: 0.94, green: 0.62, blue: 0.04, alpha: 1),
                NSColor(srgbRed: 1.00, green: 0.84, blue: 0.16, alpha: 1),
                NSColor(srgbRed: 1.00, green: 0.97, blue: 0.72, alpha: 1),
                NSColor(srgbRed: 1.00, green: 0.76, blue: 0.08, alpha: 1),
                NSColor(srgbRed: 0.94, green: 0.62, blue: 0.04, alpha: 1),
            ]
            isDarkCore = false
            isRainbow = false

        case .red:
            coreNSColor = NSColor(srgbRed: 1.00, green: 0.34, blue: 0.38, alpha: 1)
            glowNSColor = NSColor(srgbRed: 0.92, green: 0.12, blue: 0.20, alpha: 1)
            shadeNSColor = NSColor.black.withAlphaComponent(0.52)
            shadeShadowNSColor = .black
            selectionFillNSColor = NSColor(srgbRed: 0.94, green: 0.16, blue: 0.24, alpha: 0.13)
            selectionInnerStrokeNSColor = NSColor(srgbRed: 1.00, green: 0.66, blue: 0.68, alpha: 0.42)
            ringNSColors = [
                NSColor(srgbRed: 0.74, green: 0.06, blue: 0.14, alpha: 1),
                NSColor(srgbRed: 0.98, green: 0.22, blue: 0.28, alpha: 1),
                NSColor(srgbRed: 1.00, green: 0.72, blue: 0.74, alpha: 1),
                NSColor(srgbRed: 0.90, green: 0.14, blue: 0.22, alpha: 1),
                NSColor(srgbRed: 0.74, green: 0.06, blue: 0.14, alpha: 1),
            ]
            isDarkCore = false
            isRainbow = false

        case .cyan:
            coreNSColor = NSColor(srgbRed: 0.44, green: 0.92, blue: 1.00, alpha: 1)
            glowNSColor = NSColor(srgbRed: 0.08, green: 0.76, blue: 0.98, alpha: 1)
            shadeNSColor = NSColor.black.withAlphaComponent(0.48)
            shadeShadowNSColor = .black
            selectionFillNSColor = NSColor(srgbRed: 0.14, green: 0.78, blue: 0.98, alpha: 0.13)
            selectionInnerStrokeNSColor = NSColor(srgbRed: 0.76, green: 0.96, blue: 1.00, alpha: 0.45)
            ringNSColors = [
                NSColor(srgbRed: 0.06, green: 0.56, blue: 0.86, alpha: 1),
                NSColor(srgbRed: 0.20, green: 0.84, blue: 1.00, alpha: 1),
                NSColor(srgbRed: 0.82, green: 0.98, blue: 1.00, alpha: 1),
                NSColor(srgbRed: 0.14, green: 0.74, blue: 0.96, alpha: 1),
                NSColor(srgbRed: 0.06, green: 0.56, blue: 0.86, alpha: 1),
            ]
            isDarkCore = false
            isRainbow = false

        case .green:
            coreNSColor = NSColor(srgbRed: 0.40, green: 0.96, blue: 0.64, alpha: 1)
            glowNSColor = NSColor(srgbRed: 0.10, green: 0.80, blue: 0.44, alpha: 1)
            shadeNSColor = NSColor.black.withAlphaComponent(0.48)
            shadeShadowNSColor = .black
            selectionFillNSColor = NSColor(srgbRed: 0.14, green: 0.82, blue: 0.48, alpha: 0.13)
            selectionInnerStrokeNSColor = NSColor(srgbRed: 0.72, green: 1.00, blue: 0.84, alpha: 0.44)
            ringNSColors = [
                NSColor(srgbRed: 0.06, green: 0.58, blue: 0.32, alpha: 1),
                NSColor(srgbRed: 0.22, green: 0.88, blue: 0.54, alpha: 1),
                NSColor(srgbRed: 0.78, green: 1.00, blue: 0.88, alpha: 1),
                NSColor(srgbRed: 0.14, green: 0.78, blue: 0.44, alpha: 1),
                NSColor(srgbRed: 0.06, green: 0.58, blue: 0.32, alpha: 1),
            ]
            isDarkCore = false
            isRainbow = false

        case .pink:
            coreNSColor = NSColor(srgbRed: 1.00, green: 0.52, blue: 0.82, alpha: 1)
            glowNSColor = NSColor(srgbRed: 0.98, green: 0.22, blue: 0.62, alpha: 1)
            shadeNSColor = NSColor.black.withAlphaComponent(0.48)
            shadeShadowNSColor = .black
            selectionFillNSColor = NSColor(srgbRed: 0.98, green: 0.30, blue: 0.68, alpha: 0.13)
            selectionInnerStrokeNSColor = NSColor(srgbRed: 1.00, green: 0.78, blue: 0.92, alpha: 0.44)
            ringNSColors = [
                NSColor(srgbRed: 0.80, green: 0.14, blue: 0.48, alpha: 1),
                NSColor(srgbRed: 1.00, green: 0.36, blue: 0.72, alpha: 1),
                NSColor(srgbRed: 1.00, green: 0.82, blue: 0.93, alpha: 1),
                NSColor(srgbRed: 0.96, green: 0.24, blue: 0.62, alpha: 1),
                NSColor(srgbRed: 0.80, green: 0.14, blue: 0.48, alpha: 1),
            ]
            isDarkCore = false
            isRainbow = false

        case .rainbow:
            coreNSColor = .white
            glowNSColor = NSColor(srgbRed: 0.48, green: 0.76, blue: 1.00, alpha: 1)
            shadeNSColor = NSColor.black.withAlphaComponent(0.48)
            shadeShadowNSColor = .black
            selectionFillNSColor = NSColor(white: 0.84, alpha: 0.15)
            selectionInnerStrokeNSColor = NSColor.white.withAlphaComponent(0.40)
            ringNSColors = RecordingRainbow.nsColors
            isDarkCore = false
            isRainbow = true
        }
    }

    /// Samples a smoothly interpolated rainbow color for time `phase` (0...1),
    /// or returns `coreNSColor` for non-rainbow themes.
    func sampledNSColor(phase: CGFloat) -> NSColor {
        guard isRainbow, ringNSColors.count >= 2 else { return coreNSColor }
        let wrapped = phase - floor(phase)
        let scaled = wrapped * CGFloat(ringNSColors.count - 1)
        let idx = Int(scaled)
        let frac = scaled - CGFloat(idx)
        let c0 = ringNSColors[min(idx, ringNSColors.count - 1)]
        let c1 = ringNSColors[min(idx + 1, ringNSColors.count - 1)]
        return c0.blended(withFraction: frac, of: c1) ?? c0
    }
}
