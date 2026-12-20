#if MOCA_LIVE_DEV
import XCTest
@testable import Mocawave

final class StudioEvidenceRouteTests: XCTestCase {
    func testFourBarsWithContextAndBounds() {
        let grid = BeatGrid(bpm: 120, downbeat: 0)
        XCTAssertEqual(StudioEvidenceRoute.window(at: 20.5, duration: 100, grid: grid, bpm: 120), 0.18..<0.26)
        XCTAssertEqual(StudioEvidenceRoute.window(at: 0, duration: 100, grid: grid, bpm: 120), 0..<0.08)
        XCTAssertEqual(StudioEvidenceRoute.window(at: 100, duration: 100, grid: grid, bpm: 120), 0.92..<1)
        XCTAssertEqual(StudioEvidenceRoute.window(at: 2, duration: 3, grid: nil, bpm: 120), 0..<1)
        XCTAssertNil(StudioEvidenceRoute.window(at: .nan, duration: 100, grid: grid, bpm: 120))
        XCTAssertNil(StudioEvidenceRoute.window(at: 101, duration: 100, grid: grid, bpm: 120))
    }

    func testLastPartialBarContainsEvidenceExactlyOnBoundary() throws {
        let range = try XCTUnwrap(StudioEvidenceRoute.window(at: 100, duration: 101,
                                                              grid: BeatGrid(bpm: 120, downbeat: 0), bpm: 120))
        XCTAssertTrue(range.contains(100.0 / 101.0))
        XCTAssertEqual(range, (94.0 / 101.0)..<1)
    }

    func testTempoMapAndGuideFallback() {
        let grid = BeatGrid(bpm: 120, downbeat: 0, downbeats: [0, 3, 6, 9, 12, 13, 14, 15, 16])
        XCTAssertEqual(StudioEvidenceRoute.window(at: 7, duration: 20, grid: grid, bpm: 100), 0.15..<0.65)
        XCTAssertEqual(StudioEvidenceRoute.window(at: 12.1, duration: 100, grid: nil, bpm: 120), 0.10..<0.18)
    }

    func testLoopSecondsUsesSelectedWindowAndRequiresQuarterSecond() throws {
        let range = try XCTUnwrap(StudioEvidenceRoute.window(at: 100, duration: 101,
                                                              grid: BeatGrid(bpm: 120, downbeat: 0), bpm: 120))
        let loop = try XCTUnwrap(StudioEvidenceRoute.loopSeconds(for: range, duration: 101))
        XCTAssertEqual(loop.lowerBound, 94, accuracy: 0.000001)
        XCTAssertEqual(loop.upperBound, 101)
        XCTAssertEqual(StudioEvidenceRoute.loopSeconds(for: 0..<1, duration: 0.25), 0..<0.25)
        XCTAssertNil(StudioEvidenceRoute.loopSeconds(for: 0..<1, duration: 0.249))
        XCTAssertNil(StudioEvidenceRoute.loopSeconds(for: 0..<1, duration: .infinity))
    }

    func testRevealIncludesBothEnds() {
        var viewport = StemViewport(scale: 16, start: 0)
        let range = 0.7..<0.9
        StudioEvidenceRoute.reveal(range, viewport: &viewport)
        XCTAssertGreaterThanOrEqual(viewport.local(range.lowerBound), 0)
        XCTAssertLessThanOrEqual(viewport.local(range.upperBound), 1)
    }

    func testRestoringSameTrackRetainsIndependentEvidenceSelectionAndViewport() {
        let selection = 0.7..<0.8
        let loop = 20.0..<30.0
        let restored = PlayerTabSelection.restore(saved: selection, savedLoop: loop, sameTrack: true,
                                                  loop: loop, duration: 100)
        XCTAssertEqual(restored, selection)
        var viewport = StemViewport(scale: 4, start: 0.65)
        let savedViewport = viewport
        PlayerTabSelection.reveal(selection, viewport: &viewport)
        XCTAssertEqual(viewport, savedViewport)

        let externalLoop = 40.0..<50.0
        XCTAssertEqual(PlayerTabSelection.restore(saved: selection, savedLoop: loop, sameTrack: true,
                                                  loop: externalLoop, duration: 100), 0.4..<0.5)
        XCTAssertNil(PlayerTabSelection.restore(saved: selection, savedLoop: loop, sameTrack: false,
                                                loop: nil, duration: 100))
    }

    @MainActor func testExplicitAlbumPassageSupersedesEvenEqualLoopBoundsAndStaysOnItsTab() async throws {
        let source = URL(fileURLWithPath: "/track.wav")
        let otherSource = URL(fileURLWithPath: "/other.wav")
        let destination = PlayerTab()
        let other = PlayerTab()
        let loop = 20.0..<30.0
        destination.selection = 0.7..<0.8
        destination.selectionLoop = loop
        destination.requestAlbumDNAPassage(loop, source: source)
        let first = try XCTUnwrap(destination.albumDNAPassage)
        XCTAssertNil(other.takeAlbumDNAPassage(for: source))
        destination.requestAlbumDNAPassage(loop, source: source)
        let request = try XCTUnwrap(destination.takeAlbumDNAPassage(for: source))
        XCTAssertNotEqual(first.id, request.id)
        XCTAssertEqual(request.range, loop)
        XCTAssertEqual(request.source, source)
        XCTAssertEqual(PlayerTabSelection.restore(saved: nil, savedLoop: nil, sameTrack: false,
                                                  loop: request.range, duration: 100), 0.2..<0.3)
        XCTAssertNil(destination.takeAlbumDNAPassage(for: source))
        destination.requestAlbumDNAPassage(loop, source: source)
        XCTAssertNil(destination.takeAlbumDNAPassage(for: otherSource))
        XCTAssertNil(destination.takeAlbumDNAPassage(for: source))
    }

    @MainActor func testAlbumPassageTabCanBeReleasedFromMainUIQueue() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async {
                do {
                    let tab = PlayerTab()
                    tab.requestAlbumDNAPassage(20..<30, source: URL(fileURLWithPath: "/track.wav"))
                    XCTAssertNotNil(tab.albumDNAPassage)
                }
                continuation.resume()
            }
        }
    }

    func testRouteIdentityRejectsOtherTabSourceAndGuide() {
        let source = URL(fileURLWithPath: "/track.wav")
        let tab = UUID()
        let set = MidiSet(directory: URL(fileURLWithPath: "/studio"),
                          manifest: MidiManifest(version: 26, bpm: 120, tick0Seconds: 0,
                                                 source: .init(path: source.path, size: 1), parts: [:], files: []))
        let route = StudioEvidenceRoute(source: source, set: set, tabID: tab)
        XCTAssertTrue(route.matches(source: source, set: set, tabID: tab))
        XCTAssertFalse(route.matches(source: source, set: set, tabID: UUID()))
        XCTAssertFalse(route.matches(source: nil, set: set, tabID: tab))
        XCTAssertFalse(route.matches(source: source, set: nil, tabID: tab))
        XCTAssertNotEqual(route, StudioEvidenceRoute(source: source, set: set, tabID: tab))
    }
}
#endif
