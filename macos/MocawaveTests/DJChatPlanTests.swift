import SwiftUI
import XCTest
@testable import Mocawave

/// Stands in for the helper, which unit tests never reach.
final class FakeMoca: URLProtocol {
    nonisolated(unsafe) static var answers: [String: (status: Int, body: String)] = [:]
    nonisolated(unsafe) static var asked: [String] = []

    override class func canInit(with request: URLRequest) -> Bool { request.url?.port == DJSetAgent.base.port }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let path = request.url?.lastPathComponent ?? ""
        Self.asked.append(path)
        let answer = Self.answers[path] ?? (404, "{}")
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: answer.status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(answer.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    nonisolated deinit {}
}

/// Listening on the ChatGPT plan: what the app does when it runs out.
@MainActor
final class DJChatPlanTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private let limit = #"{"error": "plan_limit", "message": "Your ChatGPT plan reached its limit. Nothing was charged.", "until": 1900000000}"#

    override func setUp() async throws { FakeMoca.answers = [:]; FakeMoca.asked = []; URLProtocol.registerClass(FakeMoca.self) }
    override func tearDown() async throws { URLProtocol.unregisterClass(FakeMoca.self); try? FileManager.default.removeItem(at: folder) }
    nonisolated deinit {}

    private let awake = DJRest(settings: UserDefaults(suiteName: "DJChatPlanTests")!, onBattery: { false })

    private func settled(_ signals: DJSignalQueue) async throws {
        for _ in 0..<100 where signals.waiting > 0 { try await Task.sleep(nanoseconds: 20_000_000) }
    }

    func testWhatWasHeardBeforeTheLimitStaysAndTheRestCanBeAskedAgain() async throws {
        let signals = DJSignalQueue(file: folder.appendingPathComponent("DJSignals.json"), rest: awake)
        let songs = ["One", "Two"].map { URL(fileURLWithPath: "/Music/\($0).mp3") }
        let metadata = Dictionary(uniqueKeysWithValues: songs.map { ($0, DJTrackMetadata(title: $0.lastPathComponent, artist: nil, duration: 300, bpm: 120, key: nil, traits: nil)) })
        func note(_ id: String) -> String { #"{"id": "\#(id)", "about": "Calm.", "vocals": "none", "by": "astra", "traits": [], "genres": [], "moods": [], "moments": [], "sounds": []}"# }
        FakeMoca.answers["listen"] = (200, #"{"tracks": [\#(note("t1"))], "unheard": ["t2"], "sounds": {}, "problem": \#(limit)}"#)
        signals.hear(songs, metadata: metadata)
        try await settled(signals)
        XCTAssertNotNil(signals.heard[songs[0]])
        XCTAssertNil(signals.heard[songs[1]])
        let problem = try XCTUnwrap(signals.hearProblem)
        XCTAssertTrue(problem.isPlanLimit)
        XCTAssertEqual(problem.until, Date(timeIntervalSince1970: 1_900_000_000))
        // Nothing else is asked while it waits.
        signals.hear(songs, metadata: metadata)
        XCTAssertEqual(FakeMoca.asked, ["listen"])
        // The plan came back: only the missing one is asked for.
        FakeMoca.answers["listen"] = (200, #"{"tracks": [\#(note("t1"))], "unheard": [], "sounds": {}, "problem": null}"#)
        signals.retryHearing(songs, metadata: metadata)
        try await settled(signals)
        XCTAssertNil(signals.hearProblem)
        XCTAssertNotNil(signals.heard[songs[1]])
        XCTAssertEqual(FakeMoca.asked, ["listen", "listen"])
    }

    func testNothingHeardTellsWhyInTheAppsWords() async throws {
        FakeMoca.answers["listen"] = (502, limit)
        do { _ = try await DJSetAgent.listen([]); XCTFail("It should stop") } catch let problem as DJSetAgent.Problem {
            XCTAssertTrue(problem.isPlanLimit)
            XCTAssertNotNil(problem.until)
        }
        FakeMoca.answers["plan"] = (200, #"{"status": "plan_missing", "message": "To listen with your plan, install the ChatGPT app for Mac and sign in to it.", "used": null, "until": null}"#)
        let missing = try await DJSetAgent.planLeft()
        XCTAssertEqual(missing.problem?.code, "plan_missing")
        FakeMoca.answers["plan"] = (200, #"{"status": "ready", "message": null, "used": 40, "until": 1950000000}"#)
        let ready = try await DJSetAgent.planLeft()
        XCTAssertNil(ready.problem)
        // A helper from before the plan says nothing about it.
        let old = try JSONDecoder().decode(DJSetAgent.State.self, from: Data(#"{"listener": "astra", "key": true, "astra": true, "claude": true, "ears": true, "ffmpeg": true}"#.utf8))
        XCTAssertFalse(old.onPlan)
        XCTAssertNil(old.spare)
    }

    func testScriptsHaveTheirAddressWhenMocaIsInsideTheApp() {
        let text = "In Terminal: zsh scripts/setup-ears.zsh"
        XCTAssertEqual(MocaFolder.here(text, folder: nil), text)
        XCTAssertEqual(MocaFolder.here(text, folder: URL(fileURLWithPath: "/Applications/Mocawave 1.6.app/Contents/Resources/moca")),
                       "In Terminal: zsh \"/Applications/Mocawave 1.6.app/Contents/Resources/moca/scripts/setup-ears.zsh\"")
        XCTAssertTrue(MocaFolder.passes("/Volumes/Mocawave 1.6/Mocawave 1.6.app"))
        XCTAssertTrue(MocaFolder.passes("/private/var/folders/x/AppTranslocation/y/d/Mocawave 1.6.app"))
        XCTAssertFalse(MocaFolder.passes("/Applications/Mocawave 1.6.app"))
    }

    func testAnAccountNeedsAnInvitationAndOnlyAHostMakesOne() async throws {
        let cloud = DJCloudCopy()
        func state(_ host: Bool) -> String { #"{"ready": true, "email": "nina@example.com", "name": "nina", "host": \#(host), "busy": false, "done": 0, "total": 0}"# }
        FakeMoca.answers["join"] = (502, #"{"error": "bad_invite", "message": "This invitation is not valid. Ask for a new one."}"#)
        await cloud.join(email: "nina@example.com", name: "nina", password: "made up", invite: "ABCDE-23456")
        XCTAssertNil(cloud.state?.email)
        XCTAssertEqual(cloud.problem, String(localized: "This invitation is not valid. Ask for a new one."))
        FakeMoca.answers["join"] = (200, state(false))
        await cloud.join(email: "nina@example.com", name: "nina", password: "made up", invite: "ABCDE-23456")
        XCTAssertNil(cloud.problem)
        XCTAssertEqual(cloud.state?.name, "nina")
        XCTAssertEqual(cloud.state?.host, false)
        FakeMoca.answers["invite"] = (502, #"{"error": "not_host", "message": "This account cannot invite people."}"#)
        let refused = await cloud.invite()
        XCTAssertNil(refused)
        XCTAssertNotNil(cloud.problem)
        FakeMoca.answers["invite"] = (200, #"{"code": "NEWCD-34567"}"#)
        let code = await cloud.invite()
        XCTAssertEqual(code, "NEWCD-34567")
        // A helper from before the invitations.
        let old = try JSONDecoder().decode(DJSetAgent.Cloud.self, from: Data(#"{"ready": true, "email": "a@example.com", "busy": false, "done": 0, "total": 0}"#.utf8))
        XCTAssertNil(old.host)
    }

    func testOnTheBatteryOnlyWhatTheArtistAskedForIsHeard() async throws {
        var battery = true
        let rest = DJRest(settings: UserDefaults(suiteName: UUID().uuidString)!, onBattery: { battery })
        let signals = DJSignalQueue(file: folder.appendingPathComponent("DJSignals.json"), rest: rest)
        let songs = (1...6).map { URL(fileURLWithPath: "/Music/\($0).mp3") }
        let metadata = Dictionary(uniqueKeysWithValues: songs.map { ($0, DJTrackMetadata(title: $0.lastPathComponent, artist: nil, duration: 300, bpm: 120, key: nil, traits: nil)) })
        FakeMoca.answers["listen"] = (200, #"{"tracks": [], "unheard": [], "sounds": {}, "problem": null}"#)
        signals.hear(songs, metadata: metadata)
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(FakeMoca.asked, [])
        XCTAssertEqual(signals.waiting, 6)
        signals.hear([songs[3]], again: true, metadata: metadata)
        for _ in 0..<100 where signals.waiting > 5 { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(FakeMoca.asked, ["listen"])
        XCTAssertEqual(signals.waiting, 5)
        // The charger is back: the rest goes, four at a time.
        battery = false
        rest.look()
        try await settled(signals)
        XCTAssertEqual(signals.waiting, 0)
        XCTAssertEqual(FakeMoca.asked, ["listen", "listen", "listen"])
    }
}
