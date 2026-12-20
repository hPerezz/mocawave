import XCTest
@testable import Mocawave

final class StemTimelineScrollTests: XCTestCase {
    func testNativeHorizontalScrollUsesFullVisibleWidth() throws {
        var viewport = StemViewport(scale: 4, start: 0.125)
        let pages = try XCTUnwrap(StemTimelineScroll.pages(horizontal: -200, vertical: 5,
                                                           shift: false, precise: true, width: 800))
        StemTimelineScroll.pan(&viewport, pages: pages)
        XCTAssertEqual(viewport.start, 0.1875, accuracy: 0.000001)
        XCTAssertEqual(viewport.scale, 4)
    }

    func testShiftWheelAndNativeHorizontalWheelProduceSamePan() throws {
        for (horizontal, vertical, shift) in [(0.0, -3.0, true), (-3.0, 0.0, true), (-3.0, 0.0, false)] {
            let pages = try XCTUnwrap(StemTimelineScroll.pages(horizontal: CGFloat(horizontal), vertical: CGFloat(vertical),
                                                               shift: shift, precise: false, width: 600))
            XCTAssertEqual(pages, 0.05, accuracy: 0.000001)
        }
    }

    func testVerticalAndEmptyEventsAreIgnored() {
        XCTAssertNil(StemTimelineScroll.pages(horizontal: 1, vertical: 20, shift: false, precise: true, width: 800))
        XCTAssertNil(StemTimelineScroll.pages(horizontal: 0, vertical: 0, shift: true, precise: true, width: 800))
        XCTAssertNil(StemTimelineScroll.pages(horizontal: 4, vertical: 0, shift: false, precise: true, width: 0))
    }

    func testRepeatedMomentumDeltasClampAtBothEnds() {
        var viewport = StemViewport(scale: 4, start: 0.5)
        for _ in 0..<20 { StemTimelineScroll.pan(&viewport, pages: 0.15) }
        XCTAssertEqual(viewport.start, 0.75)
        for _ in 0..<40 { StemTimelineScroll.pan(&viewport, pages: -0.15) }
        XCTAssertEqual(viewport.start, 0)
        viewport = StemViewport()
        StemTimelineScroll.pan(&viewport, pages: 0.5)
        XCTAssertEqual(viewport, StemViewport())
    }
}
