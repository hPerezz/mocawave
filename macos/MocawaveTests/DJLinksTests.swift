import SwiftUI
import XCTest
@testable import Mocawave

/// Songs the DJ connected, the playlists made here, and the card over the list.
@MainActor
final class DJLinksTests: XCTestCase {
    private var folder: URL!
    private var place: URL?
    private let songs = (1...4).map { URL(fileURLWithPath: "/tmp/links/Song \($0).wav") }

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        place = DJPlaylistShelf.place
        DJPlaylistShelf.place = folder.appendingPathComponent("Playlists")
    }

    override func tearDown() async throws {
        DJPlaylistShelf.place = place
        try? FileManager.default.removeItem(at: folder)
    }

    nonisolated deinit {}

    func testAConnectionHasNoOrderAndHoldsForEveryFileOfTheSong() {
        let file = folder.appendingPathComponent("DJSignals.json"), copy = URL(fileURLWithPath: "/tmp/links/copy.wav")
        let signals = DJSignalQueue(file: file)
        signals.link(songs[1], songs[0])
        signals.link(songs[0], songs[1])
        signals.link(songs[0], songs[0])
        XCTAssertEqual(signals.mixes.links.count, 1)
        XCTAssertTrue(signals.mixes.linked(songs[0], songs[1]) && signals.mixes.linked(songs[1], songs[0]))
        signals.link(copy, songs[2])
        signals.copies = [copy: songs[0]]
        XCTAssertEqual(signals.mixes.partners(copy), [songs[1].path, songs[2].path])
        let again = DJSignalQueue(file: file)
        again.copies = signals.copies
        XCTAssertEqual(again.mixes.partners(songs[0]), [songs[1].path, songs[2].path])
        again.link(songs[2], songs[0], false)
        XCTAssertEqual(again.mixes.partners(songs[0]), [songs[1].path])
        XCTAssertEqual(again.book.links?.count, 1)
    }

    func testAConnectionDrawsCloserButNeverHidesAProblem() {
        let signals = DJSignalQueue(file: folder.appendingPathComponent("DJSignals.json")), (a, b) = (songs[0], songs[1])
        signals.link(a, b)
        let rubs = signals.rubs(b, a, [:], mix: nil)
        XCTAssertLessThan(rubs.reduce(0) { $0 + $1.cost }, 0)
        let steady = DJTrackMetadata(title: nil, artist: nil, duration: nil, bpm: 120, key: "8A"), fast = DJTrackMetadata(title: nil, artist: nil, duration: nil, bpm: 150, key: "2B")
        XCTAssertEqual(DJDropFit((steady, nil), after: (steady, nil), before: nil).rubbed(by: rubs).light, .yes)
        XCTAssertEqual(DJDropFit((fast, nil), after: (steady, nil), before: nil).rubbed(by: rubs).light, .no)
        // The ear decides over the hunch.
        signals.opineMix(a, b) { $0.works = false }
        XCTAssertEqual(signals.rubs(a, b, [:], mix: nil).map(\.said), [false])
        let place = DJMatch.Place(current: nil, previous: .init(url: songs[2], metadata: steady), next: nil, mixes: { signals.link(songs[2], songs[3]); return signals.mixes }())
        let ranked = DJMatch.rank([b, songs[3]].map { .init(url: $0, metadata: steady) }, for: place) { _ in nil }
        XCTAssertEqual(ranked.map(\.url), [songs[3], b])
    }

    func testSharedWordsInCommentsSuggest() {
        func track(_ name: String, _ comment: String?) -> DJSearch.Track {
            .init(url: URL(fileURLWithPath: "/music/\(name).mp3"), title: name, artist: nil, bpm: 120, comments: [comment].compactMap { $0 })
        }
        let library = [track("A", "Miami bass, muito Rio"), track("B", "cara de miami"), track("C", "muito boa para abrir"), track("D", nil)]
        let alike = DJSearch.alike([library[0]], in: library)
        XCTAssertEqual(alike.map(\.url), [library[1].url])
        XCTAssertEqual(alike.first?.shares, ["“miami”"])
    }

    func testLongTraitsMatchTheirShortFormAndSoundOrders() {
        func track(_ name: String, _ tag: String, _ sound: [Double]) -> DJSearch.Track {
            .init(url: URL(fileURLWithPath: "/music/\(name).mp3"), title: name, artist: nil, tags: [tag], bpm: 120, sound: sound)
        }
        let library = [track("A", "Rolling Tribal Percussion", [0.1, 0.9]), track("B", "Tribal Percussion", [0.9, 0.1]), track("C", "Dry Tribal Percussion", [0.1, 0.8]), track("D", "Piano", [0.1, 0.9])]
        let alike = DJSearch.alike([library[0]], in: library)
        XCTAssertEqual(alike.map(\.url.lastPathComponent), ["C.mp3", "B.mp3"])
        XCTAssertEqual(alike.first?.shares, ["Tribal Percussion"])
    }

    func testAChatConnectsFindsAndAddsToPlaylists() async throws {
        let session = DJBrowserSession(), desk = DJToolDesk(session: session, store: TabStore()), ids = songs.map(session.names.id)
        defer { session.shelf.playlists.filter { $0.lastPathComponent == "Links.m3u8" }.forEach(session.shelf.discard) }
        defer { for link in session.signals.book.links ?? [] where link.a.hasPrefix("/tmp/links") { session.signals.link(URL(fileURLWithPath: link.a), URL(fileURLWithPath: link.b), false) } }
        let done = await desk.answer("link_tracks", ["track": ids[0], "with": [ids[1]]])
        XCTAssertFalse(done.failed, done.text)
        XCTAssertTrue(session.signals.mixes.linked(songs[1], songs[0]))
        let itself = await desk.answer("link_tracks", ["track": ids[0], "with": [ids[0]]])
        XCTAssertTrue(itself.failed)
        let made = await desk.answer("add_to_playlist", ["new_name": "Links", "tracks": [ids[0]]])
        XCTAssertFalse(made.failed, made.text)
        let list = try XCTUnwrap(session.playlistURLs.first { $0.lastPathComponent == "Links.m3u8" })
        let again = await desk.answer("add_to_playlist", ["playlist": DJToolDesk.id(folder: list), "tracks": [ids[0], ids[1]]])
        XCTAssertFalse(again.failed, again.text)
        XCTAssertEqual(session.shelf.entries(list), [songs[0].path, songs[1].path])
        XCTAssertFalse(FileManager.default.fileExists(atPath: list.path))
        for wrong in [["tracks": [ids[0]]], ["playlist": "fnothing", "tracks": [ids[0]]], ["new_name": "Links", "tracks": [ids[1]]]] as [[String: Any]] {
            let refused = await desk.answer("add_to_playlist", wrong)
            XCTAssertTrue(refused.failed, refused.text)
        }
    }

    func testAddingFromTheMenuKeepsTheListOpen() throws {
        let session = DJBrowserSession()
        defer { session.sets.sets.filter { $0.name == "Links set" }.forEach { session.sets.delete($0.id) } }
        XCTAssertNotNil(session.make(.init(kind: .playlist, track: songs[0]), called: "  "))
        XCTAssertNil(session.make(.init(kind: .set, track: songs[0]), called: "Links set"))
        XCTAssertEqual(session.source, .all)
        let set = try XCTUnwrap(session.sets.sets.first { $0.name == "Links set" })
        session.add([songs[1]], toSet: set.id)
        XCTAssertEqual(session.sets.sets.first { $0.id == set.id }?.bench, [songs[1]])
        XCTAssertEqual(session.sets.sets.first { $0.id == set.id }?.order, [songs[0]])
    }

    func testTheCopyThatRunsTestsShowsNothing() {
        XCTAssertTrue(AppDelegate.hosting)
        XCTAssertEqual(NSApp.activationPolicy(), .prohibited)
        XCTAssertFalse(NSApp.windows.contains { $0.isVisible && $0.title == "Mocawave" })
    }

    func testReleaseFactsLeaveOutWhereTheFileCameFrom() {
        XCTAssertEqual(DJReleaseFacts.clean(" Innervisions "), "Innervisions")
        XCTAssertNil(DJReleaseFacts.clean("www.somewhere.com"))
        XCTAssertNil(DJReleaseFacts.clean("Sharing-DB.club"))
        XCTAssertNil(DJReleaseFacts.clean("Not On Label"))
        XCTAssertEqual(DJReleaseFacts.clean("cult.ure"), "cult.ure")
        XCTAssertNil(DJReleaseFacts.clean(" "))
        XCTAssertEqual(DJReleaseFacts.year("2018-12-07"), "2018")
        XCTAssertNil(DJReleaseFacts.year("12"))
        // The year opens the line of genres, and nothing takes its place when nobody knows it.
        var heard = DJHeard(traits: [], about: "", vocals: "none", tags: DJTagSet(), by: "astra")
        heard.tags[.genre] = ["Indie Pop"]
        XCTAssertEqual(DJTrackNotes(info: nil, heard: heard, sound: nil, year: "2023").line, "2023 · Indie Pop")
        XCTAssertEqual(DJTrackNotes(info: nil, heard: heard, sound: nil).line, "Indie Pop")
        let shop = try? JSONDecoder().decode([DJSetAgent.Shop].self, from: Data(#"[{"state":"same","year":"2015"},{"state":"same","year":""},{"state":"none"}]"#.utf8))
        XCTAssertEqual(shop?.map(\.released), ["2015", nil, nil])
    }

    func testOnlyTheRowUnderThePointerAnswers() async throws {
        let peek = DJPeek()
        let list = ScrollView { LazyVStack(spacing: 0) { ForEach(songs, id: \.self) { Color.gray.frame(height: 26).peeks($0, peek) } } }.frame(width: 300, height: 60)
        let host = NSHostingView(rootView: list), window = NSWindow(contentRect: CGRect(x: -4000, y: 0, width: 300, height: 60), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 300_000_000)
        func spots(_ view: NSView) -> [DJPeekSpot.Spot] { (view as? DJPeekSpot.Spot).map { [$0] } ?? view.subviews.flatMap(spots) }
        for (y, song) in [(50.0, songs[0]), (20.0, songs[1])] {
            let under = spots(host).filter { $0.visibleRect.contains($0.convert(CGPoint(x: 100, y: y), from: nil)) }
            XCTAssertEqual(under.map(\.url), [song])
        }
    }

    /// The row in the player stands out in any list, and no other row does.
    func testThePlayingRowStandsOut() throws {
        func edge(_ playing: Bool) throws -> CGFloat {
            let host = NSHostingView(rootView: DJBrowserTrackRow(url: songs[0], tags: [], main: nil, partners: [], vm: AudioPlayerViewModel(), metadata: nil, waveformQueue: DJWaveformQueue(),
                                                                 columns: DJColumns(width: 900), selected: false, playing: playing, peek: DJPeek(), grip: nil, play: { _ in }).frame(width: 900))
            host.frame = CGRect(x: 0, y: 0, width: 900, height: DJBrowserTrackRow.height)
            let picture = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: picture)
            return try XCTUnwrap(picture.colorAt(x: 2, y: picture.pixelsHigh / 2)).alphaComponent
        }
        XCTAssertGreaterThan(try edge(true), 0.9)
        XCTAssertLessThan(try edge(false), 0.05)
    }

    func testOnlyTheCoverAndTheTitleOpenTheCard() async throws {
        let row = DJBrowserTrackRow(url: songs[0], tags: [], main: "House", partners: [], vm: nil, metadata: nil, waveformQueue: DJWaveformQueue(),
                                    columns: DJColumns(width: 1100), selected: false, peek: DJPeek(), grip: nil, play: { _ in }).frame(width: 1100)
        let host = NSHostingView(rootView: row), window = NSWindow(contentRect: CGRect(x: -4000, y: 0, width: 1100, height: DJBrowserTrackRow.height), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 300_000_000)
        func spots(_ view: NSView) -> [DJPeekSpot.Spot] { (view as? DJPeekSpot.Spot).map { [$0] } ?? view.subviews.flatMap(spots) }
        let spot = try XCTUnwrap(spots(host).first), area = spot.convert(spot.bounds, to: nil)
        XCTAssertEqual(spots(host).count, 1)
        XCTAssertEqual(area.height, DJBrowserTrackRow.height)                      // the card opens under the whole row
        XCTAssertTrue(area.contains(CGPoint(x: 28, y: 13)))  // the cover
        XCTAssertTrue(area.contains(CGPoint(x: 52, y: 13)))  // the title
        XCTAssertLessThan(area.maxX, 300)                    // and nothing after it
    }

    func testTheCardWaitsForThePointerToRest() async throws {
        let peek = DJPeek(), row = CGRect(x: 0, y: 0, width: 10, height: 26)
        (DJPeek.rest, DJPeek.next) = (0.15, 0.02)
        defer { (DJPeek.rest, DJPeek.next) = (0.5, 0.12) }
        peek.enter(songs[0]) { row }
        peek.leave(songs[0])
        peek.enter(songs[1]) { row }
        XCTAssertNil(peek.shown)
        for _ in 0..<100 where peek.shown == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(peek.shown?.url, songs[1])
        peek.enter(songs[2]) { row }
        peek.leave(songs[1])        // the row before says so late
        for _ in 0..<100 where peek.shown?.url != songs[2] { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(peek.shown?.url, songs[2])
        peek.leave(songs[2])
        for _ in 0..<100 where peek.shown != nil { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertNil(peek.shown)
    }
}
