// App/Sources/Support/LiquidGlass.swift
import AppKit
import SharedKit
import SwiftUI

extension View {
    /// Apple's Liquid Glass on macOS 26 and later, the closest material before.
    @ViewBuilder
    func liquidGlass<S: Shape>(in shape: S) -> some View {
#if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular, in: shape)
        } else {
            self.background(.ultraThinMaterial, in: shape)
        }
#else
        self.background(.ultraThinMaterial, in: shape)
#endif
    }
}

/// A small round native-glass close button for capture cards.
struct GlassCloseButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .bold))
                .frame(width: 24, height: 24)
                .liquidGlass(in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Close")
        .accessibilityLabel(Text("Close"))
    }
}

/// The colors of the light that circles a recording.
enum RecordingRainbow {
    static let nsColors: [NSColor] = [
        NSColor(srgbRed: 0.20, green: 0.55, blue: 1.00, alpha: 1),
        NSColor(srgbRed: 0.55, green: 0.35, blue: 1.00, alpha: 1),
        NSColor(srgbRed: 1.00, green: 0.25, blue: 0.60, alpha: 1),
        NSColor(srgbRed: 1.00, green: 0.45, blue: 0.20, alpha: 1),
        NSColor(srgbRed: 1.00, green: 0.80, blue: 0.20, alpha: 1),
        NSColor(srgbRed: 0.30, green: 0.85, blue: 0.55, alpha: 1),
        NSColor(srgbRed: 0.20, green: 0.55, blue: 1.00, alpha: 1),
    ]
    static let colors: [Color] = nsColors.map(Color.init(nsColor:))

    /// Seconds for one lap.
    static let lapDuration: TimeInterval = 4
}

struct GlowTimeline<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = false
    @ViewBuilder let content: (Date) -> Content

    var body: some View {
        TimelineView(.animation(paused: reduceMotion || !visible)) { frame in
            content(frame.date)
        }
        .background(WindowVisibility(visible: $visible))
    }
}

private struct WindowVisibility: NSViewRepresentable {
    @Binding var visible: Bool

    func makeNSView(context: Context) -> Probe { Probe() }

    func updateNSView(_ view: Probe, context: Context) {
        view.visibility = $visible
    }

    final class Probe: NSView {
        var visibility: Binding<Bool>?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            for event in [NSWindow.didChangeOcclusionStateNotification,
                          NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification] {
                center.removeObserver(self, name: event, object: nil)
                if let window {
                    center.addObserver(self, selector: #selector(windowChanged), name: event, object: window)
                }
            }
            refresh()
        }

        override func viewDidHide() {
            super.viewDidHide()
            refresh()
        }

        override func viewDidUnhide() {
            super.viewDidUnhide()
            refresh()
        }

        @objc private func windowChanged(_ notification: Notification) { refresh() }

        private func refresh() {
            // AppKit may attach the view during a SwiftUI update. Read the latest window after that pass.
            DispatchQueue.main.async { [weak self] in
                guard let self, let visibility else { return }
                let shown = !isHiddenOrHasHiddenAncestor && window?.isVisible == true
                    && window?.isMiniaturized == false && window?.occlusionState.contains(.visible) == true
                if visibility.wrappedValue != shown {
                    visibility.wrappedValue = shown
                }
            }
        }
    }
}

/// A themed glowing edge that keeps circling `shape`, like the recording border.
struct RainbowRing<S: InsettableShape>: View {
    let shape: S
    var lineWidth: CGFloat = 1.5
    var theme: CaptureGlowTheme? = nil

    @State private var storedTheme: CaptureGlowTheme = AppSettings().recordingGlowTheme

    private var activePalette: CaptureGlowPalette {
        CaptureGlowPalette(theme: theme ?? storedTheme)
    }

    var body: some View {
        let palette = activePalette
        GlowTimeline { date in
            let progress = date.timeIntervalSinceReferenceDate
                .truncatingRemainder(dividingBy: RecordingRainbow.lapDuration) / RecordingRainbow.lapDuration
            let gradient = AngularGradient(
                colors: palette.ringColors,
                center: .center,
                angle: .degrees(progress * 360)
            )
            ZStack {
                if palette.isDarkCore {
                    shape.strokeBorder(palette.shadeColor, lineWidth: lineWidth + 2)
                        .blur(radius: 2)
                }
                // Soft glow under a sharp edge.
                shape.strokeBorder(gradient, lineWidth: lineWidth * 3)
                    .blur(radius: 3)
                    .opacity(palette.isDarkCore ? 0.75 : 0.6)
                shape.strokeBorder(gradient, lineWidth: lineWidth)
            }
        }
        .allowsHitTesting(false)
        .onReceive(NotificationCenter.default.publisher(for: .captureGlowThemeChanged)) { _ in
            if theme == nil {
                storedTheme = AppSettings().recordingGlowTheme
            }
        }
    }
}

/// The themed light that marks a chosen item, like the light round a
/// capture: a faint edge with a bright streak that keeps circling
/// it, over a contrast pass so it still reads on any background.
struct LightRing<S: InsettableShape>: View {
    let shape: S
    var lineWidth: CGFloat = 1.5
    var theme: CaptureGlowTheme? = nil

    /// Seconds for one lap.
    static var lapDuration: TimeInterval { 2.4 }

    @State private var storedTheme: CaptureGlowTheme = AppSettings().screenshotGlowTheme

    private var activePalette: CaptureGlowPalette {
        CaptureGlowPalette(theme: theme ?? storedTheme)
    }

    var body: some View {
        let palette = activePalette
        GlowTimeline { date in
            let progress = date.timeIntervalSinceReferenceDate
                .truncatingRemainder(dividingBy: Self.lapDuration) / Self.lapDuration
            let streakColor = palette.isDarkCore ? palette.glowColor : palette.coreColor
            let streak: AngularGradient = if palette.isRainbow {
                AngularGradient(
                    colors: palette.ringColors,
                    center: .center,
                    angle: .degrees(progress * 360)
                )
            } else {
                AngularGradient(
                    stops: [
                        .init(color: streakColor.opacity(0), location: 0),
                        .init(color: streakColor.opacity(0), location: 0.5),
                        .init(color: streakColor, location: 0.97),
                        .init(color: streakColor.opacity(0), location: 1),
                    ],
                    center: .center,
                    angle: .degrees(progress * 360)
                )
            }
            ZStack {
                shape.strokeBorder(palette.shadeColor, lineWidth: lineWidth + 1.5)
                    .blur(radius: 1.5)
                shape.strokeBorder(palette.coreColor.opacity(palette.isDarkCore ? 0.85 : 0.55), lineWidth: lineWidth)
                    .shadow(color: palette.glowColor.opacity(0.6), radius: 3)
                shape.strokeBorder(streak, lineWidth: lineWidth * 3)
                    .blur(radius: 4)
                shape.strokeBorder(streak, lineWidth: lineWidth + 0.5)
            }
        }
        .allowsHitTesting(false)
        .onReceive(NotificationCenter.default.publisher(for: .captureGlowThemeChanged)) { _ in
            if theme == nil {
                storedTheme = AppSettings().screenshotGlowTheme
            }
        }
    }
}
