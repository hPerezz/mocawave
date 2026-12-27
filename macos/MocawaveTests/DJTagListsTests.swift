import XCTest
@testable import Mocawave

/// Tags changed by hand and the playlists of the catalog follow each other.
@MainActor
final class DJTagListsTests: XCTestCase {
    nonisolated deinit {}

    private let mark = String(UUID().uuidString.prefix(6))
    private var folder: URL!, session: DJBrowserSession!, songs: [URL] = [], lists: [URL] = []
    private var genres: String { "Genres " + mark }

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("Tags " + mark, isDirectory: true).standardizedFileURL
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        songs = try (1...3).map { number in
            let file = folder.appendingPathComponent("\(number).wav", isDirectory: false).standardizedFileURL
            try Data("song \(number) \(mark)".utf8).write(to: file)
            return file
        }
        session = DJBrowserSession()
        session.finishScan(folder: folder, tracks: songs, playlists: [])
        // Only the first came from Organize; the second stands beside it. The third is for one night.
        lists = try ["Tech House", "Indie Dance", "Peak"].map { try session.shelf.make(mark + " · " + $0, []) }
        session.shelf.put(Array(lists.prefix(2)), in: genres)
        session.shelf.add([songs[2]], to: lists[0])
        session.organizer.place([songs[2]], in: lists[0])
        session.refreshPlaylists()
    }

    override func tearDown() async throws {
        lists.forEach { session.shelf.discard($0); session.organizer.unplace(songs, in: $0) }
        session.shelf.removeGroup(genres)
        session.signals.putBack(Dictionary(uniqueKeysWithValues: songs.map { ($0.path, nil) }))
        try? FileManager.default.removeItem(at: folder)
    }

    private func tags(_ song: URL) -> [String] { session.signals.tags(song, nil).all }

    func testATagMovesTheSongInAndOut() {
        XCTAssertEqual(session.catalogList("Indie Dance"), lists[1])
        XCTAssertNil(session.catalogList("Peak"), "a playlist of one night is not the catalog")
        session.setTags(["Indie Dance", "Peak"], true, on: [songs[0]])
        XCTAssertEqual(session.shelf.entries(lists[1]), [songs[0].path])
        XCTAssertEqual(session.shelf.entries(lists[2]), [])
        XCTAssertTrue(Set(tags(songs[0])).isSuperset(of: ["Indie Dance", "Peak"]))
        session.setTags(["Indie Dance"], false, on: [songs[0]])
        XCTAssertEqual(session.shelf.entries(lists[1]), [])
        XCTAssertFalse(tags(songs[0]).contains("Indie Dance"))
        session.takeBack?()
        XCTAssertEqual(session.shelf.entries(lists[1]), [songs[0].path], "undo brings back both")
        XCTAssertTrue(tags(songs[0]).contains("Indie Dance"))
        XCTAssertNil(session.importFeedback)
    }

    func testAPlaylistTagsWhatIsPutInIt() {
        session.setTags(["Tech House"], true, on: [songs[1]])
        session.add([songs[1]], toPlaylist: lists[1])
        XCTAssertTrue(Set(tags(songs[1])).isSuperset(of: ["Tech House", "Indie Dance"]))
        session.take([songs[1]], outOf: lists[0])
        XCTAssertFalse(tags(songs[1]).contains("Tech House"))
        session.takeBack?()
        XCTAssertTrue(tags(songs[1]).contains("Tech House"))
        XCTAssertTrue(session.shelf.entries(lists[0]).contains(songs[1].path))
        session.take([songs[1]], outOf: lists[0])
        session.take([songs[1]], outOf: lists[1])
        XCTAssertEqual(session.signals.tags(songs[1], nil).genres, ["Indie Dance"], "its only genre stays")
        XCTAssertEqual(session.organizer.placed[lists[1].path], [songs[1].path], "and it does not come back by itself")
    }

    func testAPlaylistOfOneNightSaysNothingAboutTheSong() {
        session.add([songs[0]], toPlaylist: lists[2])
        XCTAssertFalse(tags(songs[0]).contains("Peak"))
        XCTAssertEqual(session.shelf.entries(lists[2]), [songs[0].path])
    }
}
