// App/Sources/History/HistoryView.swift
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import HistoryKit

struct HistoryView: View {
    let coordinator: HistoryCoordinator
    /// The window toolbar's filter and search.
    let toolbar: HistoryToolbarModel
    var onQuickLook: ([URL]) -> Void = { _ in }

    @State private var selection: Set<UUID> = []
    @State private var anchorID: UUID?
    /// What was selected when the anchor was last set: a Shift-click adds
    /// its range to this, so cards picked earlier with Command stay picked.
    @State private var rangeBase: Set<UUID> = []
    @State private var columns = 1
    /// The card under the pointer. The larger preview follows this, the same
    /// moment the card lifts and shows its actions.
    @State private var hoveredEntryID: UUID?
    /// Card frames in the history browser, so the preview can sit beside the
    /// card instead of under the toolbar.
    @State private var cardLayouts: [UUID: CGRect] = [:]
    /// Cards fly away at once; the history is only cleared after the undo
    /// window passes.
    @State private var clearingIDs: Set<UUID> = []
    @State private var clearTask: Task<Void, Never>?
    @FocusState private var isGridFocused: Bool

    private static let cardMinWidth: CGFloat = 180
    private static let gridSpacing: CGFloat = 14
    private static let undoSeconds: Double = 5
    private static let browserSpace = "historyBrowser"

    private var query: String { toolbar.query }

    /// The captures on screen: the current tab, narrowed by the search.
    private var visibleEntries: [HistoryEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return coordinator.entries }
        return coordinator.entries.filter { coordinator.textIndex.matches($0, query: trimmed) }
    }

    private var groupedEntries: [(String, [HistoryEntry])] {
        let calendar = Calendar.current
        let now = Date()
        var groups: [String: [HistoryEntry]] = [:]
        var order: [String] = []

        for entry in visibleEntries {
            let key: String
            if calendar.isDateInToday(entry.createdAt) {
                key = String(localized: "Today")
            } else if calendar.isDateInYesterday(entry.createdAt) {
                key = String(localized: "Yesterday")
            } else if let daysAgo = calendar.dateComponents([.day], from: entry.createdAt, to: now).day, daysAgo < 7 {
                let formatter = DateFormatter()
                formatter.setLocalizedDateFormatFromTemplate("EEEE")
                key = formatter.string(from: entry.createdAt)
            } else {
                let formatter = DateFormatter()
                formatter.dateStyle = .medium
                key = formatter.string(from: entry.createdAt)
            }

            if groups[key] == nil {
                order.append(key)
            }
            groups[key, default: []].append(entry)
        }

        return order.compactMap { key in
            guard let entries = groups[key] else { return nil }
            return (key, entries)
        }
    }

    var body: some View {
        mainBrowserView
            .onAppear {
                if coordinator.currentFilter == .collections {
                    coordinator.setFilter(.all)
                } else {
                    coordinator.loadEntries()
                }
            }
    }

    private var mainBrowserView: some View {
        Group {
            if visibleEntries.isEmpty {
                emptyState
            } else {
                grid
            }
        }
        .onAppear {
            toolbar.onClear = clearWithUndo
            toolbar.canClear = {
                clearingIDs.isEmpty && !coordinator.allEntryIDs().isEmpty
            }
        }
        .onChange(of: coordinator.currentFilter) { _, _ in
            clearSelection()
        }
        .onPreferenceChange(HistoryCardFrames.self) { toolbar.cardFrames = $0 }
        .onReceive(NotificationCenter.default.publisher(for: HistoryWindow.clearSelectionRequested)) { _ in
            clearSelection()
            hoveredEntryID = nil
            toolbar.isPreviewing = false
        }
        .onReceive(NotificationCenter.default.publisher(for: HistoryWindow.clearHoverRequested)) { _ in
            hoveredEntryID = nil
            toolbar.isPreviewing = false
        }
        // Quitting during the undo time still clears what was shown as cleared.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            if !clearingIDs.isEmpty { commitClear() }
        }
        .overlay(alignment: .bottom) {
            if !clearingIDs.isEmpty {
                undoToast
                    .padding(.bottom, 18)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .coordinateSpace(name: Self.browserSpace)
        .onChange(of: previewEntry?.id) { _, id in toolbar.isPreviewing = id != nil }
        .onPreferenceChange(HistoryCardLayouts.self) { cardLayouts = $0 }
        .overlay {
            HistoryHoverPreviewLayer(
                entry: previewEntry,
                card: previewEntry.flatMap { cardLayouts[$0.id] },
                thumbnailURL: previewEntry.flatMap { coordinator.thumbnailURL(for: $0) },
                fullURL: previewEntry.flatMap { previewImageURL(for: $0) }
            )
            .allowsHitTesting(false)
        }
    }

    private var grid: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    if !query.isEmpty, coordinator.textIndex.pendingCount > 0 {
                        Label {
                            Text("Reading text… \(coordinator.textIndex.pendingCount) left")
                        } icon: {
                            ProgressView().controlSize(.mini)
                        }
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    }
                    let sections = groupedEntries
                    let offsets = sectionOffsets(sections)
                    ForEach(Array(sections.enumerated()), id: \.element.0) { index, section in
                        sectionView(title: section.0, entries: section.1, firstIndex: offsets[index])
                    }
                }
                .modifier(HistorySelectionDrag(
                    selection: selectedEntries.map(\.id),
                    files: draggedFiles
                ))
                .padding(.horizontal, 18)
                .padding(.top, 10)
                .padding(.bottom, 24)
                .background(GeometryReader { geo in
                    Color.clear.onAppear { updateColumns(geo.size.width) }
                        .onChange(of: geo.size.width) { _, width in updateColumns(width) }
                })
            }
            .scrollEdgeEffectStyleIfAvailable()
            .focusable()
            .focused($isGridFocused)
            .focusEffectDisabled()
            .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
                moveSelection(press.key, extending: press.modifiers.contains(.shift))
                if let anchorID { proxy.scrollTo(anchorID) }
                return .handled
            }
            .onKeyPress(.space) {
                onQuickLook(selectedEntries.compactMap { coordinator.fullImageURL(for: $0) })
                return .handled
            }
            // The Mac backspace key sends U+007F, not `.delete` (U+0008).
            .onKeyPress(keys: [.delete, .deleteForward, KeyEquivalent("\u{7F}")]) { _ in
                guard !selection.isEmpty else { return .ignored }
                confirmDelete(selectedEntries)
                return .handled
            }
        }
    }

    // MARK: - Section

    private func sectionOffsets(_ sections: [(String, [HistoryEntry])]) -> [Int] {
        var offsets: [Int] = []
        var running = 0
        for section in sections {
            offsets.append(running)
            running += section.1.count
        }
        return offsets
    }

    private func sectionView(title: String, entries: [HistoryEntry], firstIndex: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 2)

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: Self.cardMinWidth), spacing: Self.gridSpacing)],
                spacing: Self.gridSpacing
            ) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { offset, entry in
                    HistoryItemView(
                        entry: entry,
                        coordinator: coordinator,
                        isSelected: selection.contains(entry.id),
                        dragsWithSelection: true,
                        onHoverChanged: { hovering in
                            setHovered(entry.id, hovering: hovering)
                        }
                    )
                    .id(entry.id)
                    .onDisappear { setHovered(entry.id, hovering: false) }
                    .simultaneousGesture(TapGesture().onEnded {
                        select(entry.id, modifiers: NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags)
                    })
                    .modifier(FlyAway(isGone: clearingIDs.contains(entry.id), order: firstIndex + offset))
                    .background {
                        if !clearingIDs.contains(entry.id) {
                            GeometryReader { geometry in
                                Color.clear
                                    .preference(
                                        key: HistoryCardFrames.self,
                                        value: [geometry.frame(in: .global)]
                                    )
                                    .preference(
                                        key: HistoryCardLayouts.self,
                                        value: [entry.id: geometry.frame(in: .named(Self.browserSpace))]
                                    )
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Clear

    private func clearWithUndo() {
        guard clearingIDs.isEmpty else { return }
        let ids = coordinator.allEntryIDs()
        guard !ids.isEmpty else { return }
        clearSelection()
        toolbar.hasPendingClear = true
        withAnimation(.easeOut(duration: 0.25)) { clearingIDs = ids }
        clearTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(Self.undoSeconds))
            guard !Task.isCancelled else { return }
            commitClear()
        }
    }

    private func undoClear() {
        clearTask?.cancel()
        clearTask = nil
        withAnimation(.spring(duration: 0.45, bounce: 0.25)) { clearingIDs = [] }
        toolbar.hasPendingClear = false
        toolbar.onClearFinished?()
    }

    private func commitClear() {
        clearTask?.cancel()
        clearTask = nil
        let ids = clearingIDs
        clearingIDs = []
        coordinator.deleteEntries(ids: ids)
        toolbar.hasPendingClear = false
        toolbar.onClearFinished?()
    }

    private var undoToast: some View {
        HStack(spacing: 12) {
            Text("Cleared \(clearingIDs.count) captures")
                .font(.system(size: 12, weight: .medium))
            Button("Undo", action: undoClear)
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.tint)
        }
        .padding(.horizontal, 16)
        .frame(height: 34)
        .liquidGlass(in: Capsule())
    }

    // MARK: - Selection

    private func clearSelection() {
        selection = []
        anchorID = nil
        rangeBase = []
    }

    /// The files a drag out of the grid carries, in the order they show.
    private func draggedFiles(_ ids: [UUID]) -> [HistoryDragFile] {
        // The same white streak that follows a card dragged out of the
        // corner.
        DragTrail.followPointerUntilRelease()
        let byID = Dictionary(visibleEntries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return ids.compactMap { id in
            guard let entry = byID[id], let url = coordinator.dragURL(for: entry) else { return nil }
            return HistoryDragFile(id: id, url: url)
        }
    }

    private var selectedEntries: [HistoryEntry] {
        selectableEntries.filter { selection.contains($0.id) }
    }

    /// The card the pointer is on. Leaving it hides the preview, the same way
    /// the edit buttons go away.
    private var previewEntry: HistoryEntry? {
        guard let id = hoveredEntryID else { return nil }
        return selectableEntries.first { $0.id == id }
    }

    private func setHovered(_ id: UUID, hovering: Bool) {
        if hovering {
            hoveredEntryID = id
        } else if hoveredEntryID == id {
            hoveredEntryID = nil
        }
    }

    /// Stills use the full capture so the preview is sharper than the card.
    /// Recordings fall back to the still thumbnail.
    private func previewImageURL(for entry: HistoryEntry) -> URL? {
        switch entry.captureMode {
        case .recording:
            return coordinator.thumbnailURL(for: entry)
        case .area, .fullscreen, .window, .pdfPage, .gif:
            return coordinator.fullImageURL(for: entry) ?? coordinator.thumbnailURL(for: entry)
        }
    }

    /// Cards flying away while clearing are out of reach of the keyboard.
    private var selectableEntries: [HistoryEntry] {
        visibleEntries.filter { !clearingIDs.contains($0.id) }
    }

    private func updateColumns(_ width: CGFloat) {
        columns = max(1, Int((width - 36 + Self.gridSpacing) / (Self.cardMinWidth + Self.gridSpacing)))
    }

    private func select(_ id: UUID, modifiers: NSEvent.ModifierFlags) {
        isGridFocused = true
        let ids = selectableEntries.map(\.id)
        if modifiers.contains(.command) {
            if selection.remove(id) == nil { selection.insert(id) }
            anchorID = id
            rangeBase = selection
        } else if modifiers.contains(.shift), let anchorID,
                  let from = ids.firstIndex(of: anchorID), let to = ids.firstIndex(of: id) {
            // The range from the anchor joins what was already picked; a
            // second Shift-click redraws only this range.
            selection = rangeBase.union(ids[min(from, to)...max(from, to)])
        } else {
            if !modifiers.contains(.shift), selection.count > 1, !selection.contains(id) {
                clearSelection()
                return
            }
            selection = [id]
            anchorID = id
            rangeBase = selection
        }
    }

    private func moveSelection(_ key: KeyEquivalent, extending: Bool) {
        let ids = selectableEntries.map(\.id)
        guard !ids.isEmpty else { return }
        guard let current = anchorID.flatMap(ids.firstIndex(of:)) else {
            selection = [ids[0]]
            anchorID = ids[0]
            rangeBase = selection
            return
        }
        let step: Int
        switch key {
        case .leftArrow: step = -1
        case .rightArrow: step = 1
        case .upArrow: step = -columns
        default: step = columns
        }
        let next = ids[min(max(current + step, 0), ids.count - 1)]
        if extending {
            selection.insert(next)
        } else {
            selection = [next]
        }
        anchorID = next
        rangeBase = selection
    }

    private func confirmDelete(_ entries: [HistoryEntry]) {
        guard !entries.isEmpty else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = entries.count == 1
            ? String(localized: "Delete capture?")
            : String(localized: "Delete \(entries.count) captures?")
        alert.informativeText = String(localized: "This will remove the capture from this Mac.")
        alert.addButton(withTitle: String(localized: "Delete"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let ids = selectableEntries.map(\.id)
        let nextID = ids.firstIndex { selection.contains($0) }
            .flatMap { first in ids.dropFirst(first).first { !selection.contains($0) } }
        selection = nextID.map { [$0] } ?? []
        anchorID = nextID
        rangeBase = selection
        for entry in entries {
            coordinator.deleteEntry(entry)
        }
    }

    // MARK: - Empty State

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: query.isEmpty ? "clock.arrow.circlepath" : "text.magnifyingglass")
                .font(.system(size: 28))
                .foregroundStyle(.tertiary)
                .padding(.bottom, 4)
            Group {
                if query.isEmpty {
                    Text("No captures yet")
                } else {
                    Text("No matches")
                }
            }
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(.secondary)
            if query.isEmpty {
                Text("Your screenshots and recordings will appear here")
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
            } else if coordinator.textIndex.pendingCount > 0 {
                Text("Reading text… \(coordinator.textIndex.pendingCount) left")
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct HistoryCardFrames: PreferenceKey {
    static let defaultValue: [CGRect] = []

    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) {
        value.append(contentsOf: nextValue())
    }
}

extension HistoryView {
    static func loadFileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let data = item as? Data,
                   let url = URL(dataRepresentation: data, relativeTo: nil) {
                    continuation.resume(returning: url)
                } else if let url = item as? URL {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}

private struct HistoryCardLayouts: PreferenceKey {
    static let defaultValue: [UUID: CGRect] = [:]

    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

/// The hovered photo, drawn beside its card and kept off the card so the
/// pointer does not lose the hover.
private struct HistoryHoverPreviewLayer: View {
    let entry: HistoryEntry?
    let card: CGRect?
    let thumbnailURL: URL?
    let fullURL: URL?

    var body: some View {
        GeometryReader { proxy in
            if let entry, let card, card.width > 1, let thumbnailURL {
                let size = Self.previewSize(for: entry, card: card, bounds: proxy.size)
                let origin = Self.previewOrigin(card: card, size: size, bounds: proxy.size)
                HistorySelectionPreview(
                    entryID: entry.id,
                    thumbnailURL: thumbnailURL,
                    fullURL: fullURL
                )
                .frame(width: size.width, height: size.height)
                .position(x: origin.x + size.width / 2, y: origin.y + size.height / 2)
            }
        }
    }

    /// Whole photo, clearly bigger than the cropped card, still inside the window.
    private static func previewSize(for entry: HistoryEntry, card: CGRect, bounds: CGSize) -> CGSize {
        let aspect = entry.imageWidth > 0 && entry.imageHeight > 0
            ? CGFloat(entry.imageWidth) / CGFloat(entry.imageHeight)
            : 16.0 / 10.0
        var width = min(max(card.width * 1.75, 260), min(440, bounds.width - 24))
        var height = width / aspect
        let maxHeight = min(320, bounds.height - 24)
        if height > maxHeight {
            height = maxHeight
            width = height * aspect
        }
        return CGSize(width: max(width, 1), height: max(height, 1))
    }

    /// Beside the card when there is room. Otherwise above or below it, never on top of it.
    private static func previewOrigin(card: CGRect, size: CGSize, bounds: CGSize) -> CGPoint {
        let gap: CGFloat = 12
        let right = card.maxX + gap
        let left = card.minX - gap - size.width
        let x: CGFloat
        let placedBeside: Bool
        if bounds.width - right >= size.width {
            x = right
            placedBeside = true
        } else if left >= 8 {
            x = left
            placedBeside = true
        } else {
            x = min(max(8, card.midX - size.width / 2), max(8, bounds.width - size.width - 8))
            placedBeside = false
        }
        var y = min(max(8, card.midY - size.height / 2), max(8, bounds.height - size.height - 8))
        if !placedBeside {
            let above = card.minY - gap - size.height
            y = above >= 8 ? above : min(card.maxY + gap, max(8, bounds.height - size.height - 8))
        }
        return CGPoint(x: x, y: y)
    }
}

/// A still of the hovered capture. The thumbnail shows immediately; the full
/// image replaces it when it has loaded.
private struct HistorySelectionPreview: View {
    let entryID: UUID
    let thumbnailURL: URL
    let fullURL: URL?
    @State private var image: NSImage?

    init(entryID: UUID, thumbnailURL: URL, fullURL: URL?) {
        self.entryID = entryID
        self.thumbnailURL = thumbnailURL
        self.fullURL = fullURL
        _image = State(initialValue: NSImage(contentsOf: thumbnailURL))
    }

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black.opacity(0.35))
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                    }
                    .shadow(color: .black.opacity(0.32), radius: 16, y: 8)
            }
        }
        .task(id: entryID) {
            guard let fullURL, fullURL != thumbnailURL else { return }
            if let loaded = NSImage(contentsOf: fullURL) {
                image = loaded
            }
        }
    }
}

/// Clearing history sends the cards down and away one after another.
private struct FlyAway: ViewModifier {
    let isGone: Bool
    let order: Int

    func body(content: Content) -> some View {
        content
            .scaleEffect(isGone ? 0.25 : 1, anchor: .bottom)
            .offset(y: isGone ? 80 : 0)
            .opacity(isGone ? 0 : 1)
            .blur(radius: isGone ? 6 : 0)
            .allowsHitTesting(!isGone)
            .animation(
                isGone
                    ? .easeIn(duration: 0.32).delay(min(Double(order) * 0.025, 0.5))
                    : .spring(duration: 0.45, bounce: 0.25).delay(min(Double(order) * 0.015, 0.3)),
                value: isGone
            )
    }
}

private extension View {
    /// The soft fade under the floating bar, as in system apps.
    @ViewBuilder
    func scrollEdgeEffectStyleIfAvailable() -> some View {
#if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            // A crisp edge under the toolbar, not a blurred band.
            self.scrollEdgeEffectStyle(.hard, for: .top)
        } else {
            self
        }
#else
        self
#endif
    }
}

/// One file a drag out of the history carries.
struct HistoryDragFile: Transferable, Identifiable {
    let id: UUID
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(exporting: \.url)
    }
}

/// Lets a drag that starts on a selected card carry every selected card,
/// as in Finder; a drag from a card outside the selection carries that
/// card alone. Before macOS 26 each card carries only its own file.
private struct HistorySelectionDrag: ViewModifier {
    let selection: [UUID]
    let files: @MainActor ([UUID]) -> [HistoryDragFile]

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .dragContainer(for: HistoryDragFile.self) { ids in
                    MainActor.assumeIsolated { files(ids) }
                }
                .dragContainerSelection(selection)
        } else {
            content
        }
    }
}
