// App/Sources/History/HistoryToolbar.swift
import AppKit
import Observation
import SharedKit
import SwiftUI

/// Which captures the history shows.
enum HistoryTab: Int, CaseIterable, Hashable {
    case all, screenshots, recordings

    var title: String {
        switch self {
        case .all: String(localized: "All")
        case .screenshots: String(localized: "Shots")
        case .recordings: String(localized: "Recordings")
        }
    }
}

/// What the history toolbar shares with the grid below it.
@MainActor
@Observable
final class HistoryToolbarModel {
    var tab: HistoryTab = .all
    var query = ""
    @ObservationIgnored var hasPendingClear = false
    @ObservationIgnored var isPreviewing = false
    @ObservationIgnored var onClearFinished: (() -> Void)?
    @ObservationIgnored var cardFrames: [CGRect] = []
    @ObservationIgnored var onTabChange: ((HistoryTab) -> Void)?
    @ObservationIgnored var onClear: (() -> Void)?
    /// Whether there is anything to clear, so the trash is greyed out when empty.
    @ObservationIgnored var canClear: (() -> Bool)?
}

/// The history window's toolbar, built like Finder's and Photos': one
/// system toolbar row with the filter in the middle and search and a
/// trash button at the trailing end. The system draws its Liquid Glass and keeps the
/// scrolling grid clear of it.
@MainActor
final class HistoryToolbarController: NSObject, NSToolbarDelegate, NSSearchFieldDelegate, NSToolbarItemValidation {
    private static let filterID = NSToolbarItem.Identifier("CapsoHistoryFilter")
    private static let searchID = NSToolbarItem.Identifier("CapsoHistorySearch")
    private static let clearID = NSToolbarItem.Identifier("CapsoHistoryClear")

    let model: HistoryToolbarModel
    let toolbar: NSToolbar
    private var segmented: NSSegmentedControl?
    private weak var searchItem: NSSearchToolbarItem?

    init(model: HistoryToolbarModel) {
        self.model = model
        toolbar = NSToolbar(identifier: "CapsoHistory")
        super.init()
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.centeredItemIdentifiers = [Self.filterID]
    }

    /// Puts the cursor in the search field, as ⌘F does in Finder.
    func focusSearch() {
        searchItem?.beginSearchInteraction()
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, Self.filterID, .flexibleSpace, Self.searchID, Self.clearID]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        switch itemIdentifier {
        case Self.filterID:
            let control = NSSegmentedControl(
                labels: HistoryTab.allCases.map(\.title),
                trackingMode: .selectOne,
                target: self,
                action: #selector(filterChanged(_:))
            )
            control.selectedSegment = model.tab.rawValue
            control.segmentDistribution = .fillEqually
            control.setContentHuggingPriority(.required, for: .horizontal)
            segmented = control
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.view = control
            item.label = String(localized: "Show")
            item.toolTip = String(localized: "Show")
            return item

        case Self.searchID:
            let item = NSSearchToolbarItem(itemIdentifier: itemIdentifier)
            let field = HistorySearchField()
            item.searchField = field
            item.preferredWidthForSearchField = 220
            field.placeholderString = String(localized: "Search text")
            field.sendsSearchStringImmediately = true
            field.delegate = self
            field.target = self
            field.action = #selector(searchChanged(_:))
            field.stringValue = model.query
            searchItem = item
            return item

        case Self.clearID:
            // One press clears everything; the undo toast below the grid
            // is the way back.
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.target = self
            item.action = #selector(clearAll)
            item.image = NSImage(systemSymbolName: "trash", accessibilityDescription: String(localized: "Clear History"))
            item.label = String(localized: "Clear History")
            item.toolTip = String(localized: "Clear History")
            item.isBordered = true
            return item

        default:
            return nil
        }
    }

    @objc private func filterChanged(_ sender: NSSegmentedControl) {
        guard let tab = HistoryTab(rawValue: sender.selectedSegment), tab != model.tab else { return }
        model.tab = tab
        model.onTabChange?(tab)
    }

    @objc private func searchChanged(_ sender: NSSearchField) {
        model.query = sender.stringValue
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSSearchField else { return }
        model.query = field.stringValue
    }

    @objc private func clearAll() {
        model.onClear?()
    }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        guard item.itemIdentifier == Self.clearID else { return true }
        return model.canClear?() ?? false
    }
}

// MARK: - Search Field & Themed Focus Ring

@MainActor
@Observable
final class HistorySearchFocusModel {
    var isFocused = false
    var isExpanded = true
}

/// Toolbar search field that replaces macOS's stock blue focus ring with
/// a calm, theme-matched optical glass specular rim and matching cursor tint.
@MainActor
final class HistorySearchField: NSSearchField {
    private static let glowMargin: CGFloat = 8
    private static let minExpandedWidth: CGFloat = 44

    private let focusModel = HistorySearchFocusModel()
    private var ringView: ClickThroughSearchRingHostingView?
    private var observerBag = SearchObserverBag()
    private weak var styledEditor: NSTextView?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    override var focusRingType: NSFocusRingType {
        get { .none }
        set {
            super.focusRingType = .none
            cell?.focusRingType = .none
        }
    }

    override var cell: NSCell? {
        didSet {
            cell?.focusRingType = .none
        }
    }

    override var focusRingMaskBounds: NSRect { .zero }

    override func drawFocusRingMask() {}

    private func configure() {
        super.focusRingType = .none
        cell?.focusRingType = .none
        clipsToBounds = false
        wantsLayer = true
        layer?.masksToBounds = false

        let overlay = ClickThroughSearchRingHostingView(
            rootView: HistorySearchFocusOverlay(model: focusModel, margin: Self.glowMargin)
        )
        overlay.sizingOptions = []
        overlay.clipsToBounds = false
        overlay.wantsLayer = true
        overlay.layer?.masksToBounds = false
        overlay.layer?.zPosition = 100
        addSubview(overlay)
        ringView = overlay
    }

    override func layout() {
        super.layout()
        ringView?.frame = bounds.insetBy(dx: -Self.glowMargin, dy: -Self.glowMargin)
        let expanded = bounds.width > Self.minExpandedWidth
        if focusModel.isExpanded != expanded {
            focusModel.isExpanded = expanded
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        superview?.focusRingType = .none
        observerBag = SearchObserverBag()

        guard let window else {
            updateFocusedState(false)
            return
        }

        let center = NotificationCenter.default
        let tokens: [NSObjectProtocol] = [
            center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.syncFocusState() }
            },
            center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.syncFocusState() }
            },
            center.addObserver(forName: .captureGlowThemeChanged, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.applyCursorTintIfFocused() }
            },
        ]

        observerBag.install(tokens: tokens)
        syncFocusState()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyCursorTintIfFocused()
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        suppressEditorFocusRing()
        syncFocusState()
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        syncFocusState()
        return resigned
    }

    override func textDidBeginEditing(_ notification: Notification) {
        super.textDidBeginEditing(notification)
        suppressEditorFocusRing()
        syncFocusState()
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        syncFocusState()
    }

    func syncFocusState() {
        suppressEditorFocusRing()
        let focused = computeHasKeyboardFocus()
        updateFocusedState(focused)
    }

    private func computeHasKeyboardFocus() -> Bool {
        guard let window, window.isKeyWindow else { return false }
        if currentEditor() != nil { return true }
        if window.firstResponder === self { return true }
        if let responderView = window.firstResponder as? NSView,
           responderView.isDescendant(of: self) {
            return true
        }
        return false
    }

    private func suppressEditorFocusRing() {
        guard let editor = currentEditor() else { return }
        if editor.focusRingType != .none {
            editor.focusRingType = .none
        }
        if let clipView = editor.superview, clipView.focusRingType != .none {
            clipView.focusRingType = .none
        }
    }

    private func updateFocusedState(_ focused: Bool) {
        if focusModel.isFocused != focused {
            focusModel.isFocused = focused
        }
        if focused {
            applyCursorTintIfFocused()
        } else if let styledEditor {
            styledEditor.insertionPointColor = .controlAccentColor
            self.styledEditor = nil
        }
    }

    private func applyCursorTintIfFocused() {
        guard focusModel.isFocused, let editor = currentEditor() as? NSTextView else { return }
        let palette = CaptureGlowPalette.currentScreenshot
        let isDarkAppearance = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let cursorColor: NSColor = if isDarkAppearance {
            palette.isDarkCore ? palette.glowNSColor : palette.coreNSColor
        } else {
            switch palette.theme {
            case .white, .yellow, .rainbow:
                .labelColor
            case .obsidian:
                palette.coreNSColor
            default:
                palette.glowNSColor
            }
        }
        editor.insertionPointColor = cursorColor
        styledEditor = editor
    }

    var isShowingCustomFocusForTesting: Bool {
        focusModel.isFocused
    }
}

private final class SearchObserverBag: @unchecked Sendable {
    private var tokens: [NSObjectProtocol] = []

    func install(tokens: [NSObjectProtocol]) {
        self.tokens = tokens
    }

    deinit {
        let center = NotificationCenter.default
        for token in tokens {
            center.removeObserver(token)
        }
    }
}

private final class ClickThroughSearchRingHostingView: NSHostingView<HistorySearchFocusOverlay> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var acceptsFirstResponder: Bool { false }
    override var focusRingType: NSFocusRingType {
        get { .none }
        set {}
    }
}

private struct HistorySearchFocusOverlay: View {
    let model: HistorySearchFocusModel
    let margin: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var storedTheme: CaptureGlowTheme = AppSettings().screenshotGlowTheme
    @State private var ignitionOpacity: Double = 0
    @State private var ignitionScale: CGFloat = 1

    private var isVisible: Bool {
        model.isFocused && model.isExpanded
    }

    private var palette: CaptureGlowPalette {
        CaptureGlowPalette(theme: storedTheme)
    }

    var body: some View {
        ZStack {
            if isVisible {
                staticSpecularRim
                    .transition(.opacity)
            }

            if ignitionOpacity > 0.001 {
                Capsule()
                    .strokeBorder(rimStyle, lineWidth: 2.0)
                    .blur(radius: 5.5)
                    .scaleEffect(ignitionScale)
                    .opacity(ignitionOpacity)
            }
        }
        .padding(margin)
        .animation(.easeOut(duration: 0.2), value: isVisible)
        .allowsHitTesting(false)
        .onChange(of: isVisible) { _, visible in
            if visible {
                guard !reduceMotion else { return }
                var instant = Transaction()
                instant.disablesAnimations = true
                withTransaction(instant) {
                    ignitionOpacity = 0.85
                    ignitionScale = 1.015
                }
                withAnimation(.easeOut(duration: 0.42)) {
                    ignitionOpacity = 0
                    ignitionScale = 1.0
                }
            } else {
                withAnimation(.easeOut(duration: 0.14)) {
                    ignitionOpacity = 0
                    ignitionScale = 1.0
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .captureGlowThemeChanged)) { _ in
            storedTheme = AppSettings().screenshotGlowTheme
        }
    }

    private var staticSpecularRim: some View {
        let shape = Capsule()
        return ZStack {
            // Subtle contrast halo so the luminous rim reads cleanly over bright or dark backdrops.
            shape
                .strokeBorder(palette.shadeColor, lineWidth: 2.2)
                .blur(radius: 1.5)
                .opacity(0.65)

            // Soft ambient outer bloom.
            shape
                .strokeBorder(auraStyle, lineWidth: 2.8)
                .blur(radius: 4.5)
                .opacity(palette.isDarkCore ? 0.50 : 0.42)

            // Crisp optical-glass top-lit rim.
            shape
                .strokeBorder(rimStyle, lineWidth: 1.15)
                .shadow(color: palette.glowColor.opacity(0.45), radius: 3)
        }
    }

    private var rimStyle: AnyShapeStyle {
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
            return AnyShapeStyle(
                LinearGradient(
                    stops: [
                        .init(color: palette.glowColor.opacity(0.88), location: 0),
                        .init(color: palette.coreColor.opacity(0.65), location: 0.52),
                        .init(color: palette.glowColor.opacity(0.76), location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
        }
        return AnyShapeStyle(
            LinearGradient(
                colors: [
                    palette.coreColor.opacity(0.90),
                    palette.glowColor.opacity(0.48),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }

    private var auraStyle: AnyShapeStyle {
        if palette.isRainbow {
            return AnyShapeStyle(
                LinearGradient(
                    colors: palette.ringColors,
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
        }
        return AnyShapeStyle(palette.glowColor)
    }
}
