import XCTest
@testable import Mocawave

final class StemLoopPlannerTests: XCTestCase {
    func testSkipsPickupAndBacksUpAtEndForWholeBars() throws {
        let grid = BeatGrid(bpm: 120, downbeat: 4.5)
        for count in [4, 8, 16] {
            let planner = try XCTUnwrap(StemLoopPlanner(grid: grid, duration: 41, count: count))
            let length = Double(count * 2)
            XCTAssertEqual(planner.at(0), 0.5..<(0.5 + length))
            XCTAssertEqual(planner.at(41), (40.5 - length)..<40.5)
        }
        XCTAssertNil(StemLoopPlanner(grid: grid, duration: 8, count: 4))
        XCTAssertNil(StemLoopPlanner(grid: nil, duration: 20, count: 4))
    }

    func testPowerAcrossStemsBeatsOneTransient() throws {
        let planner = try XCTUnwrap(StemLoopPlanner(grid: BeatGrid(bpm: 120, downbeat: 0),
                                                    duration: 16, count: 4))
        XCTAssertEqual(planner.peak(envelopes: [[1, 0, 0, 0, 0.45, 0.45, 0.45, 0.45],
                                               [0, 0, 0, 0, 0.6, 0.6, 0.6, 0.6]]), 8..<16)
        XCTAssertNil(planner.peak(envelopes: [[0, 0]]))
        XCTAssertNil(planner.peak(envelopes: []))
    }

    func testTempoMapUsesAverageAndFractionalBoundaryBins() throws {
        let grid = BeatGrid(bpm: 120, downbeat: 0, downbeats: [0, 3, 6, 9, 12, 13, 14, 15, 16])
        let planner = try XCTUnwrap(StemLoopPlanner(grid: grid, duration: 16, count: 4))
        XCTAssertEqual(planner.at(6), 6..<14)
        XCTAssertEqual(planner.peak(envelopes: [[0.7, 0.7, 1]]), 12..<16)
        XCTAssertEqual(planner.peak(envelopes: [[1, 1, 1]]), 0..<12)
    }

    func testSustainedLayersBeatALouderSoloAndIgnoreNoise() throws {
        let planner = try XCTUnwrap(StemLoopPlanner(grid: BeatGrid(bpm: 120, downbeat: 0),
                                                    duration: 16, count: 4))
        let solo: [Float] = [1, 1, 1, 1, 0.63, 0.63, 0.63, 0.63]
        let layer: [Float] = [0, 0, 0, 0, 0.63, 0.63, 0.63, 0.63]
        XCTAssertEqual(planner.peak(envelopes: [solo, layer, layer]), 8..<16)
        XCTAssertEqual(planner.peak(envelopes: [solo, layer.map { $0 * 0.02 }]), 0..<8)
        XCTAssertEqual(planner.peak(envelopes: [solo, layer.map { $0 * 0.1 }]), 0..<8)
        XCTAssertNil(planner.peak(envelopes: [[.nan, -.infinity, 0]]))
    }
}
