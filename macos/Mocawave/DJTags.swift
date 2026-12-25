import Foundation

/// The labels a track can carry. One track has several: what it is, how it feels and where it fits in a night.
nonisolated enum DJTag {
    enum Group: String, CaseIterable, Codable, Sendable {
        case genre = "Genre", mood = "Mood", moment = "Moment", sound = "Sound"
    }

    static let genres = ["Deep House", "Organic House", "Afro House", "Melodic House", "Progressive House", "House", "Tech House",
                         "Nu Disco", "Indie Dance", "Synth-pop", "New Wave", "Electro", "Melodic Techno", "Techno", "Trance", "Electronica",
                         "Downtempo", "Breaks", "Drum & Bass", "Baile Funk", "Hip-Hop", "R&B & Soul", "Pop", "Indie Pop", "Rock", "Brasil"]
    static let moods = ["Dreamy", "Emotional", "Euphoric", "Hypnotic", "Dark", "Groovy", "Sunny", "Nostalgic", "Sensual", "Aggressive"]
    static let moments = ["Opening", "Warm-up", "Build", "Peak", "Closing"]
    static let sounds = ["Vocal", "Instrumental", "Anthem", "Singalong", "Percussive", "Guitar"]

    static func all(_ group: Group) -> [String] {
        switch group {
        case .genre: return genres
        case .mood: return moods
        case .moment: return moments
        case .sound: return sounds
        }
    }

    /// Which of our genres a name from a store, a file, a folder or the audio model means. nil for names that
    /// say nothing, such as "Dance / Pop" or "Electronic".
    static func genre(_ name: String) -> String? {
        let text = name.lowercased().folding(options: .diacriticInsensitive, locale: nil)
        let vague = ["dance / pop", "dance", "electronic", "mainstage", "other", "music", "tropical house", "dance & electro pop"]
        if vague.contains(text) { return nil }
        let rules: [(String, [String])] = [
            ("Drum & Bass", ["drum n bass", "drum and bass", "drum & bass", "jungle", "d&b", "dnb"]),
            ("Baile Funk", ["baile", "miami bass", "funk carioca", "brazilian funk"]),
            ("Melodic Techno", ["melodic techno"]), ("Melodic House", ["melodic"]), ("Progressive House", ["progressive"]), ("Trance", ["trance"]),
            ("Organic House", ["organic"]), ("Afro House", ["afro", "tribal", "amapiano"]), ("Tech House", ["tech house"]),
            ("Nu Disco", ["disco", "boogie"]), ("Deep House", ["deep house"]), ("Indie Dance", ["indie dance"]),
            ("New Wave", ["new wave", "darkwave", "coldwave", "post-punk"]), ("Indie Pop", ["indie pop", "dream pop"]),
            ("Synth-pop", ["synth"]), ("Techno", ["techno", "ebm", "industrial"]), ("Hip-Hop", ["hip hop", "hip-hop", "rap", "trap", "boom bap"]),
            ("Downtempo", ["downtempo", "ambient", "trip hop", "chill", "leftfield"]), ("House", ["house"]),
            ("Breaks", ["breaks", "breakbeat", "garage", "dubstep"]), ("Electronica", ["electronica"]), ("Electro", ["electro"]),
            ("Rock", ["rock", "grunge", "metal"]), ("R&B & Soul", ["r&b", "rnb", "soul"]), ("Brasil", ["mpb", "samba", "bossa", "forro", "brasil", "brazil"]),
            ("Pop", ["pop"])]
        let words = " " + text.map { $0.isLetter || $0.isNumber || "&-".contains($0) ? String($0) : " " }.joined() + " "
        // Short names must be whole words: "rap" is not in "therapy".
        return rules.first { $0.1.contains { $0.count <= 4 || $0 == "electro" ? words.contains(" \($0) ") : words.contains($0) } }?.0
    }

    /// Genres close enough that going from one to the other is not a turn in the night.
    static func family(_ genre: String) -> String {
        switch genre {
        case "Deep House", "Organic House", "Afro House", "Downtempo", "Electronica": return "deep"
        case "Melodic House", "Progressive House", "Melodic Techno", "Trance": return "melodic"
        case "House", "Tech House": return "house"
        case "Nu Disco", "Indie Dance", "Synth-pop", "New Wave", "Electro", "Indie Pop": return "indie"
        default: return genre
        }
    }
}

/// One source saying one genre, and how much it counts.
nonisolated struct DJTagVote: Codable, Equatable, Sendable {
    let genre: String
    let source: String
    let weight: Double
}

/// The tags of one track. The artist's own choices always win, then Moca's, then the votes.
nonisolated struct DJTagSet: Codable, Equatable, Sendable {
    var genres: [String] = []
    var moods: [String] = []
    var moments: [String] = []
    var sounds: [String] = []

    var all: [String] { genres + moods + moments + sounds }
    var isEmpty: Bool { all.isEmpty }

    subscript(group: DJTag.Group) -> [String] {
        get {
            switch group {
            case .genre: return genres
            case .mood: return moods
            case .moment: return moments
            case .sound: return sounds
            }
        }
        set {
            switch group {
            case .genre: genres = newValue
            case .mood: moods = newValue
            case .moment: moments = newValue
            case .sound: sounds = newValue
            }
        }
    }

    /// Only known names, once each and no more than fit.
    func cleaned() -> DJTagSet {
        var result = DJTagSet()
        for (group, limit) in [(DJTag.Group.genre, 3), (.mood, 3), (.moment, 2), (.sound, 3)] {
            var seen = Swift.Set<String>()
            result[group] = Array(self[group].filter { DJTag.all(group).contains($0) && seen.insert($0).inserted }.prefix(limit))
        }
        return result
    }
}

/// What someone who listened to the whole track would note down: free words, not a fixed list.
nonisolated struct DJHeard: Codable, Equatable, Sendable {
    /// "Soulful Piano Chords", "Groovy Bassline", "No Vocals".
    var traits: [String]
    var about: String
    /// none, some or lead.
    var vocals: String
    var tags: DJTagSet
    /// astra heard the audio itself. local wrote from what this Mac measured in it.
    var by: String
    /// Which version of the listening wrote this, and when. nil in notes from before they said so.
    var recipe: String? = nil
    var at: String? = nil

    var ear: String { by == "astra" ? String(localized: "Heard by GPT-6.3 Astra") : String(localized: "Measured on this Mac, written by Moca") }
}

nonisolated struct DJTagEdit: Codable, Equatable, Sendable {
    var added: [String] = []
    var removed: [String] = []
}

nonisolated enum DJTagger {
    /// What each source says. `heard` is the audio model's list of styles with their probability; the folder
    /// is where the artist put the file, which says more than any store.
    static func votes(heard: [(label: String, p: Double)], stores: [(source: String, genre: String)], file: String?) -> [DJTagVote] {
        var votes: [DJTagVote] = []
        let top = max(0.01, heard.map(\.p).max() ?? 0)
        var loudest: [String: Double] = [:]
        for style in heard {
            if let genre = DJTag.genre(style.label) { loudest[genre] = max(loudest[genre] ?? 0, 0.3 * style.p / top + 0.7 * style.p) }
        }
        votes += loudest.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map { DJTagVote(genre: $0.key, source: "Audio", weight: $0.value) }
        for store in stores {
            if let genre = DJTag.genre(store.genre) {
                // A catch-all from a store still says something, only less.
                let broad = ["Pop", "Electronica", "House"].contains(genre)
                votes.append(.init(genre: genre, source: store.source, weight: broad ? 0.25 : store.source == "Beatport" ? 0.6 : 0.35))
            }
        }
        if let genre = file.flatMap(DJTag.genre) { votes.append(.init(genre: genre, source: "File tag", weight: 0.35)) }
        return votes
    }

    static func folderVote(_ url: URL) -> DJTagVote? {
        let folder = url.deletingLastPathComponent().lastPathComponent
        return DJTag.genre(folder).map { DJTagVote(genre: $0, source: "Your folder “\(folder)”", weight: 0.7) }
    }

    /// Up to three genres, the strongest first.
    static func genres(_ votes: [DJTagVote]) -> [String] {
        var totals: [String: Double] = [:]
        for vote in votes { totals[vote.genre, default: 0] += vote.weight }
        let ranked = totals.sorted { ($1.value, $0.key) < ($0.value, $1.key) }
        guard let best = ranked.first, best.value >= 0.15 else { return [] }
        return [best.key] + ranked.dropFirst().filter { $0.value >= 0.35 && $0.value >= best.value * 0.4 }.prefix(2).map(\.key)
    }

    static func moments(energy: Int?) -> [String] {
        guard let energy else { return [] }
        return [energy <= 4 ? "Warm-up" : energy <= 6 ? "Build" : "Peak"]
    }

    static func apply(_ edit: DJTagEdit?, to tags: DJTagSet) -> DJTagSet {
        guard let edit else { return tags }
        var result = tags
        for group in DJTag.Group.allCases {
            let names = DJTag.all(group)
            result[group] = result[group].filter { !edit.removed.contains($0) }
            result[group] += edit.added.filter { names.contains($0) && !result[group].contains($0) }
        }
        return result
    }
}

/// A folder that exists only in Mocawave: files stay where they are, and a track can be in several.
nonisolated struct DJSmartFolder: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var why: String
    var paths: [String]
}
