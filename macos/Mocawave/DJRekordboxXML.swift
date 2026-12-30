import Foundation

/// Encodes an offline Rekordbox playlist interchange document.
nonisolated enum DJRekordboxXML {
    struct Track {
        let url: URL
        let title: String
        let artist: String
        let duration: Double?
        let cues: [Cue]
        var bytes: Int? = nil
        /// As the artist reads keys. A WAV often has nowhere to keep one, and the players then show none.
        var key: String? = nil
        var hot: [DJHotCue] = []
        var skippedPads: [DJHotCue] = []
        var bpm: Int? = nil
    }

    struct Playlist {
        let name: String
        let tracks: [Track]
        /// The folder it is in, inside the one of the document.
        var folder: String? = nil
    }

    enum EncodingError: Error {
        case invalidLocation(URL)
        case invalidXMLCharacter
    }

    struct Report: Sendable {
        let data: Data
        let entries: Int
        let uniqueTracks: Int
        let marks: Int
        let withoutCues: [URL]
        let skippedCues: Int
    }

    static func encode(name: String, tracks: [Track]) throws -> Data {
        try encodeReporting(name: name, tracks: tracks).data
    }

    static func encodeReporting(name: String, tracks: [Track]) throws -> Report {
        try encode(playlists: [Playlist(name: name, tracks: tracks)], folder: nil)
    }

    /// One document with every playlist, optionally grouped in a folder. A track shared by several
    /// playlists is listed once, with the cues of the first playlist that uses it.
    static func encode(playlists: [Playlist], folder: String?) throws -> Report {
        var identifiers: [String: Int] = [:]
        var collection: [String] = []
        // A folder stands where its first playlist is.
        var branches: [(folder: String?, lists: [[String]])] = []
        var markCount = 0
        var entryCount = 0
        var withoutCues: [URL] = []
        var skippedCues = 0

        for playlist in playlists {
            let playlistName = try attribute(playlist.name)
            var references: [String] = []
            for track in playlist.tracks {
                try Task.checkCancellation()
                let location = try localLocation(track.url)
                let title = try attribute(track.title)
                let artist = try attribute(track.artist)
                if let identifier = identifiers[location] {
                    references.append("      <TRACK Key=\"\(identifier)\"/>")
                    continue
                }

                let identifier = identifiers.count + 1
                identifiers[location] = identifier
                references.append("      <TRACK Key=\"\(identifier)\"/>")

                var attributes = "TrackID=\"\(identifier)\" Name=\"\(title)\" Artist=\"\(artist)\" Location=\"\(try attribute(location))\""
                if let kind = fileKind(track.url) { attributes += " Kind=\"\(kind)\"" }
                if let bytes = track.bytes, bytes > 0 { attributes += " Size=\"\(bytes)\"" }
                if let key = track.key, !key.isEmpty { attributes += " Tonality=\"\(try attribute(key))\"" }
                if let bpm = track.bpm, bpm > 0 { attributes += " AverageBpm=\"\(bpm).00\"" }
                var marks: [String] = [], pads: [String] = []
                if let duration = track.duration, duration.isFinite, duration > 0 {
                    attributes += " TotalTime=\"\(String(format: "%.0f", locale: Locale(identifier: "en_US_POSIX"), duration.rounded(.down)))\""

                    let clock = DJRekordboxClock.offset(track.url)
                    let eligible = try track.cues.filter { cue in
                        try Task.checkCancellation()
                        return (0...1).contains(cue.confidence)
                            && (cue.isManual || cue.confidence > 0.5)
                            && cue.time.isFinite && cue.time >= 0 && cue.time < duration
                    }.sorted { $0.time < $1.time }

                    for cue in eligible {
                        try Task.checkCancellation()
                        let milliseconds = ((cue.time + clock) * 1000).rounded(.down)
                        guard milliseconds.isFinite else { continue }
                        let seconds = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), milliseconds / 1000)
                        let manualLabel = cue.isManual ? cue.label : nil
                        let label = manualLabel.flatMap { $0.isEmpty ? nil : $0 } ?? kindLabel(cue.kind)
                        marks.append("    <POSITION_MARK Name=\"\(try attribute(label))\" Type=\"0\" Start=\"\(seconds)\" Num=\"-1\"/>")
                    }
                }
                // The same moments on the pads, each with its own letter and colour.
                if let duration = track.duration, duration.isFinite, duration > 0 {
                    let clock = DJRekordboxClock.offset(track.url)
                    for cue in track.hot where cue.time.isFinite && cue.time >= 0 && cue.time < duration {
                        let seconds = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), ((cue.time + clock) * 1000).rounded(.down) / 1000)
                        let colour = cue.code.colour
                        pads.append("    <POSITION_MARK Name=\"\(try attribute(cue.label ?? cue.code.name))\" Type=\"0\" Start=\"\(seconds)\" Num=\"\(cue.code.rawValue)\" Red=\"\(colour.red)\" Green=\"\(colour.green)\" Blue=\"\(colour.blue)\"/>")
                    }
                }
                markCount += marks.count
                skippedCues += track.cues.count - marks.count
                if marks.isEmpty {
                    withoutCues.append(track.url.standardizedFileURL)
                }
                collection.append("  <TRACK \(attributes)>")
                collection.append(contentsOf: marks + pads)
                collection.append("  </TRACK>")
            }
            entryCount += references.count
            let node = ["    <NODE Type=\"1\" Name=\"\(playlistName)\" KeyType=\"0\" Entries=\"\(references.count)\">"] + references + ["    </NODE>"]
            if let folder = playlist.folder, let branch = branches.firstIndex(where: { $0.folder == folder }) { branches[branch].lists.append(node) }
            else { branches.append((playlist.folder, [node])) }
        }
        var nodes = try branches.flatMap { branch -> [String] in
            guard let folder = branch.folder else { return branch.lists.flatMap { $0 } }
            return ["    <NODE Type=\"0\" Name=\"\(try attribute(folder))\" Count=\"\(branch.lists.count)\">"] + branch.lists.flatMap { $0 } + ["    </NODE>"]
        }

        if let folder {
            nodes = ["    <NODE Type=\"0\" Name=\"\(try attribute(folder))\" Count=\"\(branches.count)\">"]
                + nodes + ["    </NODE>"]
        }
        let lines = [
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?>",
            "<DJ_PLAYLISTS Version=\"1.0.0\">",
            "<PRODUCT Name=\"Mocawave\" Version=\"1.6\"/>",
            "<COLLECTION Entries=\"\(identifiers.count)\">"
        ] + collection + [
            "</COLLECTION>",
            "<PLAYLISTS>",
            "  <NODE Type=\"0\" Name=\"ROOT\" Count=\"\(folder == nil ? branches.count : 1)\">"
        ] + nodes + [
            "  </NODE>",
            "</PLAYLISTS>",
            "</DJ_PLAYLISTS>",
            ""
        ]

        try Task.checkCancellation()
        return Report(data: Data(lines.joined(separator: "\n").utf8),
                      entries: entryCount, uniqueTracks: identifiers.count,
                      marks: markCount, withoutCues: withoutCues, skippedCues: skippedCues)
    }

    private static func fileKind(_ url: URL) -> String? {
        switch url.pathExtension.lowercased() {
        case "mp3": return "MP3 File"
        case "wav": return "WAV File"
        case "flac": return "FLAC File"
        case "m4a", "aac": return "M4A File"
        case "aif", "aiff": return "AIFF File"
        default: return nil
        }
    }

    static func kindLabel(_ kind: CueKind) -> String {
        switch kind {
        case .intro: return "Intro"
        case .build: return "Build"
        case .drop: return "Drop"
        case .breakdown: return "Break"
        case .outro: return "Outro"
        case .cue: return "Cue"
        case .verse: return "Verse"
        case .preChorus: return "Pre-chorus"
        case .chorus: return "Chorus"
        case .bridge: return "Bridge"
        case .solo: return "Solo"
        }
    }

    private static func localLocation(_ url: URL) throws -> String {
        guard url.baseURL == nil, url.isFileURL,
              let input = URLComponents(url: url, resolvingAgainstBaseURL: false),
              input.host == nil || input.host == "" || input.host?.lowercased() == "localhost",
              input.user == nil, input.password == nil, input.port == nil,
              input.fragment == nil, input.query == nil,
              input.path.hasPrefix("/") else {
            throw EncodingError.invalidLocation(url)
        }
        _ = try attribute(input.path)
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~/")
        guard let path = url.standardizedFileURL.path.addingPercentEncoding(withAllowedCharacters: allowed) else {
            throw EncodingError.invalidLocation(url)
        }
        return "file://localhost" + path
    }

    private static func attribute(_ value: String) throws -> String {
        var escaped = ""
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 0x9: escaped += "&#x9;"
            case 0xA: escaped += "&#xA;"
            case 0xD: escaped += "&#xD;"
            case 0x22: escaped += "&quot;"
            case 0x26: escaped += "&amp;"
            case 0x27: escaped += "&apos;"
            case 0x3C: escaped += "&lt;"
            case 0x3E: escaped += "&gt;"
            case 0x20...0xD7FF, 0xE000...0xFFFD, 0x10000...0x10FFFF:
                escaped.unicodeScalars.append(scalar)
            default:
                throw EncodingError.invalidXMLCharacter
            }
        }
        return escaped
    }
}

/// Rekordbox counts the silence an MP3 encoder leaves at the start of the file; Core Audio skips it. So the same
/// kick sits 12 to 51 ms later in Rekordbox, always the same for one kind of file. Measured on 495 tracks with a
/// Rekordbox grid: the kicks of WAV and FLAC agree, and each kind of MP3 is off by exactly these samples.
nonisolated enum DJRekordboxClock {
    /// What to add to one of our times to get Rekordbox's, in seconds. 0 for anything but an MP3 that can be read.
    static func offset(_ url: URL) -> Double { frame(url).map(offset(frame:)) ?? 0 }

    /// The first frame of an MP3, where the encoder says how it wrote the file.
    static func frame(_ url: URL) -> [UInt8]? {
        guard url.pathExtension.lowercased() == "mp3", let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        func read(_ at: UInt64, _ count: Int) -> [UInt8] {
            guard (try? file.seek(toOffset: at)) != nil, let data = try? file.read(upToCount: count) else { return [] }
            return [UInt8](data)
        }
        // Tags come first, and one can follow another.
        var start: UInt64 = 0
        for _ in 0..<8 {
            let tag = read(start, 10)
            guard tag.count == 10, tag.starts(with: Array("ID3".utf8)) else { break }
            start += 10 + tag[6...9].reduce(UInt64(0)) { $0 << 7 | UInt64($1 & 0x7F) }
        }
        let head = read(start, 8192)
        guard let sync = head.indices.dropLast(3).first(where: { head[$0] == 0xFF && head[$0 + 1] & 0xE0 == 0xE0 && head[$0 + 1] & 0x06 == 0x02 && head[$0 + 2] >> 2 & 3 != 3 }) else { return nil }
        return Array(head[sync...].prefix(400))
    }

    /// The same from the first frame of the file.
    static func offset(frame: [UInt8]) -> Double {
        guard frame.count > 4 else { return 0 }
        let version = frame[1] >> 3 & 3    // 3 = MPEG-1, 2 = MPEG-2, 0 = MPEG-2.5
        let rate = [44_100.0, 48_000, 32_000][Int(min(2, frame[2] >> 2 & 3))] / (version == 3 ? 1 : version == 2 ? 2 : 4)
        let decoder = 529.0
        func at(_ word: String) -> Int? {
            let bytes = Array(word.utf8)
            return frame.indices.dropLast(bytes.count).first { frame[$0..<($0 + bytes.count)].elementsEqual(bytes) }
        }
        guard let info = at("Xing") ?? at("Info"), info + 8 <= frame.count else { return decoder / rate }
        let flags = frame[info + 7]
        let encoder = info + 8 + (flags & 1 != 0 ? 4 : 0) + (flags & 2 != 0 ? 4 : 0) + (flags & 4 != 0 ? 100 : 0) + (flags & 8 != 0 ? 4 : 0)
        guard encoder + 24 <= frame.count else { return decoder / rate }
        let delay = Int(frame[encoder + 21]) << 4 | Int(frame[encoder + 22]) >> 4
        // Files that LAME itself wrote also keep the frame that holds this header.
        let extra = frame[encoder..<(encoder + 4)].elementsEqual(Array("LAME".utf8)) ? 1152 : 0
        return (decoder + Double(delay + extra)) / rate
    }
}

extension DJRekordboxXML.Track {
    /// USB analysis uses milliseconds and pad letters. A converted WAV has no MP3 clock offset.
    func deviceCues(offset: Double) -> [[String: Any]] {
        guard let duration, duration > 0 else { return [] }
        var points: [[String: Any]] = []
        for cue in cues where cue.time.isFinite && cue.time >= 0 && cue.time < duration {
            let label = cue.label ?? DJRekordboxXML.kindLabel(cue.kind)
            points.append(["type": "memory", "comment": label, "timeMs": max(0, Int((cue.time + offset) * 1000))])
        }
        for cue in hot where cue.time.isFinite && cue.time >= 0 && cue.time < duration {
            points.append(["type": "hot", "slot": cue.code.letter, "comment": cue.label ?? cue.code.name,
                           "timeMs": max(0, Int((cue.time + offset) * 1000))])
        }
        return points
    }
}
