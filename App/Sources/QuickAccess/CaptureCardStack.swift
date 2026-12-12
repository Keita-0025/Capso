// App/Sources/QuickAccess/CaptureCardStack.swift
import AppKit
import SharedKit

@MainActor
struct CaptureCardClipboardItem {
    let pasteboard: NSPasteboard
    let fileURL: () throws -> URL
    var copyImage: (() -> Bool)?
    let shouldCloseAfterPaste: () -> Bool
    let onConfirmedPaste: () -> Void
}

/// A capture card in the corner of the screen: a screenshot or a recording.
@MainActor
protocol StackedCaptureCard: NSWindow {
    /// The screen whose corner the card sits in.
    var stackScreen: NSScreen { get }
    func repositionForStack(index: Int, count: Int, animated: Bool)
    /// Starts the card's auto-close wait over, unless it is paused because
    /// the pointer is on the card or it is being dragged.
    func restartAutoDismissIfRunning()
    /// The pile was locked or unlocked; pause or restart this card's timer.
    func lockChanged()
    /// Throws the capture away: its saved file goes to the Trash, its
    /// history entry is removed and the card closes. If the file cannot be
    /// moved, the card and history stay. Nil when the card has nothing to
    /// delete.
    var onDeleteCapture: (() -> Void)? { get }
    /// True while a deletion waits on something (a recording's auto-save),
    /// so the next press goes to the card below.
    var isDeletingCapture: Bool { get }
    /// Where the pile last placed the card; `frame` may still be moving
    /// toward it.
    var stackFrame: CGRect { get }
    /// The file represented by this card, if it is ready to drag.
    var captureFileURL: URL? { get }
    var clipboardItem: CaptureCardClipboardItem? { get }
    /// Hides the card while the whole pile is dragged.
    func beginPileDrag()
    /// Restores the card after a cancelled drag, or closes it after a drop.
    func endPileDrag(dropped: Bool)
    /// Pauses auto-close and gives subtle visual feedback while the tray frame is hovered.
    func setTrayHovered(_ hovering: Bool)
    /// Sets a one-shot stagger delay consumed by the next `close()` animation.
    func setNextCloseDelay(_ delay: TimeInterval)
    /// Configures batch dismissal metadata (how many cards are vanishing together
    /// and whether this card should emit its own Light Smoke burst).
    func setNextDismissalBatch(count: Int, emitOwnSmoke: Bool)
    /// Settings governing Quick Access visual effects for this card.
    var quickAccessSettings: AppSettings { get }
    /// Dismisses the card from the floating stack while keeping the capture in History.
    func dismissFromStack(after delay: TimeInterval)
    func evictFromStack()
}

extension StackedCaptureCard {
    func setNextDismissalBatch(count: Int, emitOwnSmoke: Bool) {}
    var quickAccessSettings: AppSettings { AppSettings() }
}

/// One pile for screenshot and recording cards alike: the newest sits on
/// top, and each new capture starts every card's wait over, so cards from a
/// burst of captures leave together.
@MainActor
final class CaptureCardStack {
    static let shared = CaptureCardStack()
    private static let capacity = 5
    /// Tight window for rapid double-press dismissal so deliberate two-card
    /// deletes never accidentally clear the entire stack.
    static let rapidDoubleTapInterval: TimeInterval = 0.24
    /// Stagger between cards when multiple cards glide away together.
    static let cascadeDismissStep: TimeInterval = 0.038
    /// Marker attached to item 0 of Capso's clipboard publications. Clipboard
    /// daemons that clone items to add `org.nspasteboard.TransientType` (or
    /// temporarily stash and restore the clipboard for voice dictation) preserve
    /// this token even though `NSPasteboard.changeCount` increments.
    static let publicationMarkerType = NSPasteboard.PasteboardType("com.awesomemacapps.capso.publication")

    /// Oldest first; the oldest sits at the bottom of its screen's pile.
    private var cards: [any StackedCaptureCard] = []
    private struct ClipboardPublication {
        let pasteboard: NSPasteboard
        let token: String
        let changeCount: Int
        let cardIDs: Set<ObjectIdentifier>
        let isBatch: Bool
    }

    /// True while the pile is locked: cards do not close by themselves on
    /// their auto-close timer, while drag-and-drop and paste still dismiss them.
    private(set) var isLocked = false
    private var activeClipboard: ClipboardPublication?
    private var dismissingConfirmedCards: Set<ObjectIdentifier> = []
    private var pasteWatchTasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var pasteKeyMonitor: Any?
    private var pasteEventTap: CFMachPort?
    private var pasteEventTapSource: CFRunLoopSource?
    private var isBatchRemoving = false
    private var pendingDeleteWorkItem: DispatchWorkItem?
    private var pendingReceiptCardIDs: Set<ObjectIdentifier> = []
    private var pendingReceiptFlushWorkItem: DispatchWorkItem?
    private var pileDrag: (displayID: CGDirectDisplayID, cards: [any StackedCaptureCard], trail: DragTrail, dropGuard: DropGuard?, image: PileDragImage)?
    private var pileReturning = false
    /// Active tray/border grip views currently hovered, keyed by display.
    private var hoveredGrips: [CGDirectDisplayID: Set<ObjectIdentifier>] = [:]

    /// Locks or unlocks all visible capture cards. The shortcut is a no-op
    /// when there is no pile to keep on screen.
    func toggleLock() {
        guard !cards.isEmpty else { return }
        isLocked.toggle()
        for tray in trays.values { tray.setLocked(isLocked) }
        for card in cards { card.lockChanged() }
    }

    /// Puts `card` on top of the pile. The card itself is placed without
    /// animation, ready for its own entrance.
    func add(_ card: any StackedCaptureCard) {
        cancelPendingDelete()
        cards.removeAll { $0 === card }
        if cards.count >= Self.capacity, let oldest = cards.first {
            remove(oldest)
            oldest.evictFromStack()
        }
        cards.append(card)
        restack(skipping: card)
        for other in cards where other !== card {
            other.restartAutoDismissIfRunning()
        }
    }

    func contains(_ card: any StackedCaptureCard) -> Bool {
        cards.contains { $0 === card }
    }

    var clipboardFileURLs: Set<URL> {
        Set(cards.compactMap { card in
            guard let item = card.clipboardItem, item.copyImage == nil else { return nil }
            return try? item.fileURL().standardizedFileURL
        })
    }

    /// Takes `card` out of the pile and closes the gap it leaves.
    func remove(_ card: any StackedCaptureCard) {
        guard cards.contains(where: { $0 === card }) else { return }
        let cardID = ObjectIdentifier(card)
        cards.removeAll { $0 === card }
        pasteWatchTasks.removeValue(forKey: cardID)?.cancel()
        if cards.isEmpty {
            cancelPendingDelete()
            pendingReceiptFlushWorkItem?.cancel()
            pendingReceiptFlushWorkItem = nil
            pendingReceiptCardIDs.removeAll()
            // A card may be replaced in the same turn. Reset only if the pile
            // is still empty after queued capture work has had a chance to run.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.cards.isEmpty else { return }
                self.isLocked = false
                for tray in self.trays.values { tray.setLocked(false) }
            }
        }
        if !dismissingConfirmedCards.contains(cardID),
           let publication = activeClipboard,
           publication.isBatch,
           card.clipboardItem?.pasteboard.name == publication.pasteboard.name,
           isPublicationCurrent(publication) {
            publishClipboard(publication.pasteboard, newestItemAlreadyCopied: false)
        } else if let publication = activeClipboard,
                  !cards.contains(where: { publication.cardIDs.contains(ObjectIdentifier($0)) }) {
            activeClipboard = nil
        }
        updatePasteKeyMonitor()
        guard !isBatchRemoving else { return }
        restack()
        // The frame lets go of the card's place as the pile closes up.
        updateTray(on: card.stackScreen, duration: 0.25, timing: CAMediaTimingFunction(name: .easeOut))
    }

    /// Both screenshots and recordings use the stack's order. In a mixed
    /// paste, every capture must be a file so Chromium receives every item.
    func publishClipboard(_ pasteboard: NSPasteboard, newestItemAlreadyCopied: Bool = true) {
        activeClipboard = nil
        let items = cards.compactMap { card in
            card.clipboardItem.flatMap { item in
                item.pasteboard.name == pasteboard.name ? (card, item) : nil
            }
        }
        guard let (newestCard, newest) = items.last else {
            updatePasteKeyMonitor()
            return
        }
        let token = UUID().uuidString
        if items.count > 1, let files = try? items.map({ try $0.1.fileURL() }),
           writeFiles(files, to: pasteboard, token: token) {
            activeClipboard = ClipboardPublication(
                pasteboard: pasteboard,
                token: token,
                changeCount: pasteboard.changeCount,
                cardIDs: Set(items.map { ObjectIdentifier($0.0) }),
                isBatch: true
            )
            for ((card, item), file) in zip(items, files) {
                watchPaste(of: card, item: item, file: file)
            }
            updatePasteKeyMonitor()
            return
        }

        // A lone screenshot retains the user's image clipboard format.
        if let copyImage = newest.copyImage {
            let copied: Bool
            if items.count == 1 && newestItemAlreadyCopied {
                if stampPublication(token, on: pasteboard) {
                    copied = true
                } else {
                    // Another process took pasteboard ownership before we stamped;
                    // re-copy once so our publication marker rides along.
                    copied = copyImage() && {
                        _ = stampPublication(token, on: pasteboard)
                        return true
                    }()
                }
            } else {
                copied = copyImage()
                if copied { _ = stampPublication(token, on: pasteboard) }
            }
            guard copied else {
                updatePasteKeyMonitor()
                return
            }
            activeClipboard = ClipboardPublication(
                pasteboard: pasteboard,
                token: token,
                changeCount: pasteboard.changeCount,
                cardIDs: [ObjectIdentifier(newestCard)],
                isBatch: false
            )
            watchPaste(of: newestCard, item: newest)
        } else if let file = try? newest.fileURL() {
            let wrote: Bool
            if items.count == 1 && newestItemAlreadyCopied {
                if stampPublication(token, on: pasteboard) {
                    wrote = true
                } else {
                    wrote = writeFiles([file], to: pasteboard, token: token)
                }
            } else {
                wrote = writeFiles([file], to: pasteboard, token: token)
            }
            guard wrote else {
                updatePasteKeyMonitor()
                return
            }
            activeClipboard = ClipboardPublication(
                pasteboard: pasteboard,
                token: token,
                changeCount: pasteboard.changeCount,
                cardIDs: [ObjectIdentifier(newestCard)],
                isBatch: false
            )
            watchPaste(of: newestCard, item: newest, file: file)
        }
        updatePasteKeyMonitor()
    }

    private func writeFiles(_ files: [URL], to pasteboard: NSPasteboard, token: String) -> Bool {
        pasteboard.clearContents()
        guard pasteboard.writeObjects(files.map { $0 as NSURL }) else { return false }
        _ = stampPublication(token, on: pasteboard)
        return true
    }

    @discardableResult
    private func stampPublication(_ token: String, on pasteboard: NSPasteboard) -> Bool {
        guard pasteboard.addTypes([Self.publicationMarkerType], owner: nil) != 0 else {
            return false
        }
        return pasteboard.setString(token, forType: Self.publicationMarkerType)
    }

    private func isPublicationCurrent(_ publication: ClipboardPublication) -> Bool {
        if publication.pasteboard.string(forType: Self.publicationMarkerType) == publication.token {
            return true
        }
        return publication.pasteboard.changeCount == publication.changeCount
    }

    private func watchPaste(
        of card: any StackedCaptureCard,
        item: CaptureCardClipboardItem,
        file: URL? = nil
    ) {
        let cardID = ObjectIdentifier(card)
        pasteWatchTasks.removeValue(forKey: cardID)?.cancel()
        guard item.shouldCloseAfterPaste(),
              let receipt = QuickAccessPasteReceipt(
                  pasteboard: item.pasteboard,
                  recordingURL: item.copyImage == nil ? file : nil,
                  imageFileURL: item.copyImage != nil ? file : nil
              ) else { return }
        pasteWatchTasks[cardID] = Task { [weak self, weak card] in
            guard await receipt.waitForConfirmation(while: {
                guard let self, let card else { return false }
                return item.shouldCloseAfterPaste() && self.cards.contains { $0 === card }
            }), !Task.isCancelled, let self, let card else { return }
            self.pasteWatchTasks.removeValue(forKey: cardID)
            self.enqueueConfirmedReceiptDismissal(cardID: ObjectIdentifier(card))
        }
    }

    /// Coalesces paste receipts arriving within a brief burst (e.g. a multi-file
    /// paste in T3 Code) so all confirmed cards glide out in one smooth cascade
    /// instead of restacking down between individual receipts.
    private func enqueueConfirmedReceiptDismissal(cardID: ObjectIdentifier) {
        pendingReceiptCardIDs.insert(cardID)
        guard pendingReceiptFlushWorkItem == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingReceiptFlushWorkItem = nil
            let ids = self.pendingReceiptCardIDs
            self.pendingReceiptCardIDs.removeAll()
            guard self.pileDrag == nil else { return }
            let targets = self.cards.filter {
                ids.contains(ObjectIdentifier($0)) && $0.clipboardItem?.shouldCloseAfterPaste() == true
            }
            guard !targets.isEmpty else { return }
            self.dismissCards(targets, clearActiveClipboard: false) { card, delay in
                card.setNextCloseDelay(delay)
                card.clipboardItem?.onConfirmedPaste()
            }
        }
        pendingReceiptFlushWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04, execute: work)
    }

    /// True for a user-initiated plain ⌘V key-down event (ignoring ⇧⌘V clipboard
    /// managers, key repeats, and ⌘V injected by voice-dictation utilities).
    static func isPasteShortcut(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, !event.isARepeat else { return false }
        if let sourcePID = event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID),
           sourcePID != 0,
           sourcePID != Int64(getpid()) {
            return false
        }
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard modifiers == .command else { return false }
        let chars = event.charactersIgnoringModifiers ?? ""
        if chars.lowercased() == "v" {
            return true
        }
        // Non-Latin input sources (e.g. Japanese Kana) or synthetic events with empty
        // characters may not yield "v"; fall back to physical ANSI V (keyCode 9)
        // only when no ASCII character matched.
        if (chars.isEmpty || chars.unicodeScalars.allSatisfy({ !$0.isASCII })),
           event.keyCode == 9 {
            return true
        }
        return false
    }

    /// Dismisses the cards currently represented on the clipboard when a global ⌘V
    /// lands in another app. Captures stay in History and the clipboard stays untouched.
    @discardableResult
    func handlePasteShortcut(_ event: NSEvent) -> Bool {
        guard Self.isPasteShortcut(event) else { return false }
        return dismissPublishedClipboardCardsIfUnchanged()
    }

    @discardableResult
    func dismissPublishedClipboardCardsIfUnchanged() -> Bool {
        guard pileDrag == nil, let publication = activeClipboard else { return false }
        // Do not wipe `activeClipboard` on mismatch: voice-dictation utilities may
        // borrow the clipboard briefly and then restore our exact snapshot.
        guard isPublicationCurrent(publication) else { return false }
        let targets = cards.filter { card in
            publication.cardIDs.contains(ObjectIdentifier(card))
                && card.clipboardItem?.shouldCloseAfterPaste() == true
        }
        guard !targets.isEmpty else { return false }

        cancelPendingDelete()
        dismissCards(targets) { card, delay in
            card.setNextCloseDelay(delay)
            card.clipboardItem?.onConfirmedPaste()
        }
        return true
    }

    /// Dismisses every visible capture card from the floating stack while
    /// keeping every capture in History. Cards leave in a brief top-to-bottom
    /// cascade so the pile clears naturally.
    @discardableResult
    func dismissAll() -> Bool {
        cancelPendingDelete()
        guard !cards.isEmpty, pileDrag == nil else { return false }
        let targets = cards
        dismissCards(targets) { card, delay in
            card.dismissFromStack(after: delay)
        }
        return true
    }

    private func dismissCards(
        _ targets: [any StackedCaptureCard],
        clearActiveClipboard: Bool = true,
        close: (any StackedCaptureCard, TimeInterval) -> Void
    ) {
        if clearActiveClipboard {
            // Clear activeClipboard before closing cards so remove(_:) never
            // overwrites the clipboard while a receiving app reads a paste.
            activeClipboard = nil
            updatePasteKeyMonitor()
        }
        let targetIDs = Set(targets.map(ObjectIdentifier.init))
        pendingReceiptCardIDs.subtract(targetIDs)
        for card in targets {
            pasteWatchTasks.removeValue(forKey: ObjectIdentifier(card))?.cancel()
        }

        let affectedScreens = Array(Dictionary(
            targets.map { ($0.stackScreen.displayID, $0.stackScreen) },
            uniquingKeysWith: { first, _ in first }
        ).values)

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let step: TimeInterval = reduceMotion ? 0 : Self.cascadeDismissStep
        let cascadeSpan = step * Double(max(0, targets.count - 1))

        // Emit one count-scaled Light Smoke overlay per screen so 1 / 2 / 3+ card
        // dismissals share a unified plume and never double-spawn per-card smoke.
        let orderedTargets = Array(targets.reversed().enumerated())
        let effectSettings = targets.last?.quickAccessSettings ?? AppSettings()
        let dismissEffectEnabled = effectSettings.quickAccessDismissEffectEnabled
        var smokeBurstsByScreen: [CGDirectDisplayID: [QuickAccessLightSmoke.CardBurst]] = [:]
        if dismissEffectEnabled {
            for (offset, card) in orderedTargets {
                guard card.isVisible, card.alphaValue > 0 else { continue }
                let frame = card.stackFrame.isEmpty ? card.frame : card.stackFrame
                let photo = Self.photoRect(of: frame)
                let delay = TimeInterval(offset) * step
                smokeBurstsByScreen[card.stackScreen.displayID, default: []].append(
                    QuickAccessLightSmoke.CardBurst(rect: photo, delay: delay)
                )
            }
            if !reduceMotion {
                for bursts in smokeBurstsByScreen.values where !bursts.isEmpty {
                    QuickAccessLightSmoke.show(cards: bursts, dismissedCount: bursts.count, settings: effectSettings)
                }
            }
        }

        dismissingConfirmedCards.formUnion(targetIDs)
        isBatchRemoving = true
        defer {
            isBatchRemoving = false
            dismissingConfirmedCards.subtract(targetIDs)
            restack()
            let trayDuration = (dismissEffectEnabled ? 0.22 : 0.26) + cascadeSpan
            for screen in affectedScreens {
                updateTray(on: screen, duration: trayDuration, timing: CAMediaTimingFunction(name: .easeOut))
            }
        }

        // Top card vanishes first, cascading smoothly down the stack.
        for (offset, card) in orderedTargets {
            let screenCount = max(1, smokeBurstsByScreen[card.stackScreen.displayID]?.count ?? 1)
            card.setNextDismissalBatch(count: screenCount, emitOwnSmoke: false)
            close(card, TimeInterval(offset) * step)
        }
    }

    private func updatePasteKeyMonitor() {
        let shouldWatch = activeClipboard.map { publication in
            publication.pasteboard.name == .general && cards.contains { card in
                publication.cardIDs.contains(ObjectIdentifier(card))
                    && card.clipboardItem?.shouldCloseAfterPaste() == true
            }
        } ?? false

        if shouldWatch {
            if pasteKeyMonitor == nil {
                pasteKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                    guard Self.isPasteShortcut(event) else { return }
                    Task { @MainActor [weak self] in
                        self?.handlePasteShortcut(event)
                    }
                }
            }
            installPasteEventTapIfPermitted()
        } else {
            if let monitor = pasteKeyMonitor {
                NSEvent.removeMonitor(monitor)
                pasteKeyMonitor = nil
            }
            removePasteEventTap()
        }
    }

    /// Listen-only session tap so ⌘V detection works with either Input Monitoring
    /// or Accessibility permission (global NSEvent monitors require Accessibility
    /// on newer macOS releases, whereas a listen-only tap also works with Input Monitoring).
    private func installPasteEventTapIfPermitted() {
        guard pasteEventTap == nil,
              CGPreflightListenEventAccess() || AXIsProcessTrusted() else { return }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: CGEventMask(1 << CGEventType.keyDown.rawValue),
            callback: { _, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    let stack = Unmanaged<CaptureCardStack>.fromOpaque(refcon).takeUnretainedValue()
                    MainActor.assumeIsolated {
                        if let tap = stack.pasteEventTap {
                            CGEvent.tapEnable(tap: tap, enable: true)
                        }
                    }
                    return Unmanaged.passUnretained(event)
                }
                guard type == .keyDown,
                      event.getIntegerValueField(.keyboardEventAutorepeat) == 0 else {
                    return Unmanaged.passUnretained(event)
                }
                let sourcePID = event.getIntegerValueField(.eventSourceUnixProcessID)
                guard sourcePID == 0 || sourcePID == Int64(getpid()) else {
                    return Unmanaged.passUnretained(event)
                }
                let flags = event.flags.intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl])
                guard flags == .maskCommand else {
                    return Unmanaged.passUnretained(event)
                }
                let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
                if let nsEvent = NSEvent(cgEvent: event) {
                    if CaptureCardStack.isPasteShortcut(nsEvent) {
                        Task { @MainActor in
                            guard !NSApp.isActive else { return }
                            CaptureCardStack.shared.handlePasteShortcut(nsEvent)
                        }
                    }
                } else if keyCode == 9 {
                    Task { @MainActor in
                        guard !NSApp.isActive else { return }
                        CaptureCardStack.shared.dismissPublishedClipboardCardsIfUnchanged()
                    }
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: refcon
        ) else { return }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        pasteEventTap = tap
        pasteEventTapSource = source
    }

    private func removePasteEventTap() {
        if let tap = pasteEventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            pasteEventTap = nil
        }
        if let source = pasteEventTapSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            pasteEventTapSource = nil
        }
    }

    /// Handles a press of the delete-latest shortcut:
    /// - Single press (or spaced presses): after `doubleTapInterval`, deletes
    ///   the newest card to the Trash and removes it from History.
    /// - Rapid double-press within `doubleTapInterval`: cancels the pending
    ///   Trash deletion and smoothly dismisses every visible card to History.
    @discardableResult
    func handleDeleteShortcut(doubleTapInterval: TimeInterval = rapidDoubleTapInterval) -> Bool {
        guard !cards.isEmpty, pileDrag == nil else {
            cancelPendingDelete()
            return false
        }
        if let pending = pendingDeleteWorkItem {
            pending.cancel()
            pendingDeleteWorkItem = nil
            return dismissAll()
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingDeleteWorkItem = nil
            self.deleteNewest()
        }
        pendingDeleteWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + doubleTapInterval, execute: work)
        return true
    }

    func cancelPendingDelete() {
        pendingDeleteWorkItem?.cancel()
        pendingDeleteWorkItem = nil
    }

    /// Deletes the capture on top of the pile: the newest card on any screen.
    /// Pressing again deletes the next newest. Returns false when no card
    /// is showing.
    @discardableResult
    func deleteNewest() -> Bool {
        guard let card = cards.last(where: { $0.onDeleteCapture != nil && !$0.isDeletingCapture }),
              let delete = card.onDeleteCapture else { return false }
        delete()
        return true
    }

    /// The card column is a return area: a drag released here is cancelled
    /// instead of being delivered to a window behind the hidden cards.
    private static func returnArea(around card: any StackedCaptureCard) -> CGRect {
        let place = card.stackFrame.isEmpty ? card.frame : card.stackFrame
        let screen = card.stackScreen.frame
        let width = place.width * 1.5
        let x: CGFloat
        if place.midX > screen.midX + 1 {
            x = screen.maxX - width
        } else if place.midX < screen.midX - 1 {
            x = screen.minX
        } else {
            x = place.midX - width / 2
        }
        return CGRect(x: x, y: screen.minY, width: width, height: screen.height)
    }

    /// Starts a native multi-file drag from the frame around this display's
    /// cards. Each card gathers into one animated pile under the pointer.
    func beginPileDrag(on displayID: CGDirectDisplayID, from view: PileGripView, event: NSEvent) {
        guard pileDrag == nil, !pileReturning, let window = view.window else { return }
        let pile = cards.filter { $0.stackScreen.displayID == displayID }
        let pointerInView = view.convert(event.locationInWindow, from: nil)
        let blank = NSImage(size: NSSize(width: 1, height: 1))
        var items: [NSDraggingItem] = []
        var lifted: [any StackedCaptureCard] = []
        var pictures: [PileDragImage.Card] = []

        for card in pile {
            // Wait until every card has a file so a pile drag never silently
            // drops only part of the visible stack.
            guard let url = card.captureFileURL else { return }
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            item.setDraggingFrame(NSRect(origin: pointerInView, size: blank.size), contents: blank)
            items.append(item)
            lifted.append(card)
            if let image = Self.snapshot(of: card) {
                pictures.append(PileDragImage.Card(image: image, frame: card.frame))
            }
        }
        guard !items.isEmpty, lifted.count == pile.count, let first = lifted.first else { return }

        let session = view.beginDraggingSession(with: items, event: event, source: view)
        session.animatesToStartingPositionsOnCancelOrFail = false
        session.draggingFormation = .pile
        let pointer = CGPoint(
            x: event.locationInWindow.x + window.frame.minX,
            y: event.locationInWindow.y + window.frame.minY
        )
        let leaderRect = lifted
            .min {
                let a = Self.photoRect(of: $0.stackFrame.isEmpty ? $0.frame : $0.stackFrame)
                let b = Self.photoRect(of: $1.stackFrame.isEmpty ? $1.frame : $1.stackFrame)
                return hypot(a.midX - pointer.x, a.midY - pointer.y) < hypot(b.midX - pointer.x, b.midY - pointer.y)
            }
            .map { Self.photoRect(of: $0.stackFrame.isEmpty ? $0.frame : $0.stackFrame) }

        clearTrayHover(on: displayID)
        let image = PileDragImage(cards: pictures, pointer: pointer)
        pileDrag = (displayID, lifted, DragTrail(), DropGuard(over: Self.returnArea(around: first)), image)
        trays[displayID]?.setPileDragging(true, targetRect: leaderRect)
        for card in lifted { card.beginPileDrag() }
    }

    func pileDragMoved(to screenPoint: CGPoint) {
        pileDrag?.trail.move(to: screenPoint)
        pileDrag?.image.move(to: screenPoint)
    }

    /// A successful drop gathers and removes cards when close-after-drag is
    /// enabled. A cancelled drag sends the cards back to their original places.
    func endPileDrag(dropped: Bool) {
        guard let drag = pileDrag else { return }
        pileDrag = nil
        drag.trail.finish()
        drag.dropGuard?.remove()
        let finish = { [weak self] in
            for card in drag.cards { card.endPileDrag(dropped: dropped) }
            self?.trays[drag.displayID]?.setPileDragging(false)
        }
        if dropped {
            drag.image.pop(then: finish)
        } else {
            pileReturning = true
            drag.image.returnHome { [weak self] in
                self?.pileReturning = false
                finish()
            }
        }
    }

    /// Returns the tray currently managing `screen`, if any.
    func tray(on screen: NSScreen) -> CardTray? {
        trays[screen.displayID]
    }

    func setGripHovered(_ hovering: Bool, source: ObjectIdentifier, on displayID: CGDirectDisplayID) {
        guard pileDrag == nil else {
            clearTrayHover(on: displayID)
            return
        }
        var active = hoveredGrips[displayID] ?? []
        let wasHovered = !active.isEmpty
        if hovering {
            active.insert(source)
        } else {
            active.remove(source)
        }
        if active.isEmpty {
            hoveredGrips[displayID] = nil
        } else {
            hoveredGrips[displayID] = active
        }
        let isNowHovered = !active.isEmpty
        guard isNowHovered != wasHovered else { return }
        applyTrayHover(isNowHovered, on: displayID)
    }

    func clearTrayHover(on displayID: CGDirectDisplayID) {
        let hadHover = hoveredGrips.removeValue(forKey: displayID)?.isEmpty == false
        if hadHover || trays[displayID]?.isHovering == true {
            applyTrayHover(false, on: displayID)
        }
    }

    private func applyTrayHover(_ hovering: Bool, on displayID: CGDirectDisplayID) {
        trays[displayID]?.setHovering(hovering)
        for card in cards where card.stackScreen.displayID == displayID {
            card.setTrayHovered(hovering)
        }
    }

    private static func snapshot(of card: any StackedCaptureCard) -> NSImage? {
        guard let view = card.contentView,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(bitmap)
        return image
    }

    /// Where the photo sits inside a card's window, and how round it is.
    /// Screenshot and recording cards share the layout.
    static let photoCornerRadius: CGFloat = 12
    static func photoRect(of cardFrame: CGRect) -> CGRect {
        cardFrame.insetBy(dx: 10, dy: 12)
    }

    /// The light frames around each screen's pile.
    private var trays: [CGDirectDisplayID: CardTray] = [:]

    /// As `card` flies in to land at `frame` in `delay` seconds, the frame
    /// around the pile stretches to take it, arriving with the card, and
    /// brightens for a moment. When the card flies from `start` (its frame
    /// at take-off, screen coordinates), its photo's edge chases it in.
    func lightUp(
        landing card: any StackedCaptureCard,
        at frame: CGRect,
        from start: CGRect? = nil,
        after delay: CFTimeInterval,
        timing: CAMediaTimingFunction = CAMediaTimingFunction(name: .easeOut)
    ) {
        var origins: [ObjectIdentifier: CGRect] = [:]
        if let start, !start.isEmpty, frame.width > 0 {
            origins[ObjectIdentifier(card)] = Self.photoRect(of: start, scaledFrom: frame)
        }
        updateTray(on: card.stackScreen, origins: origins, duration: delay, timing: timing)
        trays[card.stackScreen.displayID]?.flash(after: delay)
    }

    /// The photo in a card drawn at `cardFrame`, a scaled copy of a card
    /// whose full size is `fullFrame`.
    private static func photoRect(of cardFrame: CGRect, scaledFrom fullFrame: CGRect) -> CGRect {
        let scale = cardFrame.width / fullFrame.width
        let full = photoRect(of: fullFrame)
        return cardFrame.insetBy(
            dx: (full.minX - fullFrame.minX) * scale,
            dy: (full.minY - fullFrame.minY) * scale
        )
    }

    /// How many captures are under way; the frames stay off the screen
    /// until the last one is done, even if a card lands meanwhile.
    private var trayHideCount = 0

    /// Takes the frames off the screen while a capture is taken. Pair each
    /// call with `unhideTrays()`.
    func hideTrays() {
        trayHideCount += 1
        QuickAccessLightSmoke.dismissAll()
        for tray in trays.values { tray.hide() }
    }

    func unhideTrays() {
        trayHideCount = max(0, trayHideCount - 1)
        guard trayHideCount == 0 else { return }
        for tray in trays.values { tray.unhide() }
    }

    /// Fits the frame on `screen` to the cards in its pile, including one
    /// still flying in: each card's place is set as soon as it joins.
    private func updateTray(
        on screen: NSScreen,
        origins: [ObjectIdentifier: CGRect] = [:],
        duration: CFTimeInterval,
        timing: CAMediaTimingFunction
    ) {
        let id = screen.displayID
        let screenCards = cards.filter { $0.stackScreen.displayID == id }
        let photos = screenCards
            .map { (id: ObjectIdentifier($0), rect: Self.photoRect(of: $0.stackFrame.isEmpty ? $0.frame : $0.stackFrame)) }
        guard let first = photos.first?.rect else {
            trays[id]?.close(duration: duration) { [weak self] in self?.trays[id] = nil }
            return
        }
        let cardSettings = screenCards.last?.quickAccessSettings ?? AppSettings()
        let union = photos.dropFirst().reduce(first) { $0.union($1.rect) }
        // After a resolution or display change the old tray's window and
        // coordinates no longer fit the screen: start a new one.
        if let old = trays[id], old.screenFrame != screen.frame {
            old.discard()
            trays[id] = nil
        }
        let tray: CardTray
        if let existing = trays[id] {
            tray = existing
            tray.updateSettings(cardSettings)
        } else {
            tray = CardTray(screen: screen, settings: cardSettings)
            if trayHideCount > 0 { tray.hide() }
            trays[id] = tray
        }
        tray.setLocked(isLocked)
        tray.set(union, photos: photos, origins: origins, duration: duration, timing: timing)
    }

    func restack(skipping skipAnimation: (any StackedCaptureCard)? = nil) {
        var perScreen: [CGDirectDisplayID: [any StackedCaptureCard]] = [:]
        for card in cards {
            perScreen[card.stackScreen.displayID, default: []].append(card)
        }
        for (_, pile) in perScreen {
            for (index, card) in pile.enumerated() {
                card.repositionForStack(index: index, count: pile.count, animated: card !== skipAnimation)
            }
            // The frame follows the cards. A card that has just joined is
            // still on its way, so its arrival stretches the frame instead,
            // in time with its flight.
            guard skipAnimation == nil, let screen = pile.first?.stackScreen else { continue }
            updateTray(on: screen, duration: 0.25, timing: CAMediaTimingFunction(name: .easeOut))
        }
    }
}

/// An invisible grip over the frame around a card pile. It starts a
/// multi-file drag when the frame is pressed and moved.
@MainActor
final class PileGripView: NSView, NSDraggingSource {
    private static let dragStartThreshold: CGFloat = 4
    let displayID: CGDirectDisplayID
    /// Optional part of the card surface reserved for single-card actions.
    /// The remaining border area starts a drag of the whole pile.
    private let excludedRect: CGRect?
    private var mouseDownEvent: NSEvent?
    private var hoverTrackingArea: NSTrackingArea?
    private var isPointerInsideGrip = false

    init(frame: NSRect, displayID: CGDirectDisplayID, excludedRect: CGRect? = nil) {
        self.displayID = displayID
        self.excludedRect = excludedRect
        super.init(frame: frame)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            setPointerHover(false)
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func mouseEntered(with event: NSEvent) {
        updateHover(for: event)
    }

    override func mouseMoved(with event: NSEvent) {
        updateHover(for: event)
    }

    override func mouseExited(with event: NSEvent) {
        setPointerHover(false)
    }

    private func updateHover(for event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        let inside = isPileDragTarget(at: local)
        setPointerHover(inside)
        if inside, mouseDownEvent == nil {
            NSCursor.openHand.set()
        }
    }

    private func setPointerHover(_ hovered: Bool) {
        guard hovered != isPointerInsideGrip else { return }
        isPointerInsideGrip = hovered
        if hovered {
            NSCursor.openHand.set()
        } else {
            NSCursor.arrow.set()
        }
        CaptureCardStack.shared.setGripHovered(hovered, source: ObjectIdentifier(self), on: displayID)
    }

    override func resetCursorRects() {
        guard let excludedRect else {
            addCursorRect(bounds, cursor: .openHand)
            return
        }
        let region = bounds.intersection(excludedRect)
        guard !region.isEmpty else {
            addCursorRect(bounds, cursor: .openHand)
            return
        }
        addCursorRect(NSRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: region.minY - bounds.minY), cursor: .openHand)
        addCursorRect(NSRect(x: bounds.minX, y: region.maxY, width: bounds.width, height: bounds.maxY - region.maxY), cursor: .openHand)
        addCursorRect(NSRect(x: bounds.minX, y: region.minY, width: region.minX - bounds.minX, height: region.height), cursor: .openHand)
        addCursorRect(NSRect(x: region.maxX, y: region.minY, width: bounds.maxX - region.maxX, height: region.height), cursor: .openHand)
    }

    func isPileDragTarget(at point: CGPoint) -> Bool {
        bounds.contains(point) && !(excludedRect?.contains(point) ?? false)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let localPoint = convert(point, from: superview)
        return isPileDragTarget(at: localPoint) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownEvent = event
        NSCursor.closedHand.set()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownEvent else { return }
        let dx = event.locationInWindow.x - start.locationInWindow.x
        let dy = event.locationInWindow.y - start.locationInWindow.y
        guard hypot(dx, dy) >= Self.dragStartThreshold else { return }
        mouseDownEvent = nil
        setPointerHover(false)
        CaptureCardStack.shared.beginPileDrag(on: displayID, from: self, event: start)
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownEvent = nil
        if isPointerInsideGrip {
            NSCursor.openHand.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation { .copy }

    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }

    func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) {
        CaptureCardStack.shared.pileDragMoved(to: screenPoint)
    }

    func draggingSession(
        _ session: NSDraggingSession,
        endedAt screenPoint: NSPoint,
        operation: NSDragOperation
    ) {
        CaptureCardStack.shared.endPileDrag(dropped: !operation.isEmpty)
    }
}

/// Moves thrown-away captures to the Trash, so a capture deleted by mistake
/// can still be put back from Finder. A deletion makes no sound; only a
/// failed one beeps.
enum CaptureTrash {

    /// Returns false when the file is still where it was. A file that is
    /// already gone counts as moved.
    static func moveToTrash(_ url: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return true }
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            return true
        } catch {
            print("Failed to move capture to Trash: \(error)")
            return false
        }
    }

    /// The capture was kept because its file could not be moved.
    static func signalFailure() {
        NSSound.beep()
    }
}
