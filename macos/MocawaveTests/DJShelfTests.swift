import XCTest
@testable import Mocawave

/// Playlists that live in the cloud, sets put away, and lists ordered by their columns.
@MainActor
final class DJShelfTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite = ""
    private let songs = (1...4).map { URL(fileURLWithPath: "/tmp/shelf/Song \($0).wav") }

    override func setUp() async throws {
        suite = "DJShelfTests." + UUID().uuidString
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite) }

    nonisolated deinit {}

    func testAPlaylistIsNotAFileAndOutlivesTheApp() throws {
        let shelf = DJPlaylistShelf(defaults: defaults, root: nil)
        var told = 0
        shelf.onChange = { told += 1 }
        let list = try shelf.make(" Sun/set. ", [])
        XCTAssertEqual(list.lastPathComponent, "Sun set.m3u8")
        XCTAssertFalse(FileManager.default.fileExists(atPath: list.path))
        XCTAssertThrowsError(try shelf.make("sun set", []))
        XCTAssertThrowsError(try shelf.make(" . ", []))
        shelf.add([songs[0], songs[1]], to: list)
        shelf.add([songs[1], songs[2]], to: list)
        shelf.move(songs[2], to: songs[0], after: false, in: list)
        _ = shelf.remove(songs[1], from: list)
        XCTAssertEqual(told, 5)
        let again = DJPlaylistShelf(defaults: defaults, root: nil)
        XCTAssertEqual(again.playlists, [list])
        XCTAssertEqual(again.entries(list), [songs[2].path, songs[0].path])
        again.discard(list)
        XCTAssertEqual(again.playlists, [])
        XCTAssertFalse(again.owns(list))
        XCTAssertEqual(again.mine.first?.gone, true)
        XCTAssertNoThrow(try again.make("Sun set", []))
    }

    func testTheLaterVersionWinsAndMissingTracksKeepTheirPlace() throws {
        let shelf = DJPlaylistShelf(defaults: defaults, root: nil)
        let list = try shelf.make("Night", [songs[0]]), mine = try XCTUnwrap(shelf.mine.first)
        var arrivals = 0
        shelf.onArrival = { arrivals += 1 }
        var cloud = mine
        cloud.tracks = [songs[1].path]; cloud.changed -= 10
        shelf.merge([cloud])
        XCTAssertEqual(shelf.entries(list), [songs[0].path], "an older version from another Mac")
        cloud.changed = mine.changed + 10; cloud.tracks = ["cloud:abc", songs[1].path]
        shelf.merge([cloud])
        XCTAssertEqual(shelf.entries(list), ["cloud:abc", songs[1].path])
        XCTAssertTrue(shelf.waits)
        shelf.merge([cloud])
        XCTAssertEqual(arrivals, 1)
        cloud.tracks[0] = songs[3].path
        shelf.merge([cloud])
        XCTAssertEqual(shelf.entries(list), [songs[3].path, songs[1].path])
        XCTAssertFalse(shelf.waits)
        cloud.gone = true; cloud.changed += 1
        shelf.merge([cloud, DJPlaylist(name: "From the other Mac", tracks: [], changed: 1)])
        XCTAssertEqual(shelf.playlists.map(\.lastPathComponent), ["From the other Mac.m3u8"])
    }

    func testFoldersHoldPlaylistsOfAnyOriginAndNeverDeleteThem() throws {
        let shelf = DJPlaylistShelf(defaults: defaults, root: nil), file = URL(fileURLWithPath: "/tmp/shelf/From a file.m3u8")
        let a = try shelf.make("A", [songs[0]]), b = try shelf.make("B", [])
        let all: Set<URL> = [a, b, file]
        let night = try shelf.makeGroup(" New/Year ")
        XCTAssertEqual(night, "New Year")
        XCTAssertEqual(shelf.groups(of: all), ["New Year"], "an empty one is still there")
        XCTAssertThrowsError(try shelf.makeGroup("new year"))
        XCTAssertThrowsError(try shelf.makeGroup(" . "))
        shelf.put([a, file], in: night)
        let again = DJPlaylistShelf(defaults: defaults, root: nil)
        XCTAssertEqual([a, b, file].map(again.group), [night, nil, night])
        XCTAssertEqual(again.mine.first { $0.name == "A" }?.folder, night, "it goes to the cloud with the playlist")
        let beach = try again.renameGroup(night, "Beach")
        XCTAssertEqual([a, b, file].map(again.group), [beach, nil, beach])
        XCTAssertEqual(again.groups(of: all), ["Beach"])
        again.put([a, file], in: nil)
        XCTAssertEqual(again.groups(of: all), ["Beach"], "it stays when the last one leaves")
        again.put([a, b], in: beach)
        again.removeGroup(beach)
        XCTAssertEqual(again.groups(of: all), [])
        XCTAssertEqual(Set(again.playlists), [a, b])
        XCTAssertEqual(again.entries(a), [songs[0].path])
    }

    func testAPlaylistFromBeforeFoldersStillOpensAndOneFromTheCloudBringsItsFolder() throws {
        let old = try JSONDecoder().decode(DJPlaylist.self, from: Data(#"{"id":"\#(UUID().uuidString)","name":"Old","tracks":[],"changed":1}"#.utf8))
        XCTAssertNil(old.folder)
        let shelf = DJPlaylistShelf(defaults: defaults, root: nil)
        var item = DJPlaylist(name: "Cloud", tracks: [], changed: 5)
        item.folder = "Rio/27"
        shelf.merge([item, old])
        XCTAssertEqual(shelf.groups(of: Set(shelf.playlists)), ["Rio 27"])
    }

    func testFilesOfTheOldBuildsComeOnceAndStayWhereTheyAre() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), file = root.appendingPathComponent("Old.m3u8")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("#EXTM3U\n\(songs[0].path)\n\(songs[1].path)\n".utf8).write(to: file)
        let shelf = DJPlaylistShelf(defaults: defaults, root: root), list = try XCTUnwrap(shelf.playlists.first)
        XCTAssertEqual(shelf.entries(list), [songs[0].path, songs[1].path])
        shelf.discard(list)
        XCTAssertEqual(DJPlaylistShelf(defaults: defaults, root: root).playlists, [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }

    func testPlusMakesAnEmptyPlaylistAndOpensIt() throws {
        let session = DJBrowserSession(), name = "Plus " + UUID().uuidString.prefix(6)
        XCTAssertNil(session.make(.init(kind: .playlist), called: name))
        guard case .folder(let list) = session.source else { return XCTFail("The new playlist is not on screen") }
        defer { session.shelf.discard(list) }
        XCTAssertTrue(session.shelf.owns(list))
        XCTAssertEqual(session.folders[list], [])
        XCTAssertNotNil(session.make(.init(kind: .playlist), called: name))
        session.discardPlaylist(list)
        XCTAssertEqual(session.source, .all)
        XCTAssertNil(session.folders[list])
    }

    func testAnArchivedSetIsOutOfTheWayAndWhole() async throws {
        let store = DJLiveSetStore(defaults: defaults)
        try store.save(DJLiveSet.make(name: "Old", tracks: songs, durations: [:]))
        let id = try XCTUnwrap(store.sets.first?.id)
        store.edit(id) { $0.name = "Older" }
        store.archive(id, true)
        XCTAssertEqual(store.current, [])
        XCTAssertEqual(DJLiveSetStore(defaults: defaults).archived.map(\.id), [id])
        store.undo(id)
        XCTAssertEqual(store.archived.first?.name, "Old", "undo is about the set, not where it is kept")
        XCTAssertNil(store.sets.first { $0.id == store.duplicate(id) }?.archived)
        store.archive(id, false)
        XCTAssertEqual(store.current.count, 2)
        XCTAssertEqual(store.sets.first?.order.count, songs.count)
    }

    func testAChatArchivesASet() async throws {
        let session = DJBrowserSession(), desk = DJToolDesk(session: session, store: TabStore())
        let set = DJLiveSet.make(name: "Archive by chat", tracks: [songs[0]], durations: [:])
        try session.sets.save(set)
        defer { session.sets.delete(set.id) }
        _ = await desk.answer("archive_set", ["set": DJToolDesk.id(set.id)])
        let listed = await desk.answer("list_sets", [:])
        XCTAssertTrue(listed.text.components(separatedBy: "\n").contains { $0.contains("Archive by chat") && $0.hasSuffix("| archived") }, listed.text)
        _ = await desk.answer("archive_set", ["set": DJToolDesk.id(set.id), "archived": false])
        XCTAssertTrue(session.sets.current.contains { $0.id == set.id })
    }

    // MARK: Columns

    private let rows: [DJTrackSort.Row] = [
        .init(url: URL(fileURLWithPath: "/a"), title: "Alpha", artist: "Zed", genre: "House", key: "10A", seconds: 300, bpm: 124),
        .init(url: URL(fileURLWithPath: "/b"), title: "beta", artist: "amy", genre: "Deep House", key: "2B", seconds: 200, bpm: 122),
        .init(url: URL(fileURLWithPath: "/c"), title: "Gamma", artist: "Amy", genre: "House", key: "2A", seconds: 400, bpm: 120),
        .init(url: URL(fileURLWithPath: "/d"), title: "Delta", artist: nil, genre: nil, key: nil, seconds: nil, bpm: nil),
        .init(url: URL(fileURLWithPath: "/e"), title: "Echo", artist: "Bob", genre: "House", key: "1A", seconds: 100, bpm: 120)
    ]
    private func order(_ picks: (DJTrackSort.Column, Bool)...) -> String {
        var sort = DJTrackSort()
        for (column, adding) in picks { sort.pick(column, adding: adding) }
        return sort.order(rows).map(\.lastPathComponent).joined()
    }

    func testAGenreIsReadByTempoAndKeyWithoutAsking() {
        XCTAssertEqual(order(), "abcde")
        XCTAssertEqual(order((.genre, false)), "becad")
        XCTAssertEqual(order((.genre, false), (.genre, false)), "ecabd", "what has no genre stays last")
        XCTAssertEqual(order((.key, false)), "ecbad", "2 comes before 10, and minor before major")
        XCTAssertEqual(order((.title, false)), "abdec")
        XCTAssertEqual(order((.genre, false), (.genre, false), (.genre, false)), "abcde", "the third click gives the list back")
    }

    func testColumnsAddUpInTheOrderTheyWerePicked() {
        XCTAssertEqual(order((.genre, false), (.bpm, true), (.bpm, true)), "baecd", "fastest first inside each genre")
        XCTAssertEqual(order((.bpm, false), (.time, true)), "ecbad")
        var sort = DJTrackSort()
        sort.pick(.genre); sort.pick(.bpm, adding: true); sort.pick(.key, adding: true)
        XCTAssertEqual(sort.steps.map(\.column), [.genre, .bpm, .key])
        sort.pick(.bpm, adding: true); sort.pick(.bpm, adding: true)
        XCTAssertEqual(sort.steps.map(\.column), [.genre, .key])
        sort.pick(.time)
        XCTAssertEqual(sort.steps, [.init(column: .time)])
    }

    func testAnOrderIsMadeOnceForTheSameList() {
        let many = (0..<1500).map { n in DJTrackSort.Row(url: URL(fileURLWithPath: "/m/\(n)"), title: "Track \(n * 7 % 1500)", artist: "Artist \(n % 90)", genre: "Genre \(n % 12)", key: "\(n % 12 + 1)A", seconds: 200, bpm: 100 + n % 40) }
        let sorter = DJTrackSorter()
        var sort = DJTrackSort(); sort.pick(.genre)
        let start = Date()
        let first = sorter.order(many, by: sort, for: "list")
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.5)
        let again = Date()
        for _ in 0..<50 { XCTAssertEqual(sorter.order(many, by: sort, for: "list").count, first.count) }
        XCTAssertLessThan(Date().timeIntervalSince(again), 0.5)
    }
}
