import Foundation

nonisolated struct DJSetTimeline {
    struct Segment {
        let url: URL
        let start: Double?
        let duration: Double?
        let genre: String?
        let lower: Double
        let upper: Double
    }

    struct Block {
        let genre: String?
        let lower: Double
        let upper: Double
        let range: Range<Int>
    }

    let totalDuration: Double?
    let missingDurationCount: Int
    let segments: [Segment]
    let blocks: [Block]

    init(urls: [URL], metadata: [URL: DJTrackMetadata], soundLabels: [URL: String]? = nil) {
        var missing = 0
        var sum = 0.0
        let tracks = urls.map { url -> (duration: Double?, genre: String?) in
            let track = metadata[url]
            if let duration = track?.duration, duration.isFinite, duration > 0 {
                sum += duration
                return (duration, soundLabels.map { $0[url] ?? "Unmeasured" } ?? DJGenre.resolve(track?.fileGenre, url, profile: track?.profile).label)
            }
            missing += 1
            return (nil, soundLabels.map { $0[url] ?? "Unmeasured" } ?? DJGenre.resolve(track?.fileGenre, url, profile: track?.profile).label)
        }
        missingDurationCount = missing
        let total = missingDurationCount == 0 && sum.isFinite ? sum : nil
        totalDuration = total

        var start: Double? = 0
        var segments: [Segment] = []
        segments.reserveCapacity(urls.count)
        var blocks: [Block] = []
        for (index, url) in urls.enumerated() {
            let track = tracks[index]
            let duration = track.duration
            let trimmed = track.genre?.trimmingCharacters(in: .whitespacesAndNewlines)
            let genre = trimmed.flatMap { $0.isEmpty ? nil : $0 }
            let end: Double?
            if let start, let duration, (start + duration).isFinite {
                end = start + duration
            } else {
                end = nil
            }

            let lower: Double
            let upper: Double
            if let total, total > 0, let start, let end {
                lower = start / total
                upper = end / total
            } else {
                lower = Double(index) / Double(urls.count)
                upper = Double(index + 1) / Double(urls.count)
            }
            segments.append(Segment(url: url, start: start, duration: duration, genre: genre, lower: lower, upper: upper))
            if let genre, let previous = blocks.last,
               previous.genre?.caseInsensitiveCompare(genre) == .orderedSame {
                blocks[blocks.count - 1] = Block(genre: previous.genre, lower: previous.lower, upper: upper,
                                                 range: previous.range.lowerBound..<(index + 1))
            } else {
                blocks.append(Block(genre: genre, lower: lower, upper: upper, range: index..<(index + 1)))
            }
            start = end
        }
        self.segments = segments
        self.blocks = blocks
    }
}

nonisolated enum DJGenre {
    private static let aliases = [
        "deep house": "Deep House", "house deep": "Deep House",
        "progressive house": "Progressive House", "prog house": "Progressive House",
        "house progressive": "Progressive House", "indie dance": "Indie Dance",
        "melodic techno": "Melodic Techno", "tech house": "Tech House",
        "afro house": "Afro House", "organic house": "Organic House",
        "drum and bass": "Drum & Bass", "drum & bass": "Drum & Bass",
        "dnb": "Drum & Bass", "nu disco": "Nu Disco", "house": "House",
        "techno": "Techno", "progressive": "Progressive"
    ]

    static func resolve(_ tag: String?, _ url: URL, profile: DJVerifiedProfile? = nil) -> (label: String?, source: String) {
        if let profile, let genre = profile.genre {
            return (genre, profile.explanation)
        }
        let raw = tag?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let parts = raw.components(separatedBy: CharacterSet(charactersIn: ",;/"))
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
        let folder = url.deletingLastPathComponent().lastPathComponent
        let hint = aliases[folder.drop(while: { $0.isNumber || $0 == " " || $0 == "-" }).lowercased()]
        let specific = parts.first { !["electronic","electronica","dance","house","unknown","other","edm"].contains($0) }
        if let specific {
            return (aliases[specific] ?? (parts.count == 1 ? raw : specific.capitalized), "File tag · " + raw)
        }
        if let hint, parts.first != "house" || hint.contains("House") {
            return (hint, "Folder · " + folder + (raw.isEmpty ? "" : "  /  File tag · " + raw))
        }
        return (raw.isEmpty ? nil : raw, raw.isEmpty ? "No genre tag" : "File tag · " + raw)
    }
}
