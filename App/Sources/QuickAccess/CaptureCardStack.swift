// App/Sources/QuickAccess/CaptureCardStack.swift
import AppKit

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
    func evictFromStack()
}

/// One pile for screenshot and recording cards alike: the newest sits on
/// top, and each new capture starts every card's wait over, so cards from a
/// burst of captures leave together.
@MainActor
final class CaptureCardStack {
    static let shared = CaptureCardStack()
    private static let capacity = 5

    /// Oldest first; the oldest sits at the bottom of its screen's pile.
    private var cards: [any StackedCaptureCard] = []
    /// True while the pile is locked: cards do not close by themselves or
    /// after a successful external drag.
    private(set) var isLocked = false
    private var clipboardBatch: (pasteboard: NSPasteboard, changeCount: Int)?
    private var closingConfirmedCard: ObjectIdentifier?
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
        cards.removeAll { $0 === card }
        if cards.isEmpty {
            // A card may be replaced in the same turn. Reset only if the pile
            // is still empty after queued capture work has had a chance to run.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.cards.isEmpty else { return }
                self.isLocked = false
            }
        }
        if closingConfirmedCard != ObjectIdentifier(card), let batch = clipboardBatch,
           card.clipboardItem?.pasteboard.name == batch.pasteboard.name,
           batch.changeCount == batch.pasteboard.changeCount {
            publishClipboard(batch.pasteboard, newestItemAlreadyCopied: false)
        }
        restack()
        // The frame lets go of the card's place as the pile closes up.
        updateTray(on: card.stackScreen, duration: 0.25, timing: CAMediaTimingFunction(name: .easeOut))
    }

    /// Both screenshots and recordings use the stack's order. In a mixed
    /// paste, every capture must be a file so Chromium receives every item.
    func publishClipboard(_ pasteboard: NSPasteboard, newestItemAlreadyCopied: Bool = true) {
        clipboardBatch = nil
        let items = cards.compactMap { card in
            card.clipboardItem.flatMap { item in
                item.pasteboard.name == pasteboard.name ? (card, item) : nil
            }
        }
        guard let (newestCard, newest) = items.last else { return }
        if items.count > 1, let files = try? items.map({ try $0.1.fileURL() }),
           writeFiles(files, to: pasteboard) {
            clipboardBatch = (pasteboard, pasteboard.changeCount)
            for ((card, item), file) in zip(items, files) {
                watchPaste(of: card, item: item, file: file)
            }
            return
        }

        // A lone screenshot retains the user's image clipboard format.
        if let copyImage = newest.copyImage {
            guard (items.count == 1 && newestItemAlreadyCopied) || copyImage() else { return }
            watchPaste(of: newestCard, item: newest)
        } else if let file = try? newest.fileURL() {
            guard (items.count == 1 && newestItemAlreadyCopied) || writeFiles([file], to: pasteboard) else { return }
            watchPaste(of: newestCard, item: newest, file: file)
        }
    }

    private func writeFiles(_ files: [URL], to pasteboard: NSPasteboard) -> Bool {
        pasteboard.clearContents()
        return pasteboard.writeObjects(files.map { $0 as NSURL })
    }

    private func watchPaste(
        of card: any StackedCaptureCard,
        item: CaptureCardClipboardItem,
        file: URL? = nil
    ) {
        guard item.shouldCloseAfterPaste(),
              let receipt = QuickAccessPasteReceipt(
                  pasteboard: item.pasteboard,
                  recordingURL: item.copyImage == nil ? file : nil,
                  imageFileURL: item.copyImage != nil ? file : nil
              ) else { return }
        Task { [weak self, weak card] in
            guard await receipt.waitForConfirmation(while: {
                guard let self, let card else { return false }
                return item.shouldCloseAfterPaste() && self.cards.contains { $0 === card }
            }), let self, let card else { return }
            // Another attachment from the same paste may still be uploading.
            self.closingConfirmedCard = ObjectIdentifier(card)
            defer { self.closingConfirmedCard = nil }
            item.onConfirmedPaste()
        }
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

    /// A successful drop gathers and removes unlocked cards. A cancelled
    /// drag sends the cards back to their original places.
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
        let photos = cards
            .filter { $0.stackScreen.displayID == id }
            .map { (id: ObjectIdentifier($0), rect: Self.photoRect(of: $0.stackFrame.isEmpty ? $0.frame : $0.stackFrame)) }
        guard let first = photos.first?.rect else {
            trays[id]?.close { [weak self] in self?.trays[id] = nil }
            return
        }
        let union = photos.dropFirst().reduce(first) { $0.union($1.rect) }
        // After a resolution or display change the old tray's window and
        // coordinates no longer fit the screen: start a new one.
        if let old = trays[id], old.screenFrame != screen.frame {
            old.discard()
            trays[id] = nil
        }
        let tray = trays[id] ?? CardTray(screen: screen)
        if trays[id] == nil, trayHideCount > 0 { tray.hide() }
        trays[id] = tray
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
