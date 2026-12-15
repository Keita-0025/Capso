// App/Sources/History/HistoryWindow.swift
import AppKit
import Quartz
import SwiftUI

@MainActor
final class HistoryWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private unowned let coordinator: HistoryCoordinator
    let model = HistoryToolbarModel()
    private var toolbarController: HistoryToolbarController?
    private var pendingClose: Task<Void, Never>?
    private var lastFrame: NSRect?

    /// The grid drops its selection when clicked outside a card or when the window leaves the front.
    static let clearSelectionRequested = Notification.Name("CapsoHistoryClearSelectionRequested")
    /// Cards and the hover preview drop hover state whenever the window loses key or hides.
    static let clearHoverRequested = Notification.Name("CapsoHistoryClearHoverRequested")

    init(coordinator: HistoryCoordinator) {
        self.coordinator = coordinator
        super.init()
        NotificationCenter.default.addObserver(
            self, selector: #selector(appResigned), name: NSApplication.didResignActiveNotification, object: nil
        )
        model.tab = switch coordinator.currentFilter {
        case .screenshots: .screenshots
        case .recordings: .recordings
        case .all, .collections: .all
        }
        model.onTabChange = { [weak coordinator] tab in
            switch tab {
            case .all: coordinator?.setFilter(.all)
            case .screenshots: coordinator?.setFilter(.screenshots)
            case .recordings: coordinator?.setFilter(.recordings)
            }
        }
        model.onClearFinished = { [weak self] in
            guard let self, let window, !window.isVisible, !window.isMiniaturized else { return }
            window.close()
            if self.window === window {
                releaseContents(of: window)
            }
        }
    }

    func show() {
        pendingClose?.cancel()
        let window = prepareWindow()
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func prepareWindow() -> NSWindow {
        if let window { return window }

        let window = HistoryNSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 580),
            styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.identifier = DockPresenceController.windowIdentifier
        window.title = String(localized: "History")
        window.titlebarAppearsTransparent = true
        let toolbarController = HistoryToolbarController(model: model)
        self.toolbarController = toolbarController
        window.toolbar = toolbarController.toolbar
        window.toolbarStyle = .unified
        window.onFind = { [weak toolbarController] in toolbarController?.focusSearch() }
        window.minSize = NSSize(width: 560, height: 400)
        window.isReleasedWhenClosed = false
        if let lastFrame {
            window.setFrame(lastFrame, display: false)
        } else {
            window.center()
        }

        let hostingView = NSHostingView(rootView: HistoryView(
            coordinator: coordinator,
            toolbar: toolbarController.model
        ) { [weak window] urls in
            window?.toggleQuickLook(for: urls)
        })
        window.contentView = Self.makeBackground(content: hostingView)
        window.isOverCard = { [weak hostingView, weak model = toolbarController.model] point in
            guard let hostingView, let model else { return false }
            var location = hostingView.convert(point, from: nil)
            if !hostingView.isFlipped { location.y = hostingView.bounds.maxY - location.y }
            return model.cardFrames.contains { $0.contains(location) }
        }
        if #available(macOS 26.0, *) {
            // Let the glass show the desktop through the whole window. Not
            // quite clear: with a fully clear background the window server
            // reports no corner radius, so tools that trace the window's
            // edge (a focus border) draw square-ish corners that miss it.
            window.isOpaque = false
            window.backgroundColor = NSColor(white: 0, alpha: 0.001)
        }

        self.window = window
        window.delegate = self
        return window
    }

    /// Native Liquid Glass behind the whole window on macOS 26, the
    /// window material before.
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

    func windowDidBecomeKey(_ notification: Notification) {
        pendingClose?.cancel()
    }

    @objc private func appResigned() {
        guard window != nil else { return }
        model.isPreviewing = false
        NotificationCenter.default.post(name: Self.clearHoverRequested, object: nil)
        NotificationCenter.default.post(name: Self.clearSelectionRequested, object: nil)
        scheduleClose()
    }

    func windowDidResignKey(_ notification: Notification) {
        model.isPreviewing = false
        NotificationCenter.default.post(name: Self.clearHoverRequested, object: nil)
        scheduleClose()
    }

    private func scheduleClose() {
        guard let window else { return }
        pendingClose?.cancel()
        pendingClose = Task { @MainActor [weak self, weak window] in
            try? await Task.sleep(for: .milliseconds(500))
            while !Task.isCancelled, let self, let window, self.window === window,
                  window.isMiniaturized || !window.isKeyWindow || !NSApp.isActive {
                if !isBusy(window) {
                    window.close()
                    if self.window === window, !model.hasPendingClear {
                        releaseContents(of: window)
                    }
                    return
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func isBusy(_ window: NSWindow) -> Bool {
        let hoverPreviewActive = model.isPreviewing && window.isVisible && !window.isMiniaturized
        return model.hasPendingClear || hoverPreviewActive || coordinator.isCaptureBusy()
            || NSApp.modalWindow != nil || window.attachedSheet != nil
            || NSEvent.pressedMouseButtons != 0
            || NSApp.windows.contains { $0 is any StackedCaptureCard && $0.isVisible }
            || (QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared()?.isVisible == true)
    }

    func windowDidMiniaturize(_ notification: Notification) {
        model.isPreviewing = false
        scheduleClose()
        NotificationCenter.default.post(name: Self.clearHoverRequested, object: nil)
        NotificationCenter.default.post(name: Self.clearSelectionRequested, object: nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let window else { return }
        pendingClose?.cancel()
        if QLPreviewPanel.sharedPreviewPanelExists() {
            QLPreviewPanel.shared()?.orderOut(nil)
        }
        NotificationCenter.default.post(name: Self.clearHoverRequested, object: nil)
        NotificationCenter.default.post(name: Self.clearSelectionRequested, object: nil)
        // The undo toast and its timer must survive a manual close and reopen.
        if !model.hasPendingClear { releaseContents(of: window) }
    }

    private func releaseContents(of window: NSWindow) {
        pendingClose?.cancel()
        window.orderOut(nil)
        if let historyWindow = window as? HistoryNSWindow {
            historyWindow.canAcceptPreviewPanel = false
        }
        if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared() {
            panel.orderOut(nil)
            if (panel.dataSource as AnyObject?) === window {
                panel.dataSource = nil
            }
            panel.updateController()
        }
        if let historyWindow = window as? HistoryNSWindow {
            historyWindow.clearPreviewURLs()
        }
        lastFrame = window.frame
        window.delegate = nil
        window.toolbar = nil
        window.contentView = nil
        toolbarController = nil
        model.onClear = nil
        model.canClear = nil
        model.cardFrames = []
        model.isPreviewing = false
        self.window = nil
    }

    var isVisible: Bool {
        window?.isVisible == true && window?.isMiniaturized == false
    }

    func hide() {
        guard let window, window.isVisible || window.isMiniaturized else { return }
        window.close()
    }

    func toggle() {
        if isVisible {
            hide()
        } else {
            show()
        }
    }

#if DEBUG
    var isVisibleForTesting: Bool {
        isVisible
    }
#endif
}

/// Hosts Quick Look for the history grid: Space previews the selected captures.
private final class HistoryNSWindow: NSWindow, QLPreviewPanelDataSource {
    private var previewURLs: [URL] = []
    private var mouseDownLocation: NSPoint?
    /// ⌘F: jump to the toolbar search, as in Finder.
    var onFind: (() -> Void)?
    var isOverCard: ((NSPoint) -> Bool)?

    override func sendEvent(_ event: NSEvent) {
        let location = event.locationInWindow
        switch event.type {
        case .leftMouseDown:
            mouseDownLocation = location
            if location.y >= contentLayoutRect.maxY {
                NotificationCenter.default.post(name: HistoryWindow.clearSelectionRequested, object: nil)
            }
        case .leftMouseUp:
            if let start = mouseDownLocation, contentLayoutRect.contains(location),
               hypot(location.x - start.x, location.y - start.y) < 4,
               isOverCard?(location) == false {
                NotificationCenter.default.post(name: HistoryWindow.clearSelectionRequested, object: nil)
            }
            mouseDownLocation = nil
        case .leftMouseDragged:
            mouseDownLocation = nil
        default:
            break
        }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "f" {
            onFind?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    func toggleQuickLook(for urls: [URL]) {
        guard let panel = QLPreviewPanel.shared() else { return }
        if QLPreviewPanel.sharedPreviewPanelExists(), panel.isVisible {
            panel.orderOut(nil)
            return
        }
        guard !urls.isEmpty else { return }
        previewURLs = urls
        panel.makeKeyAndOrderFront(nil)
        panel.reloadData()
    }

    var canAcceptPreviewPanel = true

    func clearPreviewURLs() {
        previewURLs = []
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { canAcceptPreviewPanel }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        // Older SDKs don't mark these callbacks main-actor, though AppKit calls them there.
        MainActor.assumeIsolated { panel.dataSource = self }
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { panel.dataSource = nil }
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { previewURLs.count }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        let url: NSURL? = MainActor.assumeIsolated {
            previewURLs.indices.contains(index) ? (previewURLs[index] as NSURL) : nil
        }
        return url
    }
}
