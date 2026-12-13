import AppKit
import SwiftUI
import XCTest
@testable import Capso

@MainActor
final class GlowRingVisibilityTests: XCTestCase {
    func testGlowStopsWhenInvisibleAndResumesInANonKeyPanel() throws {
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, "Reduce Motion is enabled")
        guard let screen = NSScreen.main else { throw XCTSkip("No display") }
        let origin = NSPoint(x: screen.visibleFrame.minX + 24, y: screen.visibleFrame.minY + 28)
        let panel = NSPanel(
            contentRect: NSRect(origin: origin, size: NSSize(width: 12, height: 12)),
            styleMask: [.borderless, .nonactivatingPanel, .miniaturizable], backing: .buffered, defer: false
        )
        defer { panel.orderOut(nil) }
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.hasShadow = false
        panel.alphaValue = 0.02
        panel.level = .floating
        var frames = 0
        panel.contentView = NSHostingView(rootView: GlowTimeline { _ in
            let _ = frames += 1
            Color.clear
        })

        func expectAnimation(_ expected: Bool, line: UInt = #line) {
            let timeout = Date(timeIntervalSinceNow: 1.5)
            while panel.occlusionState.contains(.visible) != expected && Date() < timeout {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
            }
            XCTAssertEqual(panel.occlusionState.contains(.visible), expected, line: line)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
            let start = frames
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.25))
            if expected {
                XCTAssertGreaterThan(frames - start, 1, line: line)
            } else {
                XCTAssertEqual(frames, start, line: line)
            }
        }

        panel.orderBack(nil)
        expectAnimation(true)
        XCTAssertFalse(panel.isKeyWindow)
        panel.orderOut(nil)
        expectAnimation(false)
        panel.orderBack(nil)
        expectAnimation(true)
        panel.miniaturize(nil)
        expectAnimation(false)
        XCTAssertTrue(panel.isMiniaturized)
        panel.deminiaturize(nil)
        expectAnimation(true)
        let rightEdge = NSScreen.screens.map { $0.frame.maxX }.max() ?? screen.frame.maxX
        panel.setFrameOrigin(NSPoint(x: rightEdge + 100, y: origin.y))
        expectAnimation(false)
        XCTAssertTrue(panel.isVisible)
        panel.setFrameOrigin(origin)
        expectAnimation(true)
    }
}
