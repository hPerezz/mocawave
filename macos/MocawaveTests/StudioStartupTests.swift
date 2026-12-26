#if MOCA_LIVE_DEV
import XCTest
@testable import Mocawave

final class StudioStartupTests: XCTestCase {
    private actor Fixture {
        var health: AgentAPI.StudioHealth
        var launches = 0
        var probes = 0
        let succeeds: Bool
        let becomesReady: Bool

        init(_ health: AgentAPI.StudioHealth, succeeds: Bool = true, becomesReady: Bool = true) {
            self.health = health
            self.succeeds = succeeds
            self.becomesReady = becomesReady
        }

        func probe() -> AgentAPI.StudioHealth {
            probes += 1
            return health
        }

        func launch() async -> Bool {
            launches += 1
            try? await Task.sleep(nanoseconds: 20_000_000)
            if succeeds && becomesReady { health = .ready }
            return succeeds
        }
    }

    private func coordinator(_ fixture: Fixture) -> StudioStartup {
        StudioStartup(eligible: { $0.hasPrefix("/Music/") },
                      health: { await fixture.probe() }, launch: { await fixture.launch() },
                      timeout: 0.05, interval: 0.005)
    }

    func testExistingServiceAndOutsideMusicDoNotLaunch() async {
        let fixture = Fixture(.ready)
        let startup = coordinator(fixture)
        let outside = await startup.route(for: "/Other/song.wav")
        let initialProbes = await fixture.probes
        let inside = await startup.route(for: "/Music/song.wav")
        let launches = await fixture.launches
        XCTAssertEqual(outside, .legacy)
        XCTAssertEqual(initialProbes, 0)
        XCTAssertEqual(inside, .studio)
        XCTAssertEqual(launches, 0)
    }

    func testConcurrentRequestsShareLaunchEvenIfOneCallerCancels() async {
        let fixture = Fixture(.absent)
        let startup = coordinator(fixture)
        let first = Task { await startup.route(for: "/Music/a.wav") }
        let second = Task { await startup.route(for: "/Music/b.wav") }
        while await fixture.launches == 0 { await Task.yield() }
        first.cancel()
        let firstRoute = await first.value
        let secondRoute = await second.value
        let launches = await fixture.launches
        XCTAssertTrue(firstRoute == .studio || firstRoute == .unavailable)
        XCTAssertEqual(secondRoute, .studio)
        XCTAssertEqual(launches, 1)
    }

    func testOccupiedPortDoesNotLaunch() async {
        let fixture = Fixture(.occupied)
        let result = await coordinator(fixture).route(for: "/Music/song.wav")
        let launches = await fixture.launches
        XCTAssertEqual(result, .unavailable)
        XCTAssertEqual(launches, 0)
    }

    func testMissingAppAndReadinessTimeoutAreUnavailable() async {
        for fixture in [Fixture(.absent, succeeds: false), Fixture(.absent, becomesReady: false)] {
            let result = await coordinator(fixture).route(for: "/Music/song.wav")
            let launches = await fixture.launches
            XCTAssertEqual(result, .unavailable)
            XCTAssertEqual(launches, 1)
        }
    }
}
#endif
