import Foundation
import SQLite3

/// Engine DJ's library, an SQLite file. It is read from a copy, deleted right after: opening the one Engine uses, even only
/// to read, could leave files next to it.
nonisolated enum DJEngineLibrary {
    static func database(in place: URL) -> URL { place.appendingPathComponent("Engine Library/Database2/m.db") }

    /// Playlists of a drive show here too, but their songs are only in the drive's own library. `drives` are the disks the app may open.
    static func read(music: URL, drives: [String] = [], exists: (String) -> Bool = DJProgramFile.exists) throws -> DJRekordboxBook {
        let file = database(in: music)
        guard FileManager.default.fileExists(atPath: file.path) else { throw DJProgramProblem.noLibrary(.engine) }
        let main = try Shelf(file)
        var songs = [main.id: main.songs]
        // A drive that cannot be read only leaves its own songs out.
        for drive in drives {
            guard let other = try? Shelf(database(in: URL(fileURLWithPath: drive, isDirectory: true)), lists: false), songs[other.id] == nil else { continue }
            songs[other.id] = other.songs
        }

        var tracks: [String: DJRekordboxBook.Track] = [:], playlists: [DJRekordboxBook.Playlist] = [], away = 0
        let children = Dictionary(grouping: main.lists, by: \.parent)
        var seen = Set<Int>()
        func add(_ parent: Int, _ above: String?, _ path: [String]) {
            for list in chain(children[parent] ?? [], id: \.id, next: \.next) where seen.insert(list.id).inserted {
                let own = path + [list.title], entries = chain(main.entries[list.id] ?? [], id: \.id, next: \.next)
                let paths = entries.compactMap { entry -> String? in
                    guard let song = songs[entry.library]?[entry.track] else { return nil }
                    if tracks[song.path] == nil {
                        tracks[song.path] = .init(path: song.path, title: song.title, artist: song.artist, seconds: song.seconds, bpm: song.bpm, key: song.key, exists: exists(song.path))
                    }
                    return song.path
                }
                if !entries.isEmpty, paths.isEmpty { away += 1 }
                // A playlist can hold others and songs of its own. Here those go in a list inside, with the same name.
                let inside = children[list.id] != nil, folder = DJProgramFile.id("ef", own)
                if inside { playlists.append(.init(id: folder, parent: above, name: list.title, folder: true, smart: false, tracks: [])) }
                if !inside || !paths.isEmpty { playlists.append(.init(id: DJProgramFile.id("ep", own), parent: inside ? folder : above, name: list.title, folder: false, smart: false, tracks: paths)) }
                if inside { add(list.id, folder, own) }
            }
        }
        add(0, nil, [])
        return .init(playlists: playlists, tracks: tracks, away: away > 0 ? away : nil)
    }

    /// Each row names the one after it, and 0 is the end. A broken chain loses its order, never a row.
    static func chain<Row>(_ rows: [Row], id: KeyPath<Row, Int>, next: KeyPath<Row, Int>) -> [Row] {
        let known = Dictionary(rows.map { ($0[keyPath: id], $0) }) { first, _ in first }, followed = Set(rows.map { $0[keyPath: next] })
        var left = Set(known.keys), order: [Row] = []
        func follow(_ start: Int) {
            var at = start
            while left.remove(at) != nil, let row = known[at] { order.append(row); at = row[keyPath: next] }
        }
        let sorted = known.keys.sorted()
        for start in sorted where !followed.contains(start) { follow(start) }
        for start in sorted { follow(start) }
        return order
    }

    /// Engine writes keys as a number that goes round the circle: C, Am, G, Em…
    static func key(_ value: Int) -> CamelotKey? {
        (0..<24).contains(value) ? CamelotKey(number: 8 + value / 2, isMajor: value % 2 == 0) : nil
    }

    private struct List { let id, parent, next: Int; let title: String }
    private struct Entry { let id, track, next: Int; let library: String }

    /// One library as it is on the disk.
    private struct Shelf {
        var id = ""
        var songs: [Int: DJRekordboxBook.Track] = [:]
        var lists: [List] = []
        var entries: [Int: [Entry]] = [:]

        init(_ file: URL, lists wanted: Bool = true) throws {
            let manager = FileManager.default, copy = manager.temporaryDirectory.appendingPathComponent("engine-\(UUID().uuidString)", isDirectory: true)
            defer { try? manager.removeItem(at: copy) }
            let problem = DJProgramProblem.unreadable(.engine)
            do {
                try manager.createDirectory(at: copy, withIntermediateDirectories: true)
                // With what was not merged into the file yet.
                for end in ["", "-wal", "-shm", "-journal"] where manager.fileExists(atPath: file.path + end) {
                    try manager.copyItem(atPath: file.path + end, toPath: copy.appendingPathComponent("m.db" + end).path)
                }
            } catch { throw problem }
            var opened: OpaquePointer?
            defer { sqlite3_close(opened) }
            guard sqlite3_open_v2(copy.appendingPathComponent("m.db").path, &opened, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let database = opened else { throw problem }

            func each(_ query: String, _ row: (OpaquePointer) -> Void) throws {
                var statement: OpaquePointer?
                defer { sqlite3_finalize(statement) }
                guard sqlite3_prepare_v2(database, query, -1, &statement, nil) == SQLITE_OK, let statement else { throw problem }
                var state = sqlite3_step(statement)
                while state == SQLITE_ROW { row(statement); state = sqlite3_step(statement) }
                guard state == SQLITE_DONE else { throw problem }
            }
            func text(_ row: OpaquePointer, _ at: Int32) -> String? { sqlite3_column_text(row, at).flatMap { DJProgramFile.text(String(cString: $0)) } }
            func number(_ row: OpaquePointer, _ at: Int32) -> Int { Int(sqlite3_column_int64(row, at)) }

            try each("SELECT uuid FROM Information") { id = text($0, 0) ?? "" }
            // Songs are kept from the folder of the library: "../Tracks/One.mp3".
            let base = file.deletingLastPathComponent().deletingLastPathComponent()
            try each("SELECT id, path, title, artist, length, bpmAnalyzed, bpm, key FROM Track WHERE path IS NOT NULL AND path <> ''") { row in
                guard let kept = text(row, 1) else { return }
                let path = kept.hasPrefix("/") ? kept : base.appendingPathComponent(kept).standardizedFileURL.path
                let measured = sqlite3_column_double(row, 5), length = sqlite3_column_double(row, 4)
                songs[number(row, 0)] = .init(path: path, title: text(row, 2), artist: text(row, 3), seconds: length > 0 ? length : nil,
                                              bpm: DJProgramFile.bpm(measured > 0 ? measured : sqlite3_column_double(row, 6)),
                                              key: sqlite3_column_type(row, 7) == SQLITE_NULL ? nil : DJEngineLibrary.key(number(row, 7))?.shortName, exists: true)
            }
            guard wanted else { return }
            var lists: [List] = [], entries: [Int: [Entry]] = [:]
            try each("SELECT id, parentListId, nextListId, title FROM Playlist") { lists.append(.init(id: number($0, 0), parent: number($0, 1), next: number($0, 2), title: text($0, 3) ?? "")) }
            try each("SELECT id, listId, trackId, nextEntityId, databaseUuid FROM PlaylistEntity") {
                entries[number($0, 1), default: []].append(.init(id: number($0, 0), track: number($0, 2), next: number($0, 3), library: text($0, 4) ?? ""))
            }
            (self.lists, self.entries) = (lists, entries)
        }
    }
}
