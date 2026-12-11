// App/Sources/Preferences/Components/CaptureGlowThemePicker.swift
import AppKit
import SharedKit
import SwiftUI

/// Interactive color swatch picker + live animated preview for customizing
/// screenshot and recording glow/border themes.
struct CaptureGlowThemePicker: View {
    enum PreviewKind {
        case screenshot
        case recording
    }

    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
    let previewKind: PreviewKind
    @Binding var selection: CaptureGlowTheme

    @State private var flashTrigger: Int = 0

    private var palette: CaptureGlowPalette {
        CaptureGlowPalette(theme: selection)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13))
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                livePreviewCard
            }

            HStack(spacing: 10) {
                ForEach(CaptureGlowTheme.allCases) { theme in
                    ThemeSwatchButton(
                        theme: theme,
                        isSelected: selection == theme
                    ) {
                        selection = theme
                        if previewKind == .screenshot {
                            flashTrigger += 1
                        }
                    }
                }

                Spacer(minLength: 0)

                Text(selection.displayName)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private var livePreviewCard: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        ZStack {
            shape
                .fill(
                    LinearGradient(
                        colors: [
                            Color(nsColor: NSColor(srgbRed: 0.10, green: 0.12, blue: 0.18, alpha: 1)),
                            Color(nsColor: NSColor(srgbRed: 0.16, green: 0.19, blue: 0.27, alpha: 1)),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )

            switch previewKind {
            case .screenshot:
                shape
                    .strokeBorder(
                        palette.isRainbow
                            ? AnyShapeStyle(
                                LinearGradient(
                                    colors: palette.ringColors,
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            : AnyShapeStyle(palette.coreColor.opacity(0.85)),
                        lineWidth: 1.4
                    )
                    .shadow(color: palette.glowColor.opacity(0.65), radius: 4)
                    .padding(6)

                PrismBladePreviewHost(theme: selection, trigger: flashTrigger)
                    .allowsHitTesting(false)

                Image(systemName: "camera.viewfinder")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.75))

            case .recording:
                RainbowRing(shape: shape, lineWidth: 2, theme: selection)
                    .padding(5)

                HStack(spacing: 4) {
                    Circle()
                        .fill(Color.red)
                        .frame(width: 5, height: 5)
                    Text("REC")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.85))
                }
            }
        }
        .frame(width: 96, height: 52)
        .contentShape(shape)
        .onTapGesture {
            if previewKind == .screenshot {
                flashTrigger += 1
            }
        }
        .help(previewKind == .screenshot ? String(localized: "Click to replay capture flash") : String(localized: "Live recording border preview"))
    }
}

private struct ThemeSwatchButton: View {
    let theme: CaptureGlowTheme
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovered = false

    private var palette: CaptureGlowPalette {
        CaptureGlowPalette(theme: theme)
    }

    var body: some View {
        Button(action: action) {
            ZStack {
                swatchFill
                    .frame(width: 22, height: 22)
                    .clipShape(Circle())
                    .overlay(
                        // Glossy specular sheen on the upper-left curve.
                        Circle()
                            .fill(
                                LinearGradient(
                                    colors: [
                                        .white.opacity(theme == .obsidian ? 0.62 : 0.42),
                                        .white.opacity(0.0),
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .center
                                )
                            )
                            .padding(1.5)
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(
                                theme == .obsidian
                                    ? Color.white.opacity(0.65)
                                    : Color.primary.opacity(0.18),
                                lineWidth: theme == .obsidian ? 1.0 : 0.75
                            )
                    )
                    .shadow(
                        color: (isSelected || isHovered) ? palette.glowColor.opacity(0.65) : .clear,
                        radius: isSelected ? 5 : 3
                    )

                if isSelected {
                    Circle()
                        .strokeBorder(Color.primary.opacity(0.9), lineWidth: 1.75)
                        .frame(width: 28, height: 28)
                }
            }
            .frame(width: 28, height: 28)
            .scaleEffect(isHovered ? 1.08 : 1.0)
            .animation(.easeOut(duration: 0.14), value: isHovered)
            .animation(.easeOut(duration: 0.14), value: isSelected)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(theme.displayName)
        .accessibilityLabel(Text(theme.displayName))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private var swatchFill: some View {
        switch theme {
        case .rainbow:
            AngularGradient(
                colors: palette.ringColors,
                center: .center
            )
        case .obsidian:
            LinearGradient(
                colors: [
                    Color(nsColor: NSColor(srgbRed: 0.22, green: 0.25, blue: 0.32, alpha: 1)),
                    Color(nsColor: NSColor(srgbRed: 0.04, green: 0.05, blue: 0.07, alpha: 1)),
                    Color(nsColor: NSColor(srgbRed: 0.16, green: 0.18, blue: 0.24, alpha: 1)),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        default:
            LinearGradient(
                colors: [palette.coreColor, palette.glowColor],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }
}

/// Hosts a real Core Animation `SelectionFlash.animate` preview inside Settings.
private struct PrismBladePreviewHost: NSViewRepresentable {
    let theme: CaptureGlowTheme
    let trigger: Int

    final class Coordinator {
        var lastTrigger: Int = 0
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.masksToBounds = false
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard trigger != context.coordinator.lastTrigger else { return }
        context.coordinator.lastTrigger = trigger
        guard let root = nsView.layer, nsView.bounds.width > 12, nsView.bounds.height > 12 else { return }
        let targetRect = nsView.bounds.insetBy(dx: 6, dy: 6)
        let scale = nsView.window?.backingScaleFactor ?? 2
        SelectionFlash.animate(
            around: targetRect,
            cornerRadius: 6,
            in: root,
            scale: scale,
            theme: theme
        )
    }
}
