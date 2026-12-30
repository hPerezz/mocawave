import Foundation

/// Traktor's own XML, NML: its collection is one file, and so is a playlist it exports or imports.
/// Folders are kept as "/:Users/:me/:Music/:" with the name of the disk apart, and a ":" of a name as "//".
nonisolated struct DJTraktorNML: Equatable, Sendable {
    struct CuePoint: Equatable, Sendable {
        let name: String
        /// 0 cue, 1 fade in, 2 fade out, 3 load, 4 grid, 5 loop.
        let type: Int
        /// Seconds, as Traktor counts them.
        let time: Double
        /// The pad, from 0, or -1.
        let pad: Int
    }

    struct Entry: Equatable, Sendable {
        var place = "", title: String?, artist: String?, key: String?
        var seconds: Double?, bpm: Double?
        var cues: [CuePoint] = []
    }

    struct Node: Equatable, Sendable {
        let id: String
        let parent: String?
        let name: String
        let folder: Bool
        /// Where each track is, disk and all.
        var places: [String] = []
    }

    var entries: [Entry] = []
    var nodes: [Node] = []

    // MARK: Places

    /// "Disk/:Music/:One.mp3" as a path of this Mac. A disk that is not the one macOS starts from is in Volumes.
    static func path(_ place: String, startDisk: String) -> String? {
        guard let start = place.range(of: "/:") else { return nil }
        let disk = String(place[..<start.lowerBound]), parts = place[start.upperBound...].components(separatedBy: "/:").map { $0.replacingOccurrences(of: "//", with: ":") }
        let path = "/" + parts.joined(separator: "/")
        return disk.isEmpty || disk == startDisk ? path : "/Volumes/\(disk)\(path)"
    }

    static func place(_ path: String, startDisk: String) -> (disk: String, folder: String, file: String) {
        var parts = path.split(separator: "/").map { $0.replacingOccurrences(of: ":", with: "//") }
        var disk = startDisk
        if DJProgramFile.disk(path) != nil { disk = DJProgramFile.disk(path)!; parts.removeFirst(2) }
        let file = parts.popLast() ?? ""
        return (disk, "/:" + parts.map { $0 + "/:" }.joined(), file)
    }

    // MARK: Reading

    /// The newest collection of the versions of Traktor in a folder, or the one of the version picked.
    static func collection(in folder: URL) -> URL? {
        let manager = FileManager.default
        func inside(_ folder: URL) -> [URL] { (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] }
        let versions = [folder] + inside(folder).filter { $0.lastPathComponent.hasPrefix("Traktor") } + inside(folder.appendingPathComponent("Native Instruments")).filter { $0.lastPathComponent.hasPrefix("Traktor") }
        return versions.map { $0.appendingPathComponent("collection.nml") }.compactMap { file -> (URL, Date)? in
            var about = stat()
            guard stat(file.path, &about) == 0 else { return nil }
            return (file, Date(timeIntervalSince1970: Double(about.st_mtimespec.tv_sec)))
        }.max { $0.1 < $1.1 }?.0
    }

    static func read(_ file: URL) throws -> DJTraktorNML {
        guard let data = try? Data(contentsOf: file) else { throw DJProgramProblem.unreadable(.traktor) }
        return try read(data)
    }

    static func read(_ data: Data) throws -> DJTraktorNML {
        let reader = Reader(), parser = XMLParser(data: data)
        parser.delegate = reader
        guard parser.parse(), reader.isNML else { throw DJProgramProblem.unreadable(.traktor) }
        return reader.found
    }

    /// The playlists as the left menu shows them. Smart ones hold a search that only Traktor can run, and the two it makes for
    /// itself are its loops and recordings.
    func book(startDisk: String, exists: (String) -> Bool = DJProgramFile.exists) -> DJRekordboxBook {
        let known = Dictionary(entries.map { ($0.place, $0) }) { first, _ in first }
        var tracks: [String: DJRekordboxBook.Track] = [:]
        let lists = nodes.filter { !["_LOOPS", "_RECORDINGS"].contains($0.name) }.map { node in
            DJRekordboxBook.Playlist(id: node.id, parent: node.parent, name: node.name, folder: node.folder, smart: false, tracks: node.places.compactMap { place in
                guard let path = Self.path(place, startDisk: startDisk) else { return nil }
                if tracks[path] == nil {
                    let entry = known[place]
                    tracks[path] = .init(path: path, title: entry?.title, artist: entry?.artist, seconds: entry?.seconds, bpm: DJProgramFile.bpm(entry?.bpm), key: entry?.key, exists: exists(path))
                }
                return path
            })
        }
        return DJRekordboxBook(playlists: lists, tracks: tracks)
    }

    /// Traktor counts keys up from C, the major ones first.
    static func key(_ value: Int) -> CamelotKey? {
        (0..<24).contains(value) ? CamelotKey(CamelotKey.camelotByPitchClass[value % 12][value < 12 ? 1 : 0]) : nil
    }

    static func value(_ key: CamelotKey) -> Int { key.pitchIndex + (key.isMajor ? 0 : 12) }

    /// One tag at a time: a collection can have a hundred thousand tracks.
    private final class Reader: NSObject, XMLParserDelegate {
        nonisolated deinit {}
        var found = DJTraktorNML()
        var isNML = false
        private var entry: Entry?
        private var inCollection = false
        /// The folders and the list being read, from the outside in.
        private var open: [(node: Int?, path: [String])] = []
        private var seen: Set<String> = []

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            switch name {
            case "NML": isNML = true
            case "COLLECTION": inCollection = true
            case "ENTRY" where inCollection: entry = Entry(title: DJProgramFile.text(attributes["TITLE"]), artist: DJProgramFile.text(attributes["ARTIST"]))
            case "LOCATION": entry?.place = (attributes["VOLUME"] ?? "") + (attributes["DIR"] ?? "/:") + (attributes["FILE"] ?? "")
            case "INFO":
                entry?.seconds = (attributes["PLAYTIME_FLOAT"] ?? attributes["PLAYTIME"]).flatMap(Double.init)
                if entry?.key == nil { entry?.key = DJProgramFile.text(attributes["KEY"]) }
            case "TEMPO": entry?.bpm = attributes["BPM"].flatMap(Double.init)
            // What Traktor heard comes before what the file says.
            case "MUSICAL_KEY": if let key = attributes["VALUE"].flatMap(Int.init).flatMap(DJTraktorNML.key) { entry?.key = key.shortName }
            case "CUE_V2":
                guard let time = attributes["START"].flatMap(Double.init) else { return }
                entry?.cues.append(.init(name: attributes["NAME"] ?? "", type: attributes["TYPE"].flatMap(Int.init) ?? 0, time: time / 1000, pad: attributes["HOTCUE"].flatMap(Int.init) ?? -1))
            case "NODE":
                let title = attributes["NAME"] ?? "", kind = attributes["TYPE"]
                // The first folder of all is Traktor's own, and holds everything.
                guard !open.isEmpty || title != "$ROOT" else { return open.append((nil, [])) }
                let path = (open.last?.path ?? []) + [title]
                guard kind == "FOLDER" || kind == "PLAYLIST" else { return open.append((nil, path)) }
                var id = DJProgramFile.id(kind == "FOLDER" ? "tf" : "tp", path)
                while !seen.insert(id).inserted { id += "x" }
                found.nodes.append(.init(id: id, parent: open.last?.node.map { found.nodes[$0].id }, name: title, folder: kind == "FOLDER"))
                open.append((found.nodes.count - 1, path))
            case "PRIMARYKEY":
                guard attributes["TYPE"] == "TRACK", let place = attributes["KEY"], let node = open.last?.node, !found.nodes[node].folder else { return }
                found.nodes[node].places.append(place)
            default: break
            }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            switch name {
            case "ENTRY": if let entry { found.entries.append(entry) }; entry = nil
            case "COLLECTION": inCollection = false
            case "NODE": _ = open.popLast()
            default: break
            }
        }
    }

    // MARK: Writing

    /// A playlist for Traktor to import, with its tracks and their cues. Tempo and grid stay out: a tempo without a grid would
    /// keep Traktor from finding both by itself.
    static func write(name: String, tracks: [DJRekordboxXML.Track], startDisk: String, clock: (URL) -> Double = DJTraktorClock.offset) throws -> Data {
        var seen = Set<String>(), collection: [String] = [], order: [String] = []
        for track in tracks {
            try Task.checkCancellation()
            let path = track.url.standardizedFileURL.path, at = place(path, startDisk: startDisk)
            guard clean(path) == path else { throw DJTimedSetExport.ExportError.invalidTrack(track.url) }
            order.append("<ENTRY><PRIMARYKEY TYPE=\"TRACK\" KEY=\"\(escape(at.disk + at.folder + at.file))\"></PRIMARYKEY></ENTRY>")
            guard seen.insert(path).inserted else { continue }
            var lines = ["<ENTRY TITLE=\"\(escape(track.title))\" ARTIST=\"\(escape(track.artist))\">",
                         "<LOCATION DIR=\"\(escape(at.folder))\" FILE=\"\(escape(at.file))\" VOLUME=\"\(escape(at.disk))\" VOLUMEID=\"\(escape(at.disk))\"></LOCATION>"]
            var info = ""
            if let key = track.key, !key.isEmpty { info += " KEY=\"\(escape(key))\"" }
            if let length = track.duration, length.isFinite, length > 0 { info += " PLAYTIME=\"\(Int(length))\" PLAYTIME_FLOAT=\"\(number(length))\"" }
            if let bytes = track.bytes, bytes > 0 { info += " FILESIZE=\"\(bytes / 1024)\"" }
            lines.append("<INFO\(info)></INFO>")
            if let key = track.key.flatMap(CamelotKey.init(tag:)) { lines.append("<MUSICAL_KEY VALUE=\"\(value(key))\"></MUSICAL_KEY>") }
            let points = cues(track)
            if !points.isEmpty {
                let late = clock(track.url)
                lines += points.map { "<CUE_V2 NAME=\"\(escape($0.name))\" DISPL_ORDER=\"0\" TYPE=\"0\" START=\"\(number(($0.time + late) * 1000))\" LEN=\"0.000000\" REPEATS=\"-1\" HOTCUE=\"\($0.pad)\"></CUE_V2>" }
            }
            collection.append((lines + ["</ENTRY>"]).joined(separator: "\n"))
        }
        let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        return Data((["<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"no\" ?>",
                      "<NML VERSION=\"19\"><HEAD COMPANY=\"www.native-instruments.com\" PROGRAM=\"Traktor\"></HEAD>",
                      "<MUSICFOLDERS></MUSICFOLDERS>",
                      "<COLLECTION ENTRIES=\"\(collection.count)\">"] + collection + ["</COLLECTION>", "<SETS ENTRIES=\"0\"></SETS>",
                      "<PLAYLISTS><NODE TYPE=\"FOLDER\" NAME=\"$ROOT\"><SUBNODES COUNT=\"1\"><NODE TYPE=\"PLAYLIST\" NAME=\"\(escape(name))\">",
                      "<PLAYLIST ENTRIES=\"\(order.count)\" TYPE=\"LIST\" UUID=\"\(id)\">"] + order
                     + ["</PLAYLIST>", "</NODE></SUBNODES></NODE></PLAYLISTS>", "</NML>", ""]).joined(separator: "\n").utf8)
    }

    /// The pads first, then what no pad has already.
    static func cues(_ track: DJRekordboxXML.Track) -> [CuePoint] {
        guard let length = track.duration, length.isFinite, length > 0 else { return [] }
        func fits(_ time: Double) -> Bool { time.isFinite && time >= 0 && time < length }
        let pads = track.hot.filter { fits($0.time) }.map { CuePoint(name: $0.label ?? $0.code.name, type: 0, time: $0.time, pad: $0.code.rawValue) }
        return pads + track.cues.filter { cue in fits(cue.time) && !pads.contains { abs($0.time - cue.time) < 0.002 } }.sorted { $0.time < $1.time }.map { cue in
            CuePoint(name: cue.label.flatMap { $0.isEmpty ? nil : $0 } ?? DJRekordboxXML.kindLabel(cue.kind), type: 0, time: cue.time, pad: -1)
        }
    }

    private static func number(_ value: Double) -> String { String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), value) }

    /// XML has no way to write some characters. A title goes without them.
    private static func clean(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { [0x9, 0xA, 0xD].contains($0.value) || (0x20...0xFFFD).contains($0.value) || $0.value >= 0x10000 }))
    }

    private static func escape(_ text: String) -> String {
        clean(text).replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "\t", with: "&#x9;").replacingOccurrences(of: "\r", with: "&#xD;").replacingOccurrences(of: "\n", with: "&#xA;")
    }
}

/// Where Traktor starts counting in an MP3. It agrees with rekordbox, except when the encoder left its header without a
/// checksum: rekordbox skips that frame and Traktor plays it, 26 ms of silence. As dj-data-converter found out.
nonisolated enum DJTraktorClock {
    static func offset(_ url: URL) -> Double {
        guard let frame = DJRekordboxClock.frame(url) else { return 0 }
        return offset(frame: frame)
    }

    static func offset(frame: [UInt8]) -> Double {
        let base = DJRekordboxClock.offset(frame: frame)
        guard frame.count > 4, let info = ["Xing", "Info"].lazy.compactMap({ word in
            frame.indices.dropLast(4).first { frame[$0..<($0 + 4)].elementsEqual(Array(word.utf8)) }
        }).first, info + 8 <= frame.count else { return base }
        let flags = frame[info + 7]
        let encoder = info + 8 + (flags & 1 != 0 ? 4 : 0) + (flags & 2 != 0 ? 4 : 0) + (flags & 4 != 0 ? 100 : 0) + (flags & 8 != 0 ? 4 : 0)
        guard encoder + 36 <= frame.count, frame[encoder..<(encoder + 4)].contains(where: { $0 != 0 }) else { return base + extra(frame) }
        // rekordbox already counts it for the files LAME wrote.
        let counted = frame[encoder..<(encoder + 4)].elementsEqual(Array("LAME".utf8)), signed = frame[encoder + 34] != 0 || frame[encoder + 35] != 0
        return signed || counted ? base : base + extra(frame)
    }

    private static func extra(_ frame: [UInt8]) -> Double {
        let version = frame[1] >> 3 & 3
        return (version == 3 ? 1152.0 : 576) / ([44_100.0, 48_000, 32_000][Int(min(2, frame[2] >> 2 & 3))] / (version == 3 ? 1 : version == 2 ? 2 : 4))
    }
}
