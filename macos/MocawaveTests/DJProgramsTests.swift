import SQLite3
import XCTest
@testable import Mocawave

/// The libraries of Serato DJ, Traktor and Engine DJ, read from ones made here, and what goes out to them.
@MainActor
final class DJProgramsTests: XCTestCase {
    private var root: URL!
    nonisolated deinit {}

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        DJProgramChoice.shared.choose(.rekordbox)
        try FileManager.default.removeItem(at: root)
    }

    /// Names that break paths, XML and Unicode comparisons.
    private let hostile = ["Coração & Alma.mp3", "Cafe\u{301} \"Live\" <Mix>.wav", "50% off's  two spaces.aiff", "Slash: in Finder.flac", "日本語 🎧.m4a"]

    private func track(_ url: URL, _ title: String = "T", cues: [Cue] = [], hot: [DJHotCue] = [], key: String? = nil) -> DJRekordboxXML.Track {
        .init(url: url, title: title, artist: "A & B", duration: 300, cues: cues, bytes: 4096, key: key, hot: hot, bpm: 124)
    }

    private func names(_ book: DJRekordboxBook) -> [String] {
        book.rows(open: Set(book.playlists.map(\.id))).map { String(repeating: ">", count: $0.depth) + ($0.playlist.folder ? "/" : "") + $0.playlist.name }
    }

    private func list(_ name: String, _ book: DJRekordboxBook) throws -> [String] { try XCTUnwrap(book.playlists.first { $0.name == name && !$0.folder }).tracks }

    /// Every file under a folder with what is in it, to see that nothing changed.
    private func contents(_ folder: URL) throws -> [String: Data] {
        var found: [String: Data] = [:]
        for path in try FileManager.default.subpathsOfDirectory(atPath: folder.path) {
            let file = folder.appendingPathComponent(path)
            if try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true { found[path] = try Data(contentsOf: file) }
        }
        return found
    }

    // MARK: The choice

    func testTheProgramIsTheChosenOneThenRekordboxThenTheOneOnThisMac() throws {
        XCTAssertEqual(DJProgramChoice.guess(usesRekordbox: true, found: [.traktor, .serato]), .rekordbox)
        XCTAssertEqual(DJProgramChoice.guess(usesRekordbox: false, found: [.engine, .traktor]), .traktor)
        XCTAssertEqual(DJProgramChoice.guess(usesRekordbox: false, found: [.engine]), .engine)
        XCTAssertEqual(DJProgramChoice.guess(usesRekordbox: false, found: []), .rekordbox)
        let suite = "DJProgramsTests." + UUID().uuidString, defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = DJProgramChoice(defaults: defaults, usesRekordbox: false, found: [.serato])
        XCTAssertEqual(first.program, .serato)
        XCTAssertFalse(first.isChosen)
        // A guess is not kept: installing rekordbox later still counts.
        XCTAssertEqual(DJProgramChoice(defaults: defaults, usesRekordbox: true, found: [.serato]).program, .rekordbox)
        first.choose(.engine)
        let later = DJProgramChoice(defaults: defaults, usesRekordbox: true, found: [.serato])
        XCTAssertEqual(later.program, .engine)
        XCTAssertTrue(later.isChosen)
        defaults.set("gone", forKey: DJProgramChoice.key)
        XCTAssertEqual(DJProgramChoice(defaults: defaults, usesRekordbox: false, found: [.traktor]).program, .traktor)
    }

    func testChangingTheProgramKeepsEachLibraryApart() async throws {
        func book(_ name: String) -> DJRekordboxBook { .init(playlists: [.init(id: name, parent: nil, name: name, folder: false, smart: false, tracks: ["/x"])], tracks: [:]) }
        try JSONEncoder().encode(book("old")).write(to: root.appendingPathComponent("DJRekordbox.json"))
        let library = DJRekordboxLibrary(directory: root)
        XCTAssertEqual(library.book?.playlists.first?.name, "old")
        // A slow reading of one program must not land in the next.
        library.use(file: DJProgram.serato.bookFile) { try await Task.sleep(nanoseconds: 300_000_000); return book("serato") }
        XCTAssertNil(library.book)
        library.refresh()
        library.use(file: DJProgram.engine.bookFile) { book("engine") }
        library.refresh()
        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertEqual(library.book?.playlists.first?.name, "engine")
        XCTAssertFalse(library.reading)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(DJProgram.serato.bookFile).path))
        library.use(file: DJProgram.rekordbox.bookFile) { throw DJProgramProblem.noFolder }
        XCTAssertEqual(library.book?.playlists.first?.name, "old", "rekordbox comes back as it was")
        library.refresh()
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(library.problem, DJProgramProblem.noFolder.errorDescription)
        XCTAssertEqual(library.book?.playlists.first?.name, "old")
    }

    // MARK: Traktor

    func testTraktorPathsGoThereAndBack() {
        let paths = hostile.map { "/Users/dj/Music/" + $0 } + ["/Volumes/USB & Co/Sets/One.mp3", "/One.mp3", "/Volumes/USB/One.mp3"]
        for path in paths {
            let at = DJTraktorNML.place(path, startDisk: "Macintosh HD")
            XCTAssertEqual(DJTraktorNML.path(at.disk + at.folder + at.file, startDisk: "Macintosh HD"), path)
        }
        let at = DJTraktorNML.place("/Volumes/USB/Sets/A: b.mp3", startDisk: "Macintosh HD")
        XCTAssertEqual([at.disk, at.folder, at.file], ["USB", "/:Sets/:", "A// b.mp3"])
        XCTAssertNil(DJTraktorNML.path("nothing", startDisk: "Macintosh HD"))
    }

    func testATraktorCollectionComesInWithItsFolders() throws {
        func entry(_ disk: String, _ file: String, _ inside: String) -> String { "<ENTRY TITLE=\"Title &amp; more\" ARTIST=\"X\"><LOCATION DIR=\"/:Users/:dj/:\" FILE=\"\(file)\" VOLUME=\"\(disk)\" VOLUMEID=\"\(disk)\"></LOCATION>\(inside)</ENTRY>" }
        func key(_ value: String) -> String { "<ENTRY><PRIMARYKEY TYPE=\"TRACK\" KEY=\"\(value)\"></PRIMARYKEY></ENTRY>" }
        let nml = """
        <?xml version="1.0" encoding="UTF-8" standalone="no" ?>
        <NML VERSION="20"><HEAD COMPANY="x" PROGRAM="Traktor Pro 4"></HEAD><COLLECTION ENTRIES="2">
        \(entry("Mac", "A &amp; B.mp3", "<INFO KEY=\"8d\" PLAYTIME=\"301\" PLAYTIME_FLOAT=\"300.5\"></INFO><TEMPO BPM=\"123.996\"></TEMPO><MUSICAL_KEY VALUE=\"21\"></MUSICAL_KEY><CUE_V2 NAME=\"grid\" TYPE=\"4\" START=\"50.5\" HOTCUE=\"-1\"><GRID BPM=\"124\"></GRID></CUE_V2><CUE_V2 NAME=\"Drop\" TYPE=\"0\" START=\"61000.25\" HOTCUE=\"2\"></CUE_V2>"))
        \(entry("USB", "C.mp3", "<INFO KEY=\"Am\" PLAYTIME=\"200\"></INFO>"))
        </COLLECTION><PLAYLISTS><NODE TYPE="FOLDER" NAME="$ROOT"><SUBNODES COUNT="4">
        <NODE TYPE="PLAYLIST" NAME="_RECORDINGS"><PLAYLIST ENTRIES="1" TYPE="LIST" UUID="1">\(key("Mac/:Users/:dj/:A &amp; B.mp3"))</PLAYLIST></NODE>
        <NODE TYPE="FOLDER" NAME="Night"><SUBNODES COUNT="2">
        <NODE TYPE="PLAYLIST" NAME="Peak"><PLAYLIST ENTRIES="3" TYPE="LIST" UUID="2">\(key("USB/:Users/:dj/:C.mp3"))\(key("Mac/:Users/:dj/:A &amp; B.mp3"))\(key("Mac/:Gone/:D.mp3"))</PLAYLIST></NODE>
        <NODE TYPE="SMARTLIST" NAME="Smart"><SMARTLIST UUID="3"><SEARCH_EXPRESSION VERSION="1" QUERY="x"></SEARCH_EXPRESSION></SMARTLIST></NODE>
        </SUBNODES></NODE>
        <NODE TYPE="PLAYLIST" NAME="Peak"><PLAYLIST ENTRIES="1" TYPE="LIST" UUID="4">\(key("USB/:Users/:dj/:C.mp3"))</PLAYLIST></NODE>
        <NODE TYPE="PLAYLIST" NAME="Empty"><PLAYLIST ENTRIES="0" TYPE="LIST" UUID="5"></PLAYLIST></NODE>
        </SUBNODES></NODE></PLAYLISTS></NML>
        """
        let folder = root.appendingPathComponent("Native Instruments")
        for (version, text) in [("Traktor 3.11.1", "<NML></NML>"), ("Traktor 4.4.1", nml)] {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(version), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: folder.appendingPathComponent(version + "/collection.nml"))
        }
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1000)], ofItemAtPath: folder.appendingPathComponent("Traktor 3.11.1/collection.nml").path)
        let file = try XCTUnwrap(DJTraktorNML.collection(in: folder))
        XCTAssertEqual(file.deletingLastPathComponent().lastPathComponent, "Traktor 4.4.1")
        XCTAssertNotNil(DJTraktorNML.collection(in: folder.appendingPathComponent("Traktor 3.11.1")))
        XCTAssertNil(DJTraktorNML.collection(in: root.appendingPathComponent("nowhere")))

        let read = try DJTraktorNML.read(file), book = read.book(startDisk: "Mac") { !$0.contains("Gone") }
        XCTAssertEqual(names(book), ["/Night", ">Peak", "Peak"])
        XCTAssertEqual(Set(book.playlists.map(\.id)).count, book.playlists.count)
        XCTAssertEqual(book.playlists.first { $0.name == "Peak" }?.tracks, ["/Volumes/USB/Users/dj/C.mp3", "/Users/dj/A & B.mp3", "/Gone/D.mp3"])
        let known = try XCTUnwrap(book.tracks["/Users/dj/A & B.mp3"])
        XCTAssertEqual([known.title, known.artist, known.key], ["Title & more", "X", "Am"], "the key Traktor heard wins")
        XCTAssertEqual(known.seconds, 300.5)
        XCTAssertEqual(known.bpm, 124)
        XCTAssertEqual(book.tracks["/Gone/D.mp3"]?.exists, false)
        XCTAssertEqual(read.entries[0].cues, [.init(name: "grid", type: 4, time: 0.0505, pad: -1), .init(name: "Drop", type: 0, time: 61.00025, pad: 2)])
        XCTAssertThrowsError(try DJTraktorNML.read(Data("<plist></plist>".utf8)))
        XCTAssertThrowsError(try DJTraktorNML.read(Data(nml.utf8.prefix(900))))
    }

    func testWhatGoesToTraktorReadsBackTheSame() throws {
        let songs = hostile.map { root.appendingPathComponent($0) }
        let hot = [DJHotCue(code: .enter, time: 1.5, label: "IN"), DJHotCue(code: .leave, time: 240.25, label: nil), DJHotCue(code: .kick, time: 900, label: nil)]
        let cues = [Cue(kind: .drop, time: 60, confidence: 0.9), Cue(kind: .cue, time: 1.5, confidence: 1, label: "IN"), Cue(kind: .cue, time: 30.125, confidence: 1, label: "Mine \"&\"")]
        var tracks = songs.map { track($0, $0.lastPathComponent, key: "8A") }
        tracks[0] = track(songs[0], "One\u{1} & <two>", cues: cues, hot: hot, key: "F#m")
        let data = try DJTraktorNML.write(name: "Peak & \"time\"", tracks: tracks + [tracks[0]], startDisk: "Mac") { _ in 0 }
        let back = try DJTraktorNML.read(data), book = back.book(startDisk: "Mac") { _ in true }
        XCTAssertEqual(names(book), ["Peak & \"time\""])
        XCTAssertEqual(book.playlists[0].tracks, (songs + [songs[0]]).map(\.path), "the order, with a song twice")
        XCTAssertEqual(back.entries.count, songs.count, "each song once in the collection")
        XCTAssertEqual(back.entries[0].title, "One & <two>")
        XCTAssertEqual(back.entries.map(\.key), ["F#m", "Am", "Am", "Am", "Am"])
        XCTAssertEqual(back.entries[0].cues, [.init(name: "IN", type: 0, time: 1.5, pad: 0), .init(name: "OUT", type: 0, time: 240.25, pad: 7),
                                              .init(name: "Mine \"&\"", type: 0, time: 30.125, pad: -1), .init(name: DJRekordboxXML.kindLabel(.drop), type: 0, time: 60, pad: -1)])
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("<TEMPO"), "Traktor finds tempo and grid by itself")
    }

    func testTraktorCountsTheFrameThatRekordboxSkips() {
        func frame(_ word: String, encoder: String, sum: [UInt8]) -> [UInt8] {
            var frame = [UInt8](repeating: 0, count: 400)
            frame.replaceSubrange(0..<4, with: [0xFF, 0xFB, 0x90, 0x00])
            frame.replaceSubrange(36..<40, with: Array(word.utf8))
            frame[43] = 0x0F
            let at = 44 + 4 + 4 + 100 + 4
            frame.replaceSubrange(at..<(at + encoder.utf8.count), with: Array(encoder.utf8))
            frame.replaceSubrange((at + 34)..<(at + 36), with: sum)
            return frame
        }
        let late = 1152.0 / 44_100
        for (word, encoder, sum, extra) in [("Info", "Lavc", [UInt8(0), 0], late), ("Xing", "", [0, 0], late), ("Info", "Lavc", [1, 2], 0), ("Info", "LAME", [1, 2], 0)] {
            let head = frame(word, encoder: encoder, sum: sum)
            XCTAssertEqual(DJTraktorClock.offset(frame: head) - DJRekordboxClock.offset(frame: head), extra, accuracy: 1e-9, "\(word) \(encoder) \(sum)")
        }
        let plain = [0xFF, 0xFB, 0x90, 0x00] + [UInt8](repeating: 0, count: 396)
        XCTAssertEqual(DJTraktorClock.offset(frame: plain), DJRekordboxClock.offset(frame: plain))
        XCTAssertEqual(DJTraktorClock.offset(root.appendingPathComponent("none.mp3")), 0)
    }

    // MARK: Serato

    private func seratoText(_ text: String) -> Data { text.data(using: .utf16BigEndian)! }

    private func seratoLibrary(_ music: URL, crates: [String: [String]], songs: [[String: String]] = [], order: [String] = []) throws {
        let home = DJSeratoCrates.folder(in: music), subcrates = home.appendingPathComponent("Subcrates")
        try FileManager.default.createDirectory(at: subcrates, withIntermediateDirectories: true)
        var database = DJSeratoCrates.field("vrsn", seratoText("2.0/Serato Scratch LIVE Database"))
        for song in songs { database += DJSeratoCrates.field("otrk", DJSeratoCrates.field("bmis", Data([0])) + song.sorted { $0.key < $1.key }.reduce(Data()) { $0 + DJSeratoCrates.field($1.key, seratoText($1.value)) }) }
        try database.write(to: DJSeratoCrates.library(in: music))
        for (name, paths) in crates { try DJSeratoCrates.crate(paths).write(to: subcrates.appendingPathComponent(name + ".crate")) }
        if !order.isEmpty { try seratoText((["[begin record]"] + order.map { "[crate]" + $0 } + ["[end record]"]).joined(separator: "\n")).write(to: home.appendingPathComponent("neworder.pref")) }
    }

    func testSeratoCratesComeInWithTheirOrderAndTheirDisks() throws {
        let music = root.appendingPathComponent("Music"), disk = root.appendingPathComponent("USB")
        // The name of a file in the database and in the crate can be written in two ways.
        try seratoLibrary(music, crates: ["Night": ["Users/dj/B.mp3", "Users/dj/Cafe\u{301}.mp3"], "Night%%Late": ["Users/dj/B.mp3"], "Zebra": ["Users/dj/Gone.mp3"], "Alone%%Inside": ["Users/dj/B.mp3"], "Empty": []],
                          songs: [["pfil": "Users/dj/Café.mp3", "tsng": "Café", "tart": "X & Y", "tbpm": "123.98", "tkey": "Am", "tlen": "05:32.22"]], order: ["Zebra", "Night", "Night%%Late"])
        try seratoLibrary(disk, crates: ["Night": ["Sets/C.mp3"]])
        let book = try DJSeratoCrates.read([.init(folder: DJSeratoCrates.folder(in: music), root: ""), .init(folder: DJSeratoCrates.folder(in: disk), root: "/Volumes/USB"),
                                            .init(folder: root.appendingPathComponent("none"), root: "/Volumes/None")]) { !$0.contains("Gone") }
        XCTAssertEqual(names(book), ["Zebra", "/Night", ">Night", ">Late", "/Alone", ">Inside"])
        XCTAssertEqual(try list("Night", book), ["/Users/dj/B.mp3", "/Users/dj/Café.mp3", "/Volumes/USB/Sets/C.mp3"])
        let known = try XCTUnwrap(book.tracks["/Users/dj/Café.mp3"])
        XCTAssertEqual([known.title, known.artist, known.key], ["Café", "X & Y", "Am"])
        XCTAssertEqual(known.bpm, 124)
        XCTAssertEqual(try XCTUnwrap(known.seconds), 332.22, accuracy: 0.001)
        XCTAssertEqual(book.tracks["/Users/dj/Gone.mp3"]?.exists, false)
        XCTAssertThrowsError(try DJSeratoCrates.read([.init(folder: root.appendingPathComponent("none"), root: "")])) { XCTAssertEqual($0 as? DJProgramProblem, .noLibrary(.serato)) }
        // A file cut short, or full of nonsense, never goes past its end.
        let whole = DJSeratoCrates.crate(["Users/dj/B.mp3", "Users/dj/C.mp3"])
        XCTAssertEqual(DJSeratoCrates.paths(whole.prefix(whole.count - 3)), ["Users/dj/B.mp3"])
        XCTAssertEqual(DJSeratoCrates.paths(Data([0x6F, 0x74, 0x72, 0x6B, 0xFF, 0xFF, 0xFF, 0xFF, 1])), [])
    }

    func testNewSeratoCratesNeverTouchWhatIsThere() throws {
        let music = root.appendingPathComponent("Music"), songs = hostile.map { root.appendingPathComponent($0) }
        XCTAssertThrowsError(try DJSeratoCrates.add([("Peak", nil, songs)], music: music, running: false)) { XCTAssertTrue(($0 as? LocalizedError)?.errorDescription?.contains("Serato DJ") == true) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: music.path), "no library is made for Serato")
        try seratoLibrary(music, crates: ["Night": ["a.mp3"], "mocawave%%PEAK": ["old.mp3"], "Mocawave%%Late%%Inside": ["old.mp3"]], order: ["Night"])
        let before = try contents(music)
        XCTAssertThrowsError(try DJSeratoCrates.add([("Peak", nil, songs)], music: music, running: true))
        XCTAssertThrowsError(try DJSeratoCrates.add([("Peak", nil, [URL(fileURLWithPath: "/Volumes/USB/a.mp3")])], music: music, running: false))
        XCTAssertEqual(try contents(music), before)

        let long = String(repeating: "ção", count: 60)
        let added = try DJSeratoCrates.add([("Peak", nil, songs + [URL(fileURLWithPath: "/Volumes/USB/a.mp3")]), ("Late", nil, [songs[1]]), ("A%%B/C:D", nil, [songs[0]]), (long, "Fri%%day", [songs[2]]), ("../..", "Fri%%day", [songs[3]])], music: music, running: false)
        XCTAssertEqual(Array(added.names.prefix(3)), ["Peak (2)", "Late (2)", "A%B-C-D"])
        XCTAssertEqual([added.tracks, added.away], [songs.count + 4, 1])
        let after = try contents(music)
        for (path, data) in before { XCTAssertEqual(after[path], data, path) }
        for path in after.keys { XCTAssertLessThanOrEqual((path as NSString).lastPathComponent.utf8.count, 255) }
        XCTAssertEqual(after.count - before.count, 7, "five crates, Mocawave and the folder")
        // Again: everything new gets its own name.
        XCTAssertEqual(try DJSeratoCrates.add([("Peak", nil, songs)], music: music, running: false).names, ["Peak (3)"])

        let book = try DJSeratoCrates.read([.init(folder: DJSeratoCrates.folder(in: music), root: "")])
        XCTAssertEqual(try list("Peak (2)", book), songs.map(\.path))
        XCTAssertTrue(names(book).contains(">/Fri%day"))
    }

    // MARK: Engine

    private func engine(_ place: URL, uuid: String, wal: Bool = false, _ rows: String) throws {
        let file = DJEngineLibrary.database(in: place)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        var database: OpaquePointer?
        XCTAssertEqual(sqlite3_open(file.path, &database), SQLITE_OK)
        defer { sqlite3_close(database) }
        let query = (wal ? "PRAGMA journal_mode=WAL;" : "") + """
        CREATE TABLE Information (id INTEGER, uuid TEXT); INSERT INTO Information VALUES (1, '\(uuid)');
        CREATE TABLE Track (id INTEGER PRIMARY KEY, path TEXT, title TEXT, artist TEXT, length INTEGER, bpm INTEGER, bpmAnalyzed REAL, key INTEGER);
        CREATE TABLE Playlist (id INTEGER PRIMARY KEY, title TEXT, parentListId INTEGER, nextListId INTEGER);
        CREATE TABLE PlaylistEntity (id INTEGER PRIMARY KEY, listId INTEGER, trackId INTEGER, databaseUuid TEXT, nextEntityId INTEGER);
        """ + rows
        XCTAssertEqual(sqlite3_exec(database, query, nil, nil, nil), SQLITE_OK, String(cString: sqlite3_errmsg(database)))
    }

    func testEnginePlaylistsComeInByTheirChain() throws {
        let home = root.appendingPathComponent("Home"), music = home.appendingPathComponent("Music"), drive = root.appendingPathComponent("Drive")
        try engine(music, uuid: "mac", """
        INSERT INTO Track VALUES (1, '../../Songs/Coração & Alma.mp3', 'One', 'X', 301, 120, 123.98, 1), (2, '../Two.mp3', NULL, '', 0, 126, NULL, NULL), (3, '/Volumes/X/Three.mp3', 'Three', 'Z', 200, NULL, NULL, 23);
        INSERT INTO Playlist VALUES (1, 'Last', 0, 0), (2, 'First', 0, 3), (3, 'Night', 0, 5), (4, 'Inside', 3, 0), (5, 'On the drive', 0, 1), (6, 'Empty', 3, 4);
        INSERT INTO PlaylistEntity VALUES (1, 2, 1, 'mac', 0), (2, 2, 2, 'mac', 3), (3, 2, 3, 'mac', 1), (4, 3, 1, 'mac', 0), (5, 4, 2, 'mac', 0), (6, 1, 3, 'mac', 0), (7, 5, 1, 'usb', 8), (8, 5, 2, 'usb', 0);
        """)
        try engine(drive, uuid: "usb", "INSERT INTO Track VALUES (1, '../Music/D1.mp3', 'D1', 'D', 100, NULL, 128, 0);")
        let before = try contents(root)
        var book = try DJEngineLibrary.read(music: music) { !$0.hasSuffix("Two.mp3") }
        XCTAssertEqual(names(book), ["First", "/Night", ">Night", ">Inside", "Last"])
        let one = home.path + "/Songs/Coração & Alma.mp3", two = music.path + "/Two.mp3"
        XCTAssertEqual(try list("First", book), [two, "/Volumes/X/Three.mp3", one])
        XCTAssertEqual(try list("On the drive", book), [], "songs of another library are never taken for ours")
        XCTAssertEqual(book.away, 1)
        XCTAssertEqual(book.tracks[one], .init(path: one, title: "One", artist: "X", seconds: 301, bpm: 124, key: "Am", exists: true))
        XCTAssertEqual(book.tracks[two], .init(path: two, title: nil, artist: nil, seconds: nil, bpm: 126, key: nil, exists: false))
        XCTAssertEqual(book.tracks["/Volumes/X/Three.mp3"]?.key, "Dm")
        // With the drive here, its songs come from its own library, and one it does not know stays out.
        book = try DJEngineLibrary.read(music: music, drives: [drive.path, root.path])
        XCTAssertEqual(try list("On the drive", book), [drive.path + "/Music/D1.mp3"])
        XCTAssertNil(book.away)
        XCTAssertEqual(try contents(root), before, "nothing is left next to the library")
        XCTAssertThrowsError(try DJEngineLibrary.read(music: root)) { XCTAssertEqual($0 as? DJProgramProblem, .noLibrary(.engine)) }
        try Data("not a database at all".utf8).write(to: DJEngineLibrary.database(in: music))
        XCTAssertThrowsError(try DJEngineLibrary.read(music: music)) { XCTAssertEqual($0 as? DJProgramProblem, .unreadable(.engine)) }
    }

    func testWhatEngineHasNotMergedYetIsReadToo() throws {
        let music = root.appendingPathComponent("Music")
        try engine(music, uuid: "mac", wal: true, "INSERT INTO Track VALUES (1, '../One.mp3', 'One', 'X', 1, 1, 1, 1);")
        var open: OpaquePointer?
        XCTAssertEqual(sqlite3_open(DJEngineLibrary.database(in: music).path, &open), SQLITE_OK)
        defer { sqlite3_close(open) }
        XCTAssertEqual(sqlite3_exec(open, "INSERT INTO Playlist VALUES (1, 'New', 0, 0); INSERT INTO PlaylistEntity VALUES (1, 1, 1, 'mac', 0);", nil, nil, nil), SQLITE_OK)
        XCTAssertTrue(FileManager.default.fileExists(atPath: DJEngineLibrary.database(in: music).path + "-wal"))
        XCTAssertEqual(names(try DJEngineLibrary.read(music: music)), ["New"])
    }

    func testABrokenChainLosesNoRow() {
        struct Row: Equatable { let id, next: Int }
        func order(_ rows: [Row]) -> [Int] { DJEngineLibrary.chain(rows, id: \.id, next: \.next).map(\.id) }
        XCTAssertEqual(order([.init(id: 1, next: 0), .init(id: 2, next: 1), .init(id: 3, next: 2)]), [3, 2, 1])
        XCTAssertEqual(order([.init(id: 1, next: 2), .init(id: 2, next: 1)]).sorted(), [1, 2])
        XCTAssertEqual(order([.init(id: 1, next: 9), .init(id: 2, next: 1), .init(id: 3, next: 1)]), [2, 1, 3])
        XCTAssertEqual((0..<24).compactMap { DJEngineLibrary.key($0)?.shortName }.prefix(5), ["C", "Am", "G", "Em", "D"])
        XCTAssertEqual(DJEngineLibrary.key(12)?.shortName, "F#")
        XCTAssertNil(DJEngineLibrary.key(24))
        XCTAssertEqual((0..<24).map { DJTraktorNML.key($0).map(DJTraktorNML.value) }, Array(0..<24))
    }

    // MARK: Going out

    /// From the library of the app to a file of each program, with a playlist, a folder of playlists and a set.
    func testAPlaylistGoesToEachProgramAndLeavesTheSongsAlone() async throws {
        let songs = root.appendingPathComponent("Songs"), music = root.appendingPathComponent("Music")
        try FileManager.default.createDirectory(at: songs, withIntermediateDirectories: true)
        let files = hostile.map { songs.appendingPathComponent($0) }
        for (index, file) in files.enumerated() { try Data([UInt8(index)]).write(to: file) }
        try seratoLibrary(music, crates: ["Night": ["a.mp3"]])
        let before = try contents(songs), session = DJBrowserSession(), store = TabStore()
        let a = try session.makePlaylist("Programs A & B", files.reversed()), b = try session.makePlaylist("Programs C", [files[1], files[3]]), empty = try session.makePlaylist("Programs empty", [])
        defer { [a, b, empty].forEach(session.discardPlaylist) }
        session.put([a, b, empty], in: "Programs")
        defer { session.shelf.removeGroup("Programs") }
        try FileManager.default.removeItem(at: files[4])

        func go(_ item: DJSetExport.Item, _ program: DJProgram, running: Bool = false) async throws -> DJProgramExport.Saved {
            try await DJProgramExport.run(item, to: program, session: session, store: store, music: music, running: running) { _ in }
        }
        let expected = files.dropLast().reversed().map(\.path)
        let traktor = try await go(.list(a), .traktor)
        XCTAssertEqual([traktor.lists, traktor.tracks, traktor.left], [1, 4, 1])
        XCTAssertEqual(try DJTraktorNML.read(traktor.files[0]).book(startDisk: DJProgramFile.startDisk).playlists[0].tracks, expected)
        XCTAssertEqual(try String(contentsOf: traktor.orders[0], encoding: .utf8).split(separator: "\n").filter { !$0.hasPrefix("#") }.map(String.init), expected)

        let engine = try await go(.group("Programs"), .engine)
        XCTAssertEqual([engine.lists, engine.tracks, engine.files.count], [2, 6, 1])
        let document = try XMLDocument(contentsOf: engine.files[0])
        XCTAssertEqual(try document.nodes(forXPath: "//NODE[@Name='Programs']/NODE/@Name").compactMap(\.stringValue), ["Programs A & B", "Programs C"])
        XCTAssertEqual(try document.nodes(forXPath: "/DJ_PLAYLISTS/COLLECTION/TRACK").count, 4)

        do { _ = try await go(.list(a), .serato, running: true); XCTFail("Serato was open") } catch { XCTAssertTrue(error is DJSeratoCrates.Refusal) }
        let serato = try await go(.group("Programs"), .serato)
        XCTAssertEqual([serato.tracks, serato.away, serato.files.count], [6, 0, 0])
        let book = try DJSeratoCrates.read([.init(folder: DJSeratoCrates.folder(in: music), root: "")])
        XCTAssertEqual(names(book), ["/Mocawave", ">/Programs", ">>Programs A & B", ">>Programs C", "Night"])
        XCTAssertEqual(try list("Programs A & B", book), expected)
        // Nothing went to the file that rekordbox reads, and no list is marked as sent there.
        XCTAssertFalse(FileManager.default.fileExists(atPath: DJTimedSetExport.libraryFile(musicRoot: music).path))
        XCTAssertFalse(session.shelf.exported.contains(a.path))
        var after = before
        after[hostile[4]] = nil
        XCTAssertEqual(try contents(songs), after)
        do { _ = try await go(.list(empty), .traktor); XCTFail("nothing to send") } catch {}
    }

    func testASetGoesWithItsMixCues() throws {
        let songs = (0..<3).map { root.appendingPathComponent("Set \($0).wav") }
        for song in songs { try Data([1]).write(to: song) }
        let entries = songs.enumerated().map { DJTimedSet.Entry(url: $1, start: Double($0) * 200, duration: 300, overlap: $0 == 0 ? 0 : 100, cueIn: 2) }
        let made = try DJTimedSetExport.prepare(entries: entries, metadata: [:], cues: [:], anchor: nil, impact: 0)
        let saved = try DJProgramExport.write([.init(name: "a/b", group: nil, tracks: made.tracks, order: made.playlist), .init(name: "a:b", group: nil, tracks: made.tracks, order: made.playlist)],
                                              to: .traktor, folder: "Night", music: root)
        XCTAssertEqual(saved.files.map(\.lastPathComponent), ["a-b.nml", "a-b (2).nml"])
        let back = try DJTraktorNML.read(saved.files[0])
        XCTAssertEqual(back.entries.map { $0.cues.filter { $0.pad >= 0 }.map(\.pad) }, [[0, 7], [0, 7], [0]])
        XCTAssertEqual(back.entries[0].cues.first { $0.pad == 7 }?.time, 200)
        XCTAssertEqual(back.nodes.map(\.name), ["a/b"])
    }

    func testRekordboxKeepsItsFileWithoutATempo() throws {
        let song = root.appendingPathComponent("One.wav")
        var one = track(song)
        XCTAssertTrue(String(decoding: try DJRekordboxXML.encode(name: "x", tracks: [one]), as: UTF8.self).contains("AverageBpm=\"124.00\""))
        one.bpm = nil
        XCTAssertFalse(String(decoding: try DJRekordboxXML.encode(name: "x", tracks: [one]), as: UTF8.self).contains("AverageBpm"))
    }
}
