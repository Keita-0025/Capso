// App/Sources/History/HistoryToolbar.swift
import AppKit
import Observation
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
            item.preferredWidthForSearchField = 220
            item.searchField.placeholderString = String(localized: "Search text")
            item.searchField.sendsSearchStringImmediately = true
            item.searchField.delegate = self
            item.searchField.target = self
            item.searchField.action = #selector(searchChanged(_:))
            item.searchField.stringValue = model.query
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
