import XCTest
@testable import Mocawave

@MainActor
final class DJDisksTests: XCTestCase {
    private var root: URL!
    private var defaults: UserDefaults!
    private var volumes: [DJDisk] = []
    private let suite = "DJDisksTests"

    nonisolated deinit {}

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString, isDirectory: true).standardizedFileURL
        for path in ["Drive/Deep/Artist A - One.mp3", "Drive/Deep/More/Artist B - Two (Original Mix).wav", "Drive/Deep/More/._hidden.mp3", "Drive/Copy/Artist A - One.wav", "Drive/Text/notes.txt", "Drive/Top song here.flac"] {
            let file = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([1, 2, 3]).write(to: file)
        }
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
        try FileManager.default.removeItem(at: root)
    }

    private var drive: String { root.appendingPathComponent("Drive").path }

    private func open() -> DJDisks {
        DJDisks(directory: root.appendingPathComponent("Index"), store: DJFolderStore(defaults: defaults, storageKey: "disks"), volumes: { [weak self] in self?.volumes ?? [] })
    }

    private func wait(_ what: @escaping () -> Bool) async throws {
        for _ in 0..<200 where !what() { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(what())
    }

    func testFoldersShowOnlyWhereThereIsMusicAndCountWhatIsInside() throws {
        let index = DJDiskIndex(root: drive, files: try DJDiskIndex.list(URL(fileURLWithPath: drive)))
        XCTAssertEqual(index.folders[drive]?.count, 4)
        XCTAssertEqual(index.folders[drive]?.folders, [drive + "/Copy", drive + "/Deep"])
        XCTAssertEqual(index.folders[drive + "/Deep"]?.count, 2)
        XCTAssertEqual(index.songs(in: drive).map(\.title), ["Top song here"])
        XCTAssertEqual(index.songs(in: drive + "/Deep").map(\.artist), ["Artist A"])
        XCTAssertEqual(index.all(under: drive).count, 3, "the MP3 and the WAV are one song")
        XCTAssertEqual(index.find("deep two").map(\.url.lastPathComponent), ["Artist B - Two (Original Mix).wav"], "folders count too")
        XCTAssertEqual(index.find(" ").count, 0)
    }

    func testTheSameSongIsKnownByNameWhateverTheFormat() {
        let tagged = Set(DJSongKey.of(path: "/Users/x/01.mp3", title: "Ação", artist: "Zé")), named = Set(DJSongKey.of(path: "/Volumes/D/Ze - Acao (Original Mix).wav", title: nil, artist: nil))
        XCTAssertFalse(tagged.isDisjoint(with: named))
        XCTAssertTrue(Set(DJSongKey.of(path: "/a/Z - Song (Dub).wav", title: nil, artist: nil)).isDisjoint(with: DJSongKey.of(path: "/a/Z - Song.wav", title: nil, artist: nil)))
        XCTAssertEqual(DJSongKey.of(path: "/a/Kick 1.wav", title: nil, artist: nil), [], "a short name says nothing")
        XCTAssertEqual([DJSongKey.place("/Volumes/Big Disk/a.mp3"), DJSongKey.place("/Users/x/a.mp3")], ["Big Disk", "Mac"])
    }

    func testADiskIsReadOnlyAfterItIsOpenedAndStaysVisibleWhenItGoes() async throws {
        volumes = [DJDisk(root: drive, name: "Drive")]
        let disks = open()
        XCTAssertEqual(disks.disks.map(\.granted), [false])
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(disks.indexes.isEmpty)
        try disks.grant(URL(fileURLWithPath: drive))
        try await wait { disks.indexes[self.drive] != nil && disks.reading.isEmpty }
        XCTAssertEqual(disks.disks.map(\.granted), [true])

        // The library has one of them in another format, and rekordbox another.
        disks.compare(library: [.init(path: "/Users/x/file.aif", title: "One", artist: "artist a")], rekordbox: [.init(path: "/Users/x/two.aif", title: "Two", artist: "Artist B")])
        try await wait { !disks.owned.isEmpty }
        let songs = disks.indexes[drive]!.songs
        XCTAssertEqual(songs.filter(disks.owns).count, 2)
        XCTAssertEqual(disks.others(songs.first { $0.title.hasPrefix("Two") }!), ["rekordbox"])
        XCTAssertEqual(disks.find("artist").map(\.title), ["Two (Original Mix)"])

        // Unplugged: another start of the app still knows what is on it.
        volumes = []
        try FileManager.default.copyItem(atPath: drive, toPath: drive + " away")
        try FileManager.default.removeItem(atPath: drive)
        let later = open()
        XCTAssertEqual(later.disks.map(\.connected), [false])
        try await wait { later.indexes[self.drive] != nil }
        XCTAssertEqual(later.indexes[drive]?.songs.count, 4)
        later.forget(later.disks[0])
        XCTAssertTrue(later.disks.isEmpty && later.indexes.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Index").path), [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: drive + " away/Deep/Artist A - One.mp3"))
    }
}
