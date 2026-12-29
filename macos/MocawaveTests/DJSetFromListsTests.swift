import XCTest
@testable import Mocawave

/// Sets made from playlists, and playlists sent out.
@MainActor
final class DJSetFromListsTests: XCTestCase {
    private var session: DJBrowserSession!
    private var root: URL!
    private var songs: [URL] = []

    nonisolated deinit {}

    override func setUp() async throws {
        session = DJBrowserSession()
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        songs = (1...4).map { root.appendingPathComponent("Song \($0).wav") }
        for song in songs { try Data([1]).write(to: song) }
    }

    override func tearDown() async throws {
        for set in session.sets.sets where set.name.hasPrefix("Lists") { session.sets.delete(set.id) }
        for list in session.shelf.playlists where list.lastPathComponent.hasPrefix("Lists") { session.shelf.discard(list) }
        songs.forEach { session.signals.opine($0) { $0 = DJOpinion() } }
        try FileManager.default.removeItem(at: root)
    }

    private func sources() throws -> [DJSetSource] {
        let a = try session.makePlaylist("Lists A", [songs[2], songs[0]]), b = try session.makePlaylist("Lists B", [songs[0], songs[1], songs[3]])
        return [a, b].map { DJSetSource(id: .folder($0), name: session.listName($0), tracks: session.folders[$0] ?? []) }
    }

    func testSeveralListsKeepTheirOrderAndEachSongOnce() async throws {
        let lists = try sources()
        XCTAssertEqual(lists.map(\.name), ["Lists A", "Lists B"])
        XCTAssertEqual(session.music(in: lists).tracks, [songs[2], songs[0], songs[1], songs[3]])
        let id = try await session.makeSet("Lists A", from: lists, minutes: nil), again = try await session.makeSet("Lists A", from: lists, minutes: nil)
        XCTAssertEqual(session.sets.sets.first { $0.id == id }?.order, [songs[2], songs[0], songs[1], songs[3]])
        XCTAssertEqual(session.sets.sets.first { $0.id == again }?.name, "Lists A 2")
    }

    func testAChosenLengthLosesNoTrackAndLeavesTheDislikedOnTheBench() async throws {
        session.signals.opine(songs[1]) { $0.stars = 1 }
        let id = try await session.makeSet("Lists night", from: sources(), minutes: 60), set = try XCTUnwrap(session.sets.sets.first { $0.id == id })
        XCTAssertEqual(set.minutes, 60)
        XCTAssertEqual(Set(set.order + (set.bench ?? [])), Set(songs))
        XCTAssertEqual(set.bench?.last, songs[1])
    }

    func testAShorterNightKeepsOneTempo() {
        func info(_ bpm: Int, _ key: String) -> DJTrackMetadata { DJTrackMetadata(title: nil, artist: nil, duration: 300, bpm: bpm, key: key) }
        let house = (0..<12).map { URL(fileURLWithPath: "/tmp/lists/House \($0).wav") }, odd = [100, 149, 105].map { URL(fileURLWithPath: "/tmp/lists/Odd \($0).wav") }
        let double = URL(fileURLWithPath: "/tmp/lists/Half.wav"), all = odd + house + [double]
        var metadata = Dictionary(uniqueKeysWithValues: zip(house, (0..<12).map { info(120 + $0 % 5, "8A") }))
        for (url, bpm) in zip(odd, [100, 149, 105]) { metadata[url] = info(bpm, "8A") }
        metadata[double] = info(61, "8A")
        let durations = metadata.compactMapValues(\.duration)
        XCTAssertEqual(DJSetComposer.steady(all, seconds: 1500, durations: durations, metadata: metadata), house + [double])
        XCTAssertEqual(DJSetComposer.steady(all, seconds: 9000, durations: durations, metadata: metadata), all, "everything is needed")
        // One in the wrong key and tempo gives its place to one from the bench.
        metadata[odd[1]] = info(149, "2B")
        var set = DJLiveSet.make(name: "x", tracks: [house[0], odd[1], house[1]], durations: durations, minutes: 15)
        set.bench = [house[2]]
        let better = DJSetComposer.polish(set, loved: [], durations: durations, metadata: metadata)
        XCTAssertEqual(better.order, [house[0], house[2], house[1]])
        XCTAssertEqual(better.bench, [odd[1]])
    }

    func testLengthsAreOnlyWhatTheMusicFills() {
        XCTAssertEqual(DJMakeSet.lengths(95 * 60), [30, 45, 60, 90])
        XCTAssertEqual(DJMakeSet.suggested(95 * 60, lists: 1), 0)
        XCTAssertEqual(DJMakeSet.suggested(95 * 60, lists: 2), 90)
        XCTAssertEqual(DJMakeSet.suggested(400 * 60, lists: 1), 120)
        XCTAssertEqual(DJMakeSet.suggested(0, lists: 3), 0)
        XCTAssertEqual([45, 60, 90].map(DJMakeSet.text), ["45 min", "1 h", "1 h 30 min"])
    }

    func testAPlaylistJoinsTheSharedFileAndStaysThere() async throws {
        let lists = try sources(), music = root.appendingPathComponent("Music", isDirectory: true), store = TabStore()
        guard case .folder(let a) = lists[0].id, case .folder(let b) = lists[1].id else { return XCTFail("not playlists") }
        try FileManager.default.removeItem(at: songs[3])
        let first = try await DJSetExport.run(.list(a), session: session, store: store, library: session.sets, level: false, music: music) { _ in }
        XCTAssertEqual([first.tracks, first.left], [2, 0])
        let second = try await DJSetExport.run(.list(b), session: session, store: store, library: session.sets, level: false, music: music) { _ in }
        XCTAssertEqual([second.tracks, second.left], [2, 1])
        let xml = try String(contentsOf: second.library, encoding: .utf8)
        XCTAssertTrue(xml.contains("Name=\"Lists A\"") && xml.contains("Name=\"Lists B\""), xml)
        let order = try String(contentsOf: XCTUnwrap(DJTimedSetExport.playlistFile(in: first.folder)), encoding: .utf8).split(separator: "\n").filter { !$0.hasPrefix("#") }.map(String.init)
        XCTAssertEqual(order, [songs[2].path, songs[0].path])
        // A deleted playlist leaves the file the next time.
        session.discardPlaylist(b)
        let third = try await DJSetExport.run(.list(a), session: session, store: store, library: session.sets, level: false, music: music) { _ in }
        XCTAssertFalse(try String(contentsOf: third.library, encoding: .utf8).contains("Name=\"Lists B\""))
    }

    func testAFolderOfPlaylistsGoesWholeAndKeepsItsPlaceLater() async throws {
        let lists = try sources(), music = root.appendingPathComponent("Music", isDirectory: true), store = TabStore()
        guard case .folder(let a) = lists[0].id, case .folder(let b) = lists[1].id else { return XCTFail("not playlists") }
        let empty = try session.makePlaylist("Lists empty", []), name = "Lists night"
        XCTAssertNil(session.make(.init(kind: .group, list: a), called: name))
        session.put([b, empty], in: name)
        defer { session.shelf.removeGroup(name); session.discardPlaylist(empty) }
        XCTAssertEqual(session.playlists(in: name), [a, b, empty])
        XCTAssertFalse(session.loosePlaylists.contains(a))
        let whole = try await DJSetExport.run(.group(name), session: session, store: store, library: session.sets, level: false, music: music) { _ in }
        XCTAssertEqual([whole.lists, whole.tracks, whole.left], [2, session.tracks(in: name).count, 0])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: whole.folder.path).sorted(), ["Lists A.m3u8", "Lists A.xml", "Lists B.m3u8", "Lists B.xml"])
        func tree(_ file: URL) throws -> [String] {
            try XMLDocument(contentsOf: file).nodes(forXPath: "/DJ_PLAYLISTS/PLAYLISTS//NODE[@Type='1']").compactMap { node in
                var names: [String] = [], at: XMLNode? = node
                while let element = at as? XMLElement, let name = element.attribute(forName: "Name")?.stringValue { names.insert(name, at: 0); at = element.parent }
                return names.joined(separator: "/")
            }
        }
        let paths = ["ROOT/Mocawave/Lists night/Lists A", "ROOT/Mocawave/Lists night/Lists B"]
        XCTAssertEqual(try tree(whole.library).filter { $0.contains("Lists") }, paths)
        let folder = try XMLDocument(contentsOf: whole.library).nodes(forXPath: "//NODE[@Name='Lists night']/@Count").first?.stringValue
        XCTAssertEqual(folder, "2")
        // One of them alone, later: both are still in their folder.
        let one = try await DJSetExport.run(.list(b), session: session, store: store, library: session.sets, level: false, music: music) { _ in }
        XCTAssertEqual(Set(try tree(one.library).filter { $0.contains("Lists") }), Set(paths))
        // Taken away and back again.
        session.source = .group(name)
        session.removeGroup(name)
        XCTAssertEqual(session.source, .all)
        XCTAssertTrue(session.loosePlaylists.contains(a))
        session.takeBack?()
        XCTAssertEqual(session.playlists(in: name), [a, b, empty])
    }

    func testNothingInRekordboxSharesANameInOneFolder() {
        func url(_ n: Int) -> URL { URL(fileURLWithPath: "/tmp/lists/\(n).m3u8") }
        let names = DJSetExport.names([(url(2), "Rio", nil), (url(1), "rio", "Night"), (url(3), "Rio", "Night"), (url(4), "Rio", "Rio")], sets: ["Rio"])
        XCTAssertEqual((1...4).map { names[url($0)]!.list }, ["rio", "Rio (playlist)", "Rio (playlist)", "Rio"])
        XCTAssertEqual((1...4).map { names[url($0)]!.group }, ["Night", nil, "Night", "Rio (playlists)"])
    }

    func testAChatPutsPlaylistsInAFolderAndTakesThemOut() async throws {
        let desk = DJToolDesk(session: session, store: TabStore()), ids = try sources().compactMap { source -> String? in
            if case .folder(let list) = source.id { return DJToolDesk.id(folder: list) } else { return nil }
        }
        let made = await desk.answer("organize_playlists", ["playlists": ids, "folder": "Lists chat folder"])
        XCTAssertFalse(made.failed, made.text)
        defer { session.shelf.removeGroup("Lists chat folder") }
        let group = DJToolDesk.id(group: "Lists chat folder"), listed = await desk.answer("list_playlists", [:])
        XCTAssertTrue(listed.text.contains("\(group) | Mocawave folder of playlists | Lists chat folder | 2 playlists") && listed.text.contains("Lists chat folder › Lists A"), listed.text)
        let all = await desk.answer("get_playlist", ["playlist": group])
        XCTAssertFalse(all.failed, all.text)
        let out = await desk.answer("organize_playlists", ["playlists": ids])
        XCTAssertFalse(out.failed, out.text)
        XCTAssertEqual(session.playlists(in: "Lists chat folder"), [])
        // An empty one, another name, and gone with its playlists still there.
        let empty = await desk.answer("organize_playlists", ["folder": "Lists chat empty"])
        XCTAssertFalse(empty.failed, empty.text)
        defer { ["Lists chat empty", "Lists chat new"].forEach(session.shelf.removeGroup) }
        _ = await desk.answer("organize_playlists", ["playlists": ids, "folder": DJToolDesk.id(group: "Lists chat empty")])
        session.source = .group("Lists chat empty")
        let renamed = await desk.answer("edit_playlist_folder", ["folder": "lists chat empty", "new_name": "Lists chat new"])
        XCTAssertFalse(renamed.failed, renamed.text)
        XCTAssertEqual(session.source, .group("Lists chat new"))
        XCTAssertEqual(session.playlists(in: "Lists chat new").count, 2)
        let gone = await desk.answer("edit_playlist_folder", ["folder": DJToolDesk.id(group: "Lists chat new"), "remove": true])
        XCTAssertFalse(gone.failed, gone.text)
        XCTAssertFalse(session.playlistGroups.contains { $0.name == "Lists chat new" })
        XCTAssertEqual(session.loosePlaylists.filter { ids.contains(DJToolDesk.id(folder: $0)) }.count, 2)
        for (tool, input) in [("organize_playlists", ["playlists": ["f0"], "folder": "x"]), ("organize_playlists", [:]), ("edit_playlist_folder", ["folder": "nowhere", "remove": true]),
                              ("edit_playlist_folder", ["folder": "Lists chat folder"]), ("edit_playlist_folder", ["folder": "Lists chat folder", "new_name": "y", "remove": true])] as [(String, [String: Any])] {
            let wrong = await desk.answer(tool, input)
            XCTAssertTrue(wrong.failed, tool)
        }
    }

    func testAChatTakesTracksOutOfAPlaylistAndTheyComeBackInPlace() async throws {
        let desk = DJToolDesk(session: session, store: TabStore()), lists = try sources()
        guard case .folder(let a) = lists[0].id, case .folder(let b) = lists[1].id else { return XCTFail("not playlists") }
        func id(_ url: URL) -> String { session.names.id(of: url) }
        let before = session.folders[b]
        let other = await desk.answer("remove_from_playlist", ["playlist": DJToolDesk.id(folder: a), "tracks": [id(songs[0]), id(songs[1])]])
        XCTAssertTrue(other.failed, "one of them is not there")
        XCTAssertEqual(session.folders[a], [songs[2], songs[0]])
        let out = await desk.answer("remove_from_playlist", ["playlist": DJToolDesk.id(folder: b), "tracks": [id(songs[0]), id(songs[3])]])
        XCTAssertFalse(out.failed, out.text)
        XCTAssertEqual(session.folders[b], [songs[1]])
        session.takeBack?()
        XCTAssertEqual(session.folders[b], before)
    }

    func testAChatTakesAWholePlaylistAwayAndNoOther() async throws {
        let desk = DJToolDesk(session: session, store: TabStore()), lists = try sources()
        guard case .folder(let a) = lists[0].id, case .folder(let b) = lists[1].id else { return XCTFail("not playlists") }
        let gone = await desk.answer("delete_playlist", ["playlist": DJToolDesk.id(folder: a)])
        XCTAssertFalse(gone.failed, gone.text)
        XCTAssertFalse(session.playlistURLs.contains(a))
        XCTAssertEqual(session.folders[b], [songs[0], songs[1], songs[3]])
        XCTAssertTrue(songs.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        for wrong in [DJToolDesk.id(folder: a), DJToolDesk.id(folder: root), ""] {
            let answer = await desk.answer("delete_playlist", ["playlist": wrong])
            XCTAssertTrue(answer.failed, wrong)
        }
    }

    func testAChatGathersAndThenMakesTheSet() async throws {
        let desk = DJToolDesk(session: session, store: TabStore()), ids = try sources().compactMap { source -> String? in
            if case .folder(let list) = source.id { return DJToolDesk.id(folder: list) } else { return nil }
        }
        let empty = await desk.answer("create_set", ["name": "Lists chat", "playlists": ids])
        XCTAssertFalse(empty.failed, empty.text)
        let set = try XCTUnwrap(session.sets.sets.first { $0.name == "Lists chat" })
        XCTAssertEqual(set.order, [])
        XCTAssertEqual(set.bench, [songs[2], songs[0], songs[1], songs[3]])
        let ready = await desk.answer("create_set", ["name": "Lists hour", "playlists": ids, "minutes": 60])
        XCTAssertFalse(ready.failed, ready.text)
        for (name, input) in [("create_set", ["name": "Lists x", "playlists": ["f0"]]), ("create_set", ["name": "Lists x", "playlists": ids, "playlist": ids[0]]),
                              ("create_set", ["name": "Lists x", "playlists": ids, "minutes": 5]), ("export_playlist", ["playlist": "f0"])] as [(String, [String: Any])] {
            let answer = await desk.answer(name, input)
            XCTAssertTrue(answer.failed, answer.text)
        }
    }
}
