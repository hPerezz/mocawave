import Foundation

/// Encodes an offline Rekordbox playlist interchange document.
nonisolated enum DJRekordboxXML {
    struct Track {
        let url: URL
        let title: String
        let artist: String
        let duration: Double?
        let cues: [Cue]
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
        let playlistName = try attribute(name)
        var identifiers: [String: Int] = [:]
        var collection: [String] = []
        var references: [String] = []
        var markCount = 0
        var withoutCues: [URL] = []
        var skippedCues = 0

        for track in tracks {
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
            var marks: [String] = []
            if let duration = track.duration, duration.isFinite, duration > 0 {
                attributes += " TotalTime=\"\(String(format: "%.0f", locale: Locale(identifier: "en_US_POSIX"), duration.rounded(.down)))\""

                let eligible = try track.cues.filter { cue in
                    try Task.checkCancellation()
                    return (0...1).contains(cue.confidence)
                        && (cue.isManual || cue.confidence > 0.5)
                        && cue.time.isFinite && cue.time >= 0 && cue.time < duration
                }.sorted { $0.time < $1.time }

                for cue in eligible {
                    try Task.checkCancellation()
                    let milliseconds = (cue.time * 1000).rounded(.down)
                    guard milliseconds.isFinite else { continue }
                    let seconds = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), milliseconds / 1000)
                    let manualLabel = cue.isManual ? cue.label : nil
                    let label = manualLabel.flatMap { $0.isEmpty ? nil : $0 } ?? kindLabel(cue.kind)
                    marks.append("    <POSITION_MARK Name=\"\(try attribute(label))\" Type=\"0\" Start=\"\(seconds)\" Num=\"-1\"/>")
                }
            }
            markCount += marks.count
            skippedCues += track.cues.count - marks.count
            if marks.isEmpty {
                withoutCues.append(track.url.standardizedFileURL)
            }
            collection.append("  <TRACK \(attributes)>")
            collection.append(contentsOf: marks)
            collection.append("  </TRACK>")
        }

        let lines = [
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?>",
            "<DJ_PLAYLISTS Version=\"1.0.0\">",
            "<PRODUCT Name=\"Mocawave\" Version=\"1.6\"/>",
            "<COLLECTION Entries=\"\(identifiers.count)\">"
        ] + collection + [
            "</COLLECTION>",
            "<PLAYLISTS>",
            "  <NODE Type=\"0\" Name=\"ROOT\" Count=\"1\">",
            "    <NODE Type=\"1\" Name=\"\(playlistName)\" KeyType=\"0\" Entries=\"\(references.count)\">"
        ] + references + [
            "    </NODE>",
            "  </NODE>",
            "</PLAYLISTS>",
            "</DJ_PLAYLISTS>",
            ""
        ]

        try Task.checkCancellation()
        return Report(data: Data(lines.joined(separator: "\n").utf8),
                      entries: references.count, uniqueTracks: identifiers.count,
                      marks: markCount, withoutCues: withoutCues, skippedCues: skippedCues)
    }

    private static func kindLabel(_ kind: CueKind) -> String {
        switch kind {
        case .intro: return "Intro"
        case .build: return "Build"
        case .drop: return "Drop"
        case .breakdown: return "Break"
        case .outro: return "Outro"
        case .cue: return "Cue"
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
