import AppKit
import XCTest
@testable import Mocawave

@MainActor
final class MocaWindowMotionTests: XCTestCase {
    func testTheTopEdgeStaysAndTheHeightOnlyGrows() {
        let start = NSRect(x: 40, y: 500, width: 900, height: 200), end = NSRect(x: 40, y: 20, width: 900, height: 680)
        let steps = (0...20).map { MocaWindowMotion.step(from: start, to: end, part: Double($0) / 20, now: start) }
        XCTAssertEqual(steps.first, start)
        XCTAssertEqual(steps.last, end)
        XCTAssertEqual(Set(steps.map(\.maxY)), [700])
        XCTAssertTrue(zip(steps, steps.dropFirst()).allSatisfy { $0.height <= $1.height })
        XCTAssertTrue(steps.allSatisfy { $0.height == $0.height.rounded() })
    }

    func testAWindowOutOfSightGoesStraightThere() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        var done = false
        MocaWindowMotion.shared.move(window, to: NSRect(x: 0, y: 0, width: 400, height: 300), in: 0.3) { done = true }
        XCTAssertTrue(done)
        XCTAssertEqual(window.frame.height, 300)
    }
}
