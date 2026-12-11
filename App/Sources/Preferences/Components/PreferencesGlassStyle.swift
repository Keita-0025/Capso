// App/Sources/Preferences/Components/PreferencesGlassStyle.swift
import SwiftUI

extension View {
    @ViewBuilder
    func preferencesGlassCard(cornerRadius: CGFloat = 12) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

#if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            self
                .glassEffect(.regular.tint(Color.white.opacity(0.05)), in: shape)
                .overlay(
                    shape.stroke(Color.white.opacity(0.12), lineWidth: 0.5)
                )
        } else {
            self
                .background(.ultraThinMaterial, in: shape)
                .overlay(
                    shape.stroke(Color.white.opacity(0.10), lineWidth: 0.5)
                )
        }
#else
        self
            .background(.ultraThinMaterial, in: shape)
            .overlay(
                shape.stroke(Color.white.opacity(0.10), lineWidth: 0.5)
            )
#endif
    }

    @ViewBuilder
    func preferencesFloatingSidebar(cornerRadius: CGFloat = 14) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

#if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            self
                .glassEffect(.regular.tint(Color.white.opacity(0.04)), in: shape)
                .overlay(
                    shape.stroke(Color.white.opacity(0.14), lineWidth: 0.5)
                )
                .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
        } else {
            self
                .background(.ultraThinMaterial, in: shape)
                .overlay(
                    shape.stroke(Color.white.opacity(0.10), lineWidth: 0.5)
                )
        }
#else
        self
            .background(.ultraThinMaterial, in: shape)
            .overlay(
                shape.stroke(Color.white.opacity(0.10), lineWidth: 0.5)
            )
#endif
    }

    @ViewBuilder
    func preferencesGlassActionBackground(isHovered: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)

#if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            self
                .glassEffect(
                    .regular.tint(Color.white.opacity(isHovered ? 0.08 : 0.04)).interactive(),
                    in: shape
                )
                .overlay(
                    shape.stroke(Color.white.opacity(isHovered ? 0.16 : 0.10), lineWidth: 0.5)
                )
        } else {
            self
                .background(
                    shape.fill(isHovered ? Color.white.opacity(0.12) : Color.white.opacity(0.06))
                )
                .overlay(
                    shape.stroke(Color.white.opacity(0.12), lineWidth: 0.5)
                )
        }
#else
        self
            .background(
                shape.fill(isHovered ? Color.white.opacity(0.12) : Color.white.opacity(0.06))
            )
            .overlay(
                shape.stroke(Color.white.opacity(0.12), lineWidth: 0.5)
            )
#endif
    }
}
