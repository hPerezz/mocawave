import Combine
import SwiftUI
import XCTest
@testable import Mocawave

/// Playing must not redraw what does not move.
@MainActor
final class PlaybackClockTests: XCTestCase {
    nonisolated deinit {}

    func testNothingIsToldWhileNobodySeesAndOneCatchUpFollows() {
        var seen = true, told = 0
        let clock = PlaybackClock(seen: { seen })
        let watching = clock.objectWillChange.sink { told += 1 }
        func tick(_ time: Double) { var next = clock.reading; next.currentTime = time; clock.set(next) }
        tick(1); tick(1)
        XCTAssertEqual(told, 1)
        seen = false
        tick(2); tick(3)
        XCTAssertEqual(told, 1)
        XCTAssertEqual(clock.reading.currentTime, 3, "the time itself never stops")
        clock.catchUp()
        XCTAssertEqual(told, 1)
        seen = true
        clock.catchUp(); clock.catchUp()
        XCTAssertEqual(told, 2)
        withExtendedLifetime(watching) {}
    }

    func testTheClockDoesNotAnnounceThePlayer() {
        let player = AudioPlayerViewModel()
        var told = 0
        let watching = player.objectWillChange.sink { told += 1 }
        var next = player.clock.reading
        next.currentTime = 12
        player.clock.set(next)
        XCTAssertEqual(player.currentTime, 12)
        XCTAssertEqual(told, 0)
        withExtendedLifetime(watching) {}
    }

    func testTheSectionBeingHeard() {
        let sections = [0.1, 0.5].map { WaveformSection(start: $0, color: .red) }
        func at(_ progress: Double) -> SectionStrip { SectionStrip(sections: sections, at: progress) { _ in } }
        XCTAssertEqual([0.05, 0.1, 0.49, 0.5, 1].map { at($0).current }, [nil, 0, 0, 1, nil])
        XCTAssertTrue(at(0.2) == at(0.3))
        XCTAssertFalse(at(0.2) == at(0.6))
    }

    func testRestingStopsTheLibraryAndNotWhatWasAskedFor() async throws {
        let settings = UserDefaults(suiteName: UUID().uuidString)!
        var battery = true
        let rest = DJRest(settings: settings, onBattery: { battery })
        XCTAssertEqual(rest.reason, .battery)
        rest.goOn()
        XCTAssertNil(rest.reason)
        battery = false; rest.look()
        battery = true; rest.look()
        XCTAssertEqual(rest.reason, .battery, "the next time off the charger it rests again")
        battery = false; rest.look()
        XCTAssertNil(rest.reason)
        rest.pause()
        XCTAssertEqual(DJRest(settings: settings, onBattery: { false }).reason, .paused, "a pause stays after the app closes")
        rest.goOn()
        XCTAssertNil(rest.reason)
    }
}
