import AppKit
import HistoryKit
import SharedKit
import SwiftUI
import XCTest
@testable import Capso

@MainActor
final class HistoryItemHitAreaTests: XCTestCase {
    private final class TapProbe {
        var tappedIDs: [UUID] = []
        var cardFrames: [UUID: CGRect] = [:]
    }

    private struct CardFramePreference: PreferenceKey {
        static let defaultValue: [UUID: CGRect] = [:]
        static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
            value.merge(nextValue(), uniquingKeysWith: { _, new in new })
        }
    }

    private struct TestHistoryGrid: View {
        let entries: [HistoryEntry]
        let coordinator: HistoryCoordinator
        let probe: TapProbe

        var body: some View {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 180), spacing: 14)],
                spacing: 14
            ) {
                ForEach(entries) { entry in
                    HistoryItemView(
                        entry: entry,
                        coordinator: coordinator,
                        dragsWithSelection: true
                    )
                    .simultaneousGesture(TapGesture().onEnded {
                        probe.tappedIDs.append(entry.id)
                    })
                    .background {
                        GeometryReader { geometry in
                            Color.clear.preference(
                                key: CardFramePreference.self,
                                value: [entry.id: geometry.frame(in: .named("testGrid"))]
                            )
                        }
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 10)
            .frame(width: 820, height: 420, alignment: .top)
            .coordinateSpace(name: "testGrid")
            .onPreferenceChange(CardFramePreference.self) { probe.cardFrames = $0 }
        }
    }

    private func writePNG(width: Int, height: Int, to url: URL) throws {
        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let cgImage = try XCTUnwrap(context.makeImage())
        let rep = NSBitmapImageRep(cgImage: cgImage)
        let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try data.write(to: url)
    }

    private func makeCoordinator(specs: [(width: Int, height: Int)]) throws -> (HistoryCoordinator, [HistoryEntry]) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try HistoryStore(directory: directory)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock {
            UserDefaults.standard.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }

        let baseDate = Date()
        var inserted: [HistoryEntry] = []
        for (index, spec) in specs.enumerated() {
            let entryID = UUID()
            let entryDir = store.entriesDirectory.appendingPathComponent(entryID.uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: entryDir, withIntermediateDirectories: true)
            let thumbName = "thumbnail.png"
            let fullName = "capture.png"
            try writePNG(width: spec.width, height: spec.height, to: entryDir.appendingPathComponent(thumbName))
            try writePNG(width: spec.width, height: spec.height, to: entryDir.appendingPathComponent(fullName))

            let entry = HistoryEntry(
                id: entryID,
                createdAt: baseDate.addingTimeInterval(TimeInterval(-index * 60)),
                captureMode: .area,
                imageWidth: spec.width,
                imageHeight: spec.height,
                thumbnailFileName: thumbName,
                fullImageFileName: fullName,
                fileSize: 1024
            )
            try store.insert(entry)
            inserted.append(entry)
        }

        let coordinator = HistoryCoordinator(settings: AppSettings(defaults: defaults), store: store)
        coordinator.loadEntries()
        return (coordinator, inserted)
    }

    private func hostGrid(
        entries: [HistoryEntry],
        coordinator: HistoryCoordinator,
        probe: TapProbe
    ) -> (NSWindow, NSHostingView<TestHistoryGrid>) {
        let window = NSWindow(
            contentRect: NSRect(x: -5000, y: -5000, width: 820, height: 420),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0

        let hosting = NSHostingView(rootView: TestHistoryGrid(
            entries: entries,
            coordinator: coordinator,
            probe: probe
        ))
        hosting.frame = NSRect(x: 0, y: 0, width: 820, height: 420)
        window.contentView = hosting
        window.orderBack(nil)
        hosting.layoutSubtreeIfNeeded()
        return (window, hosting)
    }

    private func waitUntil(
        timeout: Duration = .seconds(3),
        pollInterval: Duration = .milliseconds(25),
        _ condition: @MainActor () -> Bool
    ) async throws -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now >= deadline { return false }
            try await Task.sleep(for: pollInterval)
        }
        return true
    }

    private func click(
        swiftUIPoint: CGPoint,
        in hosting: NSView,
        window: NSWindow
    ) async throws {
        let viewPoint = hosting.isFlipped
            ? swiftUIPoint
            : CGPoint(x: swiftUIPoint.x, y: hosting.bounds.maxY - swiftUIPoint.y)
        let windowPoint = hosting.convert(viewPoint, to: nil)
        let timestamp = ProcessInfo.processInfo.systemUptime

        let down = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: windowPoint,
            modifierFlags: [],
            timestamp: timestamp,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1
        ))
        let up = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: windowPoint,
            modifierFlags: [],
            timestamp: timestamp + 0.02,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 2,
            clickCount: 1,
            pressure: 0
        ))
        window.sendEvent(down)
        window.sendEvent(up)
        try await Task.sleep(for: .milliseconds(30))
    }

    func testWideAndTallThumbnailsStayWithinOwnCardBounds() async throws {
        let (coordinator, entries) = try makeCoordinator(specs: [
            (width: 400, height: 350),   // Taller than 16:10 (overflows vertically when unclipped)
            (width: 1000, height: 200),  // 5:1 panoramic (overflows horizontally across left neighbor)
        ])
        let leftEntry = entries[0]
        let rightEntry = entries[1]

        let probe = TapProbe()
        let (window, hosting) = hostGrid(entries: coordinator.entries, coordinator: coordinator, probe: probe)
        defer { window.close() }

        let laidOut = try await waitUntil {
            probe.cardFrames[leftEntry.id] != nil && probe.cardFrames[rightEntry.id] != nil
        }
        XCTAssertTrue(laidOut)

        let leftFrame = try XCTUnwrap(probe.cardFrames[leftEntry.id])
        let rightFrame = try XCTUnwrap(probe.cardFrames[rightEntry.id])
        XCTAssertLessThan(leftFrame.maxX, rightFrame.minX, "Cards should be side by side")

        // Clicking the left card must hit the left card, not the wide right card.
        probe.tappedIDs.removeAll()
        try await click(swiftUIPoint: CGPoint(x: leftFrame.midX, y: leftFrame.midY), in: hosting, window: window)
        XCTAssertEqual(probe.tappedIDs, [leftEntry.id], "Center of left card was stolen by neighbor")

        probe.tappedIDs.removeAll()
        try await click(swiftUIPoint: CGPoint(x: leftFrame.maxX - 16, y: leftFrame.midY), in: hosting, window: window)
        XCTAssertEqual(probe.tappedIDs, [leftEntry.id], "Right side of left card was stolen by neighbor")

        // Clicking empty space below the tall left card must not hit the left card.
        probe.tappedIDs.removeAll()
        try await click(swiftUIPoint: CGPoint(x: leftFrame.midX, y: leftFrame.maxY + 12), in: hosting, window: window)
        XCTAssertEqual(probe.tappedIDs, [], "Empty space below tall card should not hit the card")

        // Clicking the right card itself still hits the right card.
        probe.tappedIDs.removeAll()
        try await click(swiftUIPoint: CGPoint(x: rightFrame.midX, y: rightFrame.midY), in: hosting, window: window)
        XCTAssertEqual(probe.tappedIDs, [rightEntry.id], "Center of right card should hit the right card")

        // Clicking empty space to the right of the wide card must not hit the wide card.
        probe.tappedIDs.removeAll()
        try await click(swiftUIPoint: CGPoint(x: rightFrame.maxX + 60, y: rightFrame.midY), in: hosting, window: window)
        XCTAssertEqual(probe.tappedIDs, [], "Empty space to the right of wide card should not hit the card")
    }

    func testTallThumbnailInSecondRowDoesNotStealHitAreaFromRowAbove() async throws {
        // 820pt width with 18pt horizontal padding and 180pt min card width yields 4 columns.
        // Entry 4 lands in row 2 directly below entry 0; a very tall thumbnail would overflow upward into row 1.
        let (coordinator, entries) = try makeCoordinator(specs: [
            (width: 320, height: 200),
            (width: 320, height: 200),
            (width: 320, height: 200),
            (width: 320, height: 200),
            (width: 120, height: 600), // 1:5 very tall thumbnail in row 2, column 0
        ])
        let topEntry = entries[0]
        let bottomTallEntry = entries[4]

        let probe = TapProbe()
        let (window, hosting) = hostGrid(entries: coordinator.entries, coordinator: coordinator, probe: probe)
        defer { window.close() }

        let laidOut = try await waitUntil {
            probe.cardFrames[topEntry.id] != nil && probe.cardFrames[bottomTallEntry.id] != nil
        }
        XCTAssertTrue(laidOut)

        let topFrame = try XCTUnwrap(probe.cardFrames[topEntry.id])
        let bottomFrame = try XCTUnwrap(probe.cardFrames[bottomTallEntry.id])
        XCTAssertLessThan(topFrame.maxY, bottomFrame.minY, "Entry 4 should be on the row below entry 0")

        probe.tappedIDs.removeAll()
        try await click(swiftUIPoint: CGPoint(x: topFrame.midX, y: topFrame.midY), in: hosting, window: window)
        XCTAssertEqual(probe.tappedIDs, [topEntry.id], "Top-row card was stolen by tall card in row below")

        probe.tappedIDs.removeAll()
        try await click(swiftUIPoint: CGPoint(x: bottomFrame.midX, y: bottomFrame.midY), in: hosting, window: window)
        XCTAssertEqual(probe.tappedIDs, [bottomTallEntry.id], "Bottom-row tall card should still be clickable")
    }
}
