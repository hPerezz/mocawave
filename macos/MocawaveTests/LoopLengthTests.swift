import XCTest
@testable import Mocawave

final class LoopLengthTests: XCTestCase {
    func testAnchorPriorityAndAllLengths() {
        let grid = BeatGrid(bpm: 120, downbeat: 0)
        for bars in [4, 8, 16] {
            XCTAssertEqual(StemTimelineLoop.length(bars, grid: grid, duration: 100,
                                                  active: 12..<15, selection: 20..<24, playhead: 40),
                           12..<(12 + Double(bars * 2)))
        }
        XCTAssertEqual(StemTimelineLoop.length(4, grid: grid, duration: 100,
                                              active: nil, selection: 20..<24, playhead: 40), 20..<28)
        XCTAssertEqual(StemTimelineLoop.length(4, grid: grid, duration: 100,
                                              active: nil, selection: nil, playhead: 40), 40..<48)
    }

    func testTempoMapAndFractionalAnchor() {
        let grid = BeatGrid(bpm: 120, downbeat: 0,
                            downbeats: [0, 2, 4, 7, 10, 14, 18, 20, 22])
        XCTAssertEqual(StemTimelineLoop.length(4, grid: grid, duration: 24,
                                              active: 2..<7, selection: nil, playhead: 0), 2..<14)
        XCTAssertEqual(StemTimelineLoop.length(4, grid: grid, duration: 24,
                                              active: 1..<7, selection: nil, playhead: 0), 1..<12)
    }

    func testNearEndDoesNotMoveAnchorAndUnavailableGridDisables() {
        let grid = BeatGrid(bpm: 120, downbeat: 0)
        XCTAssertEqual(StemTimelineLoop.length(4, grid: grid, duration: 32,
                                              active: 24..<28, selection: nil, playhead: 0), 24..<32)
        XCTAssertNil(StemTimelineLoop.length(8, grid: grid, duration: 32,
                                             active: 24..<28, selection: nil, playhead: 0))
        XCTAssertNil(StemTimelineLoop.length(4, grid: nil, duration: 32,
                                             active: nil, selection: nil, playhead: 0))
    }
}
