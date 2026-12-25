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
