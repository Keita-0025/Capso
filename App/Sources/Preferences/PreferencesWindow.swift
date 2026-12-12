// App/Sources/Preferences/PreferencesWindow.swift
import AppKit
import SwiftUI
import SharedKit

@MainActor
final class PreferencesWindow {
    private var window: NSWindow?
    private let settings: AppSettings
    private let permissionManager: PermissionManager
    private let updateManager: UpdateManager?
    /// Called just before presenting the settings window so mutually exclusive
    /// windows (such as History) can be dismissed before activation.
    var onWillShow: (() -> Void)?

    init(settings: AppSettings, permissionManager: PermissionManager, updateManager: UpdateManager? = nil) {
        self.settings = settings
        self.permissionManager = permissionManager
        self.updateManager = updateManager
    }

    func show(tab: PreferencesTab? = nil) {
        onWillShow?()
        if let window {
            if window.isMiniaturized {
                window.deminiaturize(nil)
            }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            // Navigate to requested tab if window already exists.
            // Use a dedicated notification name (NOT .openScreenshotSettings)
            // to avoid recursing back through AppDelegate's observer.
            if let tab {
                NotificationCenter.default.post(name: .preferencesSwitchTab, object: tab)
            }
            return
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 540),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.identifier = DockPresenceController.windowIdentifier
        window.title = String(localized: "Capso Settings")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.minSize = NSSize(width: 720, height: 480)
        window.isReleasedWhenClosed = false
        window.center()

        let viewModel = PreferencesViewModel(settings: settings, permissionManager: permissionManager)
        let hostingView = NSHostingView(
            rootView: PreferencesView(viewModel: viewModel, updateManager: updateManager, initialTab: tab)
        )
        window.contentView = Self.makeBackground(content: hostingView)

        if #available(macOS 26.0, *) {
            // Let Liquid Glass show the desktop cleanly through the entire window,
            // matching HistoryWindow's translucent glass surface and corner radius.
            window.isOpaque = false
            window.backgroundColor = NSColor(white: 0, alpha: 0.001)
        }

        self.window = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func hide() {
        guard let window, window.isVisible || window.isMiniaturized else { return }
        window.orderOut(nil)
    }

#if DEBUG
    var isVisibleForTesting: Bool {
        window?.isVisible == true && window?.isMiniaturized == false
    }
#endif

    /// Native Liquid Glass behind the whole window on macOS 26, matching HistoryWindow,
    /// with a behind-window material fallback on earlier macOS versions.
    private static func makeBackground(content: NSView) -> NSView {
#if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.contentView = content
            return glass
        }
#endif
        let visualEffect = NSVisualEffectView()
        visualEffect.blendingMode = .behindWindow
        visualEffect.material = .sidebar
        visualEffect.state = .active
        content.translatesAutoresizingMaskIntoConstraints = false
        visualEffect.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: visualEffect.topAnchor),
            content.bottomAnchor.constraint(equalTo: visualEffect.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: visualEffect.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: visualEffect.trailingAnchor),
        ])
        return visualEffect
    }
}
