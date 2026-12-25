import XCTest
@testable import Mocawave

/// What a chat outside the app can and cannot do.
@MainActor
final class DJToolDeskTests: XCTestCase {
    private var session: DJBrowserSession!
    private var desk: DJToolDesk!
    private let songs = (1...4).map { URL(fileURLWithPath: "/tmp/desk/Song \($0).wav") }

    override func setUp() async throws {
        session = DJBrowserSession()
        desk = DJToolDesk(session: session, store: TabStore())
    }

    override func tearDown() async throws { session.sets.sets.filter { $0.name.hasPrefix("Desk") }.forEach { session.sets.delete($0.id) } }

    private func make(_ name: String = "Desk") async -> String {
        let ids = songs.map(session.names.id)
        let answer = await desk.answer("create_set", ["name": name, "tracks": ids])
        XCTAssertFalse(answer.failed, answer.text)
        return String(answer.text.dropFirst("Made ".count).prefix(9))
    }

    func testTestsNeverReachTheRealHelper() {
        XCTAssertEqual(DJSetAgent.base.port, 9)
    }

    func testIdsAreTheSameInEveryLaunch() async {
        XCTAssertEqual(DJTrackNames().id(of: songs[0]), session.names.id(of: songs[0]))
        XCTAssertNotEqual(session.names.id(of: songs[0]), session.names.id(of: songs[1]))
        XCTAssertEqual(session.names.track(session.names.id(of: songs[1])), songs[1])
    }

    func testMakesChangesAndUndoes() async {
        let set = await make()
        let listed = await desk.answer("list_sets", [:])
        XCTAssertTrue(listed.text.contains("\(set) | Desk | 4 tracks"), listed.text)
        let taken = await desk.answer("remove_tracks", ["set": set, "tracks": [session.names.id(of: songs[1])]])
        XCTAssertFalse(taken.failed, taken.text)
        XCTAssertEqual(session.sets.sets.first { DJToolDesk.id($0.id) == set }?.order.count, 3)
        let undone = await desk.answer("undo_set", ["set": set])
        XCTAssertFalse(undone.failed, undone.text)
        XCTAssertEqual(session.sets.sets.first { DJToolDesk.id($0.id) == set }?.order, songs)
        let again = await desk.answer("undo_set", ["set": set])
        XCTAssertTrue(again.failed)
    }

    func testCopyAndRenameLeaveTheFirstAlone() async {
        let set = await make()
        let copied = await desk.answer("copy_set", ["set": set])
        let copy = String(copied.text.dropFirst("Made ".count).prefix(9))
        XCTAssertNotEqual(copy, set)
        _ = await desk.answer("rename_set", ["set": copy, "name": "Desk two"])
        XCTAssertEqual(session.sets.sets.first { DJToolDesk.id($0.id) == set }?.name, "Desk")
        XCTAssertEqual(session.sets.sets.first { DJToolDesk.id($0.id) == copy }?.name, "Desk two")
    }

    func testStarsAndCommentsAreKeptOnceForEverySong() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), copy = URL(fileURLWithPath: "/tmp/desk/copy.wav")
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        let signals = DJSignalQueue(file: file.appendingPathComponent("DJSignals.json"))
        signals.copies = [copy: songs[0]]
        signals.opine(copy) { $0.stars = 9; $0.comment = "  Sunrise \n" }
        XCTAssertEqual(signals.opinion(songs[0])?.stars, 5)
        let again = DJSignalQueue(file: file.appendingPathComponent("DJSignals.json"))
        XCTAssertEqual(again.opinion(copy)?.comment, "Sunrise")
        again.opine(copy) { $0.stars = nil; $0.comment = "" }
        XCTAssertNil(again.opinion(copy))
        // A second file of a rated song turns up later.
        signals.opine(songs[1]) { $0.stars = 2 }
        signals.copies = [songs[2]: songs[1]]
        XCTAssertEqual(signals.opinion(songs[2])?.stars, 2)
    }

    func testAChatRatesWithoutErasingWhatWasWritten() async {
        let id = session.names.id(of: songs[3])
        _ = await make()
        session.signals.opine(songs[3]) { $0.comment = "Mine" }
        let rated = await desk.answer("rate_tracks", ["tracks": [id], "stars": 4, "comment": "Works at sunset"])
        XCTAssertFalse(rated.failed, rated.text)
        XCTAssertEqual(session.signals.opinion(songs[3])?.comment, "Mine\nWorks at sunset")
        XCTAssertEqual(session.signals.opinion(songs[3])?.stars, 4)
        let wrong = await desk.answer("rate_tracks", ["tracks": [id], "stars": 6])
        XCTAssertTrue(wrong.failed)
        session.signals.opine(songs[3]) { $0 = DJOpinion() }
    }

    func testAJudgedMixDecidesEverywhereInThatOrder() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), copy = URL(fileURLWithPath: "/tmp/desk/copy.wav")
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        let signals = DJSignalQueue(file: file.appendingPathComponent("DJSignals.json")), (a, b) = (songs[0], songs[1])
        signals.opineMix(copy, b) { $0.works = true; $0.comment = " Long blend " }
        signals.copies = [copy: a]
        XCTAssertEqual(signals.mixes[a, b]?.works, true)
        XCTAssertNil(signals.mixes[b, a])
        let slow = DJTrackMetadata(title: nil, artist: nil, duration: nil, bpm: 90, key: "1A"), fast = DJTrackMetadata(title: nil, artist: nil, duration: nil, bpm: 130, key: "7B")
        func light(_ from: URL, _ to: URL) -> DJDropFit.Light {
            DJDropFit((fast, nil), after: (slow, nil), before: nil).rubbed(by: signals.rubs(from, to, [:], mix: nil)).light
        }
        XCTAssertEqual(light(a, b), .yes)
        XCTAssertEqual(light(b, a), .no)
        signals.opineMix(a, b) { $0.works = false }
        let again = DJSignalQueue(file: file.appendingPathComponent("DJSignals.json"))
        XCTAssertEqual(again.mixes[a, b], signals.mixes[a, b])
        XCTAssertEqual(again.mixes[a, b]?.comment, "Long blend")
        XCTAssertEqual(again.mixes.all.count, 1)
        // The good side of a place never hides the bad one.
        let place = DJDropFit.between((fast, nil), after: (fast, nil), again.rubs(b, a, [:], mix: nil), before: (fast, nil), again.rubs(a, b, [:], mix: nil))
        XCTAssertEqual(place.light, DJDropFit.Light.no)
        again.opineMix(a, b) { $0 = DJMixOpinion() }
        XCTAssertTrue(again.mixes.all.isEmpty)
    }

    func testAChatJudgesAMix() async {
        _ = await make()
        let ids = [songs[0], songs[1]].map(session.names.id(of:))
        let done = await desk.answer("rate_mix", ["from": ids[0], "to": ids[1], "answer": "works", "comment": "Bass swap"])
        XCTAssertFalse(done.failed, done.text)
        XCTAssertEqual(session.signals.mixes[songs[0], songs[1]]?.works, true)
        let found = await desk.answer("search_tracks", [:])
        XCTAssertTrue(found.text.contains("\(ids[0]) → \(ids[1]) works, “Bass swap”"), found.text)
        let wrong = await desk.answer("rate_mix", ["from": ids[0], "to": ids[0], "answer": "works"])
        XCTAssertTrue(wrong.failed)
        session.signals.opineMix(songs[0], songs[1]) { $0 = DJMixOpinion() }
    }

    func testRefusesWhatItCannotDo() async {
        for (name, input) in [("get_set", ["set": "s00000000"]), ("get_set", [:]), ("delete_set", ["set": "s00000000"]), ("get_playlist", ["playlist": "r-1"]),
                              ("track_details", ["track": "tnothing"]), ("create_set", ["name": " "]), ("offer_choices", [:]),
                              ("search_tracks", ["not_in_set": true]), ("rename_set", ["set": "s00000000", "name": "x"])] as [(String, [String: Any])] {
            let answer = await desk.answer(name, input)
            XCTAssertTrue(answer.failed, "\(name) should have been refused, said: \(answer.text)")
        }
    }

    func testWhatIsCopiedForAChatIsWhole() {
        XCTAssertTrue(DJSettings.request(["/usr/bin/python3", "/Users/a b/it's/connector.py"]).contains("'/usr/bin/python3' '/Users/a b/it'\\''s/connector.py'"))
    }

    func testPathsNeverNameTheAccount() {
        XCTAssertEqual(DJToolDesk.short(URL(fileURLWithPath: "/Users/somebody/Music/Mocawave/Stems/A/B.wav")), "~/Music/Mocawave/Stems/A/B.wav")
        XCTAssertEqual(DJToolDesk.short(URL(fileURLWithPath: "/Users/somebody/Desktop/B.wav")), "B.wav")
    }
}
