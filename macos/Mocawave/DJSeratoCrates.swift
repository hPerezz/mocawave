import Foundation

/// Serato's own folder in Music, and the one it leaves on each disk with songs. A crate is one file in Subcrates, named after
/// the crates it is in: "Night%%Warm up.crate". What Serato knows of each song is in "database V2".
/// Both are lists of fields: a name of four letters, a length and the value.
nonisolated enum DJSeratoCrates {
    /// Songs are kept without the disk they are on, which is the one the folder is on. "" is the one macOS starts from.
    struct Place: Sendable { let folder: URL; let root: String }

    static func folder(in place: URL) -> URL { place.appendingPathComponent("_Serato_", isDirectory: true) }
    static func library(in music: URL) -> URL { folder(in: music).appendingPathComponent("database V2") }

    // MARK: Fields

    static func fields(_ data: Data) -> [(name: String, value: Data)] {
        var found: [(String, Data)] = [], at = data.startIndex
        while data.endIndex - at >= 8 {
            let length = data[(at + 4)..<(at + 8)].reduce(0) { $0 << 8 | Int($1) }
            // A file cut short still gives what came before.
            guard length <= data.endIndex - at - 8, let name = String(bytes: data[at..<(at + 4)], encoding: .ascii) else { break }
            found.append((name, data[(at + 8)..<(at + 8 + length)]))
            at += 8 + length
        }
        return found
    }

    static func field(_ name: String, _ value: Data) -> Data {
        Data(name.utf8) + withUnsafeBytes(of: UInt32(value.count).bigEndian) { Data($0) } + value
    }

    private static func text(_ value: Data) -> String { String(data: value, encoding: .utf16BigEndian) ?? "" }
    private static func text(_ value: String) -> Data { value.data(using: .utf16BigEndian) ?? Data() }

    static func paths(_ crate: Data) -> [String] {
        fields(crate).filter { $0.name == "otrk" }.compactMap { fields($0.value).first { $0.name == "ptrk" }.map { text($0.value) } }
    }

    // MARK: Reading

    /// Every place together: Serato shows the crates of its disks with the same name as one.
    static func read(_ places: [Place], exists: (String) -> Bool = DJProgramFile.exists) throws -> DJRekordboxBook {
        let manager = FileManager.default
        var crates: [String: [String]] = [:], order: [String] = [], tracks: [String: DJRekordboxBook.Track] = [:], found = false
        for place in places {
            let subcrates = place.folder.appendingPathComponent("Subcrates", isDirectory: true)
            guard manager.fileExists(atPath: place.folder.path) else { continue }
            found = true
            let files: [URL]
            do { files = try manager.contentsOfDirectory(at: subcrates, includingPropertiesForKeys: nil).filter { $0.pathExtension.lowercased() == "crate" } }
            catch CocoaError.fileReadNoSuchFile { files = [] }
            catch { throw DJProgramProblem.unreadable(.serato) }
            func full(_ path: String) -> String { place.root + "/" + path.drop { $0 == "/" } }
            var known: [String: DJRekordboxBook.Track] = [:]
            if !files.isEmpty, let database = try? Data(contentsOf: place.folder.appendingPathComponent("database V2"), options: .mappedIfSafe) {
                for (name, value) in fields(database) where name == "otrk" {
                    var song: [String: String] = [:]
                    for (name, value) in fields(value) where ["pfil", "tsng", "tart", "tbpm", "tkey", "tlen"].contains(name) { song[name] = text(value) }
                    guard let path = song["pfil"].map(full) else { continue }
                    known[path] = .init(path: path, title: DJProgramFile.text(song["tsng"]), artist: DJProgramFile.text(song["tart"]), seconds: song["tlen"].flatMap(DJProgramFile.seconds),
                                        bpm: DJProgramFile.bpm(song["tbpm"].flatMap(Double.init)), key: DJProgramFile.text(song["tkey"]), exists: true)
                }
            }
            let arranged = (try? Data(contentsOf: place.folder.appendingPathComponent("neworder.pref"))).map(text)?.components(separatedBy: "\n")
                .filter { $0.hasPrefix("[crate]") }.map { String($0.dropFirst(7)) } ?? []
            let rank = Dictionary(arranged.enumerated().map { ($1, $0) }) { first, _ in first }
            let names = files.map { ($0, $0.deletingPathExtension().lastPathComponent) }.sorted {
                let (a, b) = (rank[$0.1] ?? .max, rank[$1.1] ?? .max)
                return a == b ? $0.1.localizedStandardCompare($1.1) == .orderedAscending : a < b
            }
            for (file, name) in names {
                guard let data = try? Data(contentsOf: file) else { continue }
                if crates[name] == nil { order.append(name) }
                for path in paths(data).map(full) {
                    crates[name, default: []].append(path)
                    guard tracks[path] == nil else { continue }
                    let song = known[path]
                    tracks[path] = .init(path: path, title: song?.title, artist: song?.artist, seconds: song?.seconds, bpm: song?.bpm, key: song?.key, exists: exists(path))
                }
            }
        }
        guard found else { throw DJProgramProblem.noLibrary(.serato) }
        return .init(playlists: tree(order.map { ($0.components(separatedBy: "%%"), crates[$0] ?? []) }), tracks: tracks)
    }

    /// A crate with others inside is a folder here, and its own songs a list in it, with the same name.
    private static func tree(_ crates: [(path: [String], tracks: [String])]) -> [DJRekordboxBook.Playlist] {
        var lists: [DJRekordboxBook.Playlist] = [], folders = Set<String>()
        let parents = Set(crates.flatMap { crate in (1..<max(1, crate.path.count)).map { DJProgramFile.id("sf", Array(crate.path.prefix($0))) } })
        for (path, tracks) in crates {
            // The crate around it may have no file of its own.
            for depth in 1..<(path.count + 1) {
                let own = Array(path.prefix(depth)), id = DJProgramFile.id("sf", own)
                guard parents.contains(id), folders.insert(id).inserted else { continue }
                lists.append(.init(id: id, parent: depth > 1 ? DJProgramFile.id("sf", Array(own.dropLast())) : nil, name: own.last ?? "", folder: true, smart: false, tracks: []))
            }
            let id = DJProgramFile.id("sf", path), up = path.count > 1 ? DJProgramFile.id("sf", Array(path.dropLast())) : nil
            lists.append(.init(id: DJProgramFile.id("sp", path), parent: parents.contains(id) ? id : up, name: path.last ?? "", folder: false, smart: false, tracks: tracks))
        }
        return lists
    }

    // MARK: Writing

    struct Added: Equatable, Sendable {
        /// The crates as Serato names them, inside the one called Mocawave.
        var names: [String] = []
        var tracks = 0
        /// On other disks, whose crates Serato keeps on them.
        var away = 0
    }

    enum Refusal: LocalizedError {
        case open, noLibrary, away

        var errorDescription: String? {
            switch self {
            case .open: return String(localized: "Close Serato DJ and try again. It only sees new crates when it opens.")
            case .noLibrary: return DJProgramProblem.noLibrary(.serato).errorDescription
            case .away: return String(localized: "These tracks are on another disk. Serato DJ keeps the crates of each disk on that disk.")
            }
        }
    }

    /// New crates inside "Mocawave", and nothing else: no file that is already there is opened, changed or replaced.
    static func add(_ lists: [(name: String, group: String?, tracks: [URL])], music: URL, running: Bool) throws -> Added {
        guard !running else { throw Refusal.open }
        let manager = FileManager.default, home = folder(in: music)
        guard manager.fileExists(atPath: library(in: music).path) else { throw Refusal.noLibrary }
        let ready = lists.map { list in
            (name: list.name, group: list.group, paths: list.tracks.map { $0.standardizedFileURL.path }.filter { DJProgramFile.disk($0) == nil }, whole: list.tracks.count)
        }
        guard ready.contains(where: { !$0.paths.isEmpty }) else { throw Refusal.away }
        let subcrates = home.appendingPathComponent("Subcrates", isDirectory: true)
        try manager.createDirectory(at: subcrates, withIntermediateDirectories: true)
        let taken = Set(((try? manager.contentsOfDirectory(atPath: subcrates.path)) ?? []).map(folded))
        var made: [URL] = [], used = taken, result = Added()
        func put(_ paths: [String], _ name: String) throws {
            let file = subcrates.appendingPathComponent(name + ".crate")
            try crate(paths).write(to: file, options: .withoutOverwriting)
            made.append(file)
            used.insert(folded(file.lastPathComponent))
        }
        do {
            if !used.contains(folded("Mocawave.crate")) { try put([], "Mocawave") }
            var groups: [String: String] = [:]
            for list in ready {
                result.away += list.whole - list.paths.count
                guard !list.paths.isEmpty else { continue }
                var above = "Mocawave%%"
                if let group = list.group {
                    // The whole folder gets a name of its own, so it never mixes with one sent before.
                    if groups[group] == nil {
                        let name = free(safe(group, 80), after: above, used: used)
                        try put([], above + name)
                        groups[group] = name
                    }
                    above += groups[group]! + "%%"
                }
                let name = free(safe(list.name, 80), after: above, used: used)
                try put(list.paths, above + name)
                result.names.append(name)
                result.tracks += list.paths.count
            }
        } catch {
            // Half of a folder is worse than none. Only what this call made goes.
            made.forEach { try? manager.removeItem(at: $0) }
            throw error
        }
        return result
    }

    static func crate(_ paths: [String]) -> Data {
        paths.reduce(field("vrsn", text("1.0/Serato ScratchLive Crate"))) { $0 + field("otrk", field("ptrk", text(String($1.drop { $0 == "/" })))) }
    }

    private static func folded(_ name: String) -> String { name.precomposedStringWithCanonicalMapping.lowercased() }

    private static func free(_ name: String, after above: String, used: Set<String>) -> String {
        ([name] + (2...9999).map { "\(name) (\($0))" }).first { option in
            // A crate with others inside but no file of its own is taken too.
            let start = folded(above + option)
            return !used.contains(start + ".crate") && !used.contains { $0.hasPrefix(start + "%%") }
        } ?? "\(name) (\(UUID().uuidString))"
    }

    /// The name is part of a file's, and "%%" would open a crate inside it. `limit` is in bytes: a file name holds 255.
    static func safe(_ name: String, _ limit: Int) -> String {
        var text = name.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters).union(.newlines)).joined(separator: "-")
        while text.contains("%%") { text = text.replacingOccurrences(of: "%%", with: "%") }
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: ". %").union(.whitespaces))
        while text.decomposedStringWithCanonicalMapping.utf8.count > limit { text.removeLast() }
        text = text.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? "Playlist" : text
    }
}
