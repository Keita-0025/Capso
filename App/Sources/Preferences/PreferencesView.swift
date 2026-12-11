// App/Sources/Preferences/PreferencesView.swift
import Combine
import SharedKit
import SwiftUI

enum PreferencesTab: String, CaseIterable, Sendable {
    case general
    case permissions
    case screenshots
    case recording
    case quickAccess
    case cloudShare
    case export
    case ocr
    case shortcuts

    var title: LocalizedStringKey {
        switch self {
        case .general: "General"
        case .permissions: "Permissions"
        case .screenshots: "Screenshots"
        case .recording: "Recording"
        case .quickAccess: "Quick Access"
        case .cloudShare: "Cloud Share"
        case .export: "Export"
        case .ocr: "Text & Translation"
        case .shortcuts: "Shortcuts"
        }
    }

    var icon: String {
        switch self {
        case .general: "gearshape"
        case .permissions: "lock.shield"
        case .screenshots: "camera"
        case .recording: "record.circle"
        case .quickAccess: "bolt"
        case .cloudShare: "icloud"
        case .export: "folder"
        case .ocr: "text.viewfinder"
        case .shortcuts: "keyboard"
        }
    }
}

struct PreferencesView: View {
    @State private var selectedTab: PreferencesTab
    @Namespace private var sidebarSelectionNamespace
    let viewModel: PreferencesViewModel
    let updateManager: UpdateManager?

    init(viewModel: PreferencesViewModel, updateManager: UpdateManager?, initialTab: PreferencesTab? = nil) {
        self.viewModel = viewModel
        self.updateManager = updateManager
        self._selectedTab = State(initialValue: initialTab ?? .general)
    }

    private var accentPalette: CaptureGlowPalette {
        CaptureGlowPalette(theme: viewModel.screenshotGlowTheme)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            content
        }
        .frame(minWidth: 720, idealWidth: 760, minHeight: 480, idealHeight: 540)
        .ignoresSafeArea(.container, edges: .top)
        .onReceive(NotificationCenter.default.publisher(for: .openScreenshotSettings)) { notification in
            withAnimation(.spring(duration: 0.28, bounce: 0.14)) {
                if let tab = notification.object as? PreferencesTab {
                    selectedTab = tab
                } else {
                    selectedTab = .screenshots
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .preferencesSwitchTab)) { notification in
            if let tab = notification.object as? PreferencesTab {
                withAnimation(.spring(duration: 0.28, bounce: 0.14)) {
                    selectedTab = tab
                }
            }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Subtle header badge aligned neatly beneath the integrated traffic lights.
            HStack(spacing: 7) {
                Circle()
                    .fill(
                        accentPalette.isRainbow
                            ? AnyShapeStyle(AngularGradient(colors: accentPalette.ringColors, center: .center))
                            : AnyShapeStyle(accentPalette.coreColor)
                    )
                    .frame(width: 7, height: 7)
                    .shadow(color: accentPalette.glowColor.opacity(0.8), radius: 4)

                Text("Capso")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .tracking(0.3)

                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .padding(.bottom, 10)

            VStack(spacing: 3) {
                ForEach(PreferencesTab.allCases, id: \.self) { tab in
                    SidebarButton(
                        tab: tab,
                        isSelected: selectedTab == tab,
                        palette: accentPalette,
                        selectionNamespace: sidebarSelectionNamespace
                    ) {
                        withAnimation(.spring(duration: 0.28, bounce: 0.14)) {
                            selectedTab = tab
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 10)
        }
        .frame(width: 206)
        .preferencesFloatingSidebar(cornerRadius: 14)
        .padding(.top, 38)
        .padding(.leading, 12)
        .padding(.bottom, 12)
    }

    @ViewBuilder
    private var content: some View {
#if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: 20) {
                scrollContent
            }
        } else {
            scrollContent
        }
#else
        scrollContent
#endif
    }

    private var scrollContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                switch selectedTab {
                case .general:
                    GeneralSettingsView(viewModel: viewModel, updateManager: updateManager)
                case .permissions:
                    PermissionSettingsView(viewModel: viewModel)
                case .screenshots:
                    ScreenshotSettingsView(viewModel: viewModel)
                case .recording:
                    RecordingSettingsView(viewModel: viewModel)
                case .quickAccess:
                    QuickAccessSettingsView(viewModel: viewModel)
                case .cloudShare:
                    CloudShareSettingsView(viewModel: viewModel)
                case .export:
                    ExportSettingsView(viewModel: viewModel)
                case .ocr:
                    TextAndTranslationSettingsView(viewModel: viewModel)
                case .shortcuts:
                    ShortcutSettingsView(viewModel: viewModel)
                }
            }
            .id(selectedTab)
            .transition(.opacity)
            .padding(.horizontal, 26)
            .padding(.top, 34)
            .padding(.bottom, 26)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct SidebarButton: View {
    let tab: PreferencesTab
    let isSelected: Bool
    let palette: CaptureGlowPalette
    let selectionNamespace: Namespace.ID
    let action: () -> Void
    @State private var isHovered = false

    private static let pillShape = RoundedRectangle(cornerRadius: 9, style: .continuous)

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: tab.icon)
                    .frame(width: 18)
                    .font(.system(size: 13.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(iconStyle)
                    .shadow(
                        color: isSelected ? palette.glowColor.opacity(0.55) : .clear,
                        radius: 4
                    )

                Text(tab.title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7.5)
            .background {
                if isSelected {
                    ZStack {
                        Self.pillShape
                            .fill(Color.white.opacity(0.09))
                        LightRing(shape: Self.pillShape, lineWidth: 1.15, theme: palette.theme)
                    }
                    .matchedGeometryEffect(id: "preferencesActiveTab", in: selectionNamespace)
                } else if isHovered {
                    Self.pillShape
                        .fill(Color.primary.opacity(0.065))
                }
            }
            .contentShape(Self.pillShape)
        }
        .buttonStyle(.plain)
        .foregroundStyle(isSelected || isHovered ? .primary : .secondary)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) {
                isHovered = hovering
            }
        }
    }

    private var iconStyle: AnyShapeStyle {
        guard isSelected else {
            return AnyShapeStyle(isHovered ? Color.primary.opacity(0.85) : Color.secondary)
        }
        if palette.isRainbow {
            return AnyShapeStyle(
                LinearGradient(
                    colors: palette.ringColors,
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
        }
        if palette.isDarkCore {
            return AnyShapeStyle(palette.glowColor)
        }
        return AnyShapeStyle(palette.coreColor)
    }
}
