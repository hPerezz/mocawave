import Foundation

/// One search over everything known about the music: names, genres and tags, numbers, what the artist wrote and what
/// the analysis heard. The window and the chats ask here, so both find the same.
nonisolated enum DJSearch {
    /// What is known about a track, already folded for comparing.
    struct Track: Sendable {
        let url: URL
        let title: String
        let artist: String?
        var genres: [String] = []
        /// Moods, moments, sounds and what was heard. Without the genres.
        var tags: [String] = []
        var bpm: Int?
        /// Camelot code.
        var key: String?
        var energy: Int?
        var seconds: Double?
        var stars: Int?
        /// What the artist wrote: about the track, and about its mixes.
        var comments: [String] = []
        /// What the analysis says about it, in a sentence.
        var about: String?
        /// What was measured in the sound, in the order of `DJSound.measures`. Empty when it was not.
        var sound: [Double] = []
        fileprivate let plain: [Place: [String]]
        /// What says how it sounds and feels: genres, tags, and the words the artist used for it.
        fileprivate let marks: Set<String>

        init(url: URL, title: String, artist: String?, genres: [String] = [], tags: [String] = [], bpm: Int? = nil, key: String? = nil,
             energy: Int? = nil, seconds: Double? = nil, stars: Int? = nil, comments: [String] = [], about: String? = nil, sound: [Double] = []) {
            (self.url, self.title, self.artist, self.genres, self.tags, self.bpm, self.key) = (url, title, artist, genres, tags, bpm, key)
            (self.energy, self.seconds, self.stars, self.comments, self.about, self.sound) = (energy, seconds, stars, comments, about, sound)
            marks = Set(genres + tags + tags.compactMap(DJSearch.core) + comments.flatMap(DJSearch.notes))
            plain = [.title: [fold(title)], .artist: artist.map { [fold($0)] } ?? [], .tag: (genres + tags).map(fold),
                     .comment: comments.map(fold), .about: about.map { [fold($0)] } ?? [], .file: [fold(url.deletingPathExtension().lastPathComponent)]]
        }
    }

    /// Where a word was found, the strongest first.
    enum Place: Int, CaseIterable, Comparable, Sendable {
        case title, artist, number, tag, comment, about, file
        static func < (a: Place, b: Place) -> Bool { a.rawValue < b.rawValue }
    }

    struct Hit: Equatable, Sendable {
        let url: URL
        /// The weakest place needed to find it.
        let place: Place
        /// The words around what was found, when the row does not show them already.
        var quote: String?
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).replacingOccurrences(of: "’", with: "'")
    }

    /// “Rolling Tribal Percussion” and “Tribal Percussion” are the same thing told twice: what a long tag comes down to.
    static func core(_ tag: String) -> String? {
        let words = tag.split(separator: " ")
        return words.count > 2 ? words.suffix(2).joined(separator: " ") : nil
    }

    /// The telling words of a comment, quoted so they are never taken for tags.
    static func notes(_ comment: String) -> [String] {
        fold(comment).split { !$0.isLetter }.map(String.init).filter { $0.count >= 4 && !empty.contains($0) }.map { "“\($0)”" }
    }

    private static let empty: Set<String> = [
        "bass", "beat", "drop", "drums", "groove", "house", "vocal", "vocals", "about", "after", "before", "from", "good", "great", "have", "into", "like", "more", "some", "that", "them", "then", "this", "track", "very", "what", "when", "with", "work", "works",
        "acho", "ainda", "antes", "assim", "bastante", "bem", "bom", "como", "depois", "essa", "esse", "esta", "este", "isso", "mais", "massa", "meio", "mesmo", "muito", "musica", "para", "pode", "porque", "quando", "quase", "tambem", "tempo", "toca", "tocar", "todo", "uma", "umas"]

    // MARK: Asking

    enum Word: Equatable, Sendable {
        case text(String), energy(Int), stars(Int), tempo(ClosedRange<Int>)
    }

    /// "deep house 120-124 e6 5★" is five things to ask, and a track must answer all of them.
    static func words(_ query: String) -> [Word] {
        var text = " " + fold(query) + " ", words: [Word] = []
        func take(_ pattern: String, _ make: ([Int]) -> Word?) {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return }
            while let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) {
                let numbers = (1..<match.numberOfRanges).compactMap { Range(match.range(at: $0), in: text).flatMap { Int(text[$0]) } }
                guard let range = Range(match.range, in: text), let word = make(numbers) else { return }
                words.append(word)
                text.replaceSubrange(range, with: " ")
            }
        }
        take(#" (\d{2,3}) ?[-–] ?(\d{2,3}) ?(?:bpm )?(?= |$)"#) { $0.count == 2 && $0[0] <= $0[1] ? .tempo($0[0]...$0[1]) : nil }
        take(#" (\d{2,3}) ?bpm(?= )"#) { $0.first.map { .tempo($0...$0) } }
        take(#" (?:energy|energia) ?(10|[1-9])(?= )"#) { $0.first.map(Word.energy) }
        take(#" e(10|[1-9])(?= )"#) { $0.first.map(Word.energy) }
        take(#" ([1-5]) ?(?:★|\*|stars?|estrelas?)(?= )"#) { $0.first.map(Word.stars) }
        return words + text.split(separator: " ").map { .text(String($0)) }
    }

    private static func find(_ word: Word, in track: Track) -> Place? {
        switch word {
        case .energy(let level): return track.energy == level ? .number : nil
        case .stars(let least): return track.stars ?? 0 >= least ? .number : nil
        case .tempo(let range): return track.bpm.map(range.contains) == true ? .number : nil
        case .text(let text):
            if let first = [Place.title, .artist].first(where: { track.plain[$0]!.contains { $0.contains(text) } }) { return first }
            if let bpm = track.bpm, String(bpm) == text { return .number }
            if let key = track.key, fold(key) == text || CamelotKey(key).map({ fold($0.shortName) == text }) == true { return .number }
            return [Place.tag, .comment, .about, .file].first { track.plain[$0]!.contains { $0.contains(text) } }
        }
    }

    /// Best first: names before tags, tags before what was written, and the best loved first among equals.
    static func find(_ query: String, in tracks: [Track]) -> [Hit] {
        let words = words(query), whole = fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !words.isEmpty else { return [] }
        var hits: [(hit: Hit, rank: Int, stars: Int, order: Int)] = []
        for (order, track) in tracks.enumerated() {
            let places = words.compactMap { find($0, in: track) }
            guard places.count == words.count, let place = places.max() else { continue }
            let title = track.plain[.title]![0]
            let rank = title.hasPrefix(whole) ? -2 : title.contains(whole) ? -1 : places.map(\.rawValue).reduce(0, +)
            hits.append((Hit(url: track.url, place: place, quote: quote(words, places, track)), rank, track.stars ?? 3, order))
        }
        return hits.sorted { ($0.rank, -$0.stars, $0.order) < ($1.rank, -$1.stars, $1.order) }.map(\.hit)
    }

    private static func quote(_ words: [Word], _ places: [Place], _ track: Track) -> String? {
        for (word, place) in zip(words, places) {
            guard case .text(let text) = word, place == .comment || place == .about else { continue }
            let sources = place == .comment ? track.comments : track.about.map { [$0] } ?? []
            guard let source = sources.first(where: { fold($0).contains(text) }) else { continue }
            return around(text, in: source.replacingOccurrences(of: "\n", with: " "))
        }
        return nil
    }

    /// A few words before what was found, and what follows.
    static func around(_ text: String, in source: String) -> String {
        guard let range = source.range(of: text, options: [.caseInsensitive, .diacriticInsensitive]) else { return source }
        let start = source.index(range.lowerBound, offsetBy: -24, limitedBy: source.startIndex) ?? source.startIndex
        guard start > source.startIndex, let gap = source[start..<range.lowerBound].firstIndex(of: " ") else { return source }
        return "…" + source[source.index(after: gap)...]
    }

    // MARK: What they share

    struct Summary: Equatable, Sendable {
        struct Count: Equatable, Sendable { let name: String; let count: Int }
        var count = 0
        var seconds: Double = 0
        var bpm: ClosedRange<Int>?
        var energy: ClosedRange<Int>?
        /// The most common first.
        var keys: [String] = []
        var genres: [Count] = []
        /// Tags most of them carry, the most telling first.
        var common: [String] = []
        /// How many the artist gave four or five stars.
        var loved = 0
    }

    static func counts(_ names: [String]) -> [Summary.Count] {
        var seen: [String: (count: Int, order: Int)] = [:]
        for (order, name) in names.enumerated() { seen[name, default: (0, order)].count += 1 }
        return seen.sorted { (-$0.value.count, $0.value.order) < (-$1.value.count, $1.value.order) }.map { .init(name: $0.key, count: $0.value.count) }
    }

    static func summary(_ found: [Track], library: [Track]) -> Summary {
        var sum = Summary(count: found.count, seconds: found.compactMap(\.seconds).reduce(0, +))
        let tempos = found.compactMap(\.bpm), energies = found.compactMap(\.energy)
        if let low = tempos.min(), let high = tempos.max() { sum.bpm = low...high }
        if let low = energies.min(), let high = energies.max() { sum.energy = low...high }
        sum.keys = counts(found.compactMap(\.key)).map(\.name)
        sum.genres = counts(found.compactMap(\.genres.first))
        sum.loved = found.filter { $0.stars ?? 0 >= 4 }.count
        let rare = weights(library)
        sum.common = counts(found.flatMap { Set($0.tags).sorted() }).filter { Double($0.count) >= Double(found.count) * 0.6 }
            .sorted { (Double($0.count) * rare[$0.name, default: 0], $1.name) > (Double($1.count) * rare[$1.name, default: 0], $0.name) }.map(\.name)
        return sum
    }

    /// A tag every track has says nothing, a rare one says a lot.
    private static func weights(_ library: [Track]) -> [String: Double] {
        var seen: [String: Int] = [:]
        for track in library { for tag in track.marks { seen[tag, default: 0] += 1 } }
        return seen.mapValues { log(Double(library.count + 1) / Double($0)) }
    }

    struct Alike: Equatable, Sendable {
        let url: URL
        /// What it shares with the ones found.
        let shares: [String]
    }

    /// Other tracks that sound like the ones found: the same genres and tags, near in tempo and energy.
    /// `least` is how much must be shared, from 0 to 1.
    static func alike(_ found: [Track], in library: [Track], limit: Int = 8, least: Double = 0.2) -> [Alike] {
        guard !found.isEmpty, found.count <= 40 else { return [] }
        let taken = Set(found.map(\.url)), rare = weights(library), size = Double(found.count)
        var share: [String: Double] = [:]
        for track in found { for tag in track.marks { share[tag, default: 0] += 1 / size } }
        // A word only they have connects them to nothing.
        let others = library.filter { !taken.contains($0.url) }.reduce(into: Set<String>()) { $0.formUnion($1.marks) }
        share = share.filter { !$0.key.hasPrefix("“") || others.contains($0.key) }
        func middle(_ values: [Int]) -> Double? { values.isEmpty ? nil : Double(values.sorted()[values.count / 2]) }
        let tempo = middle(found.compactMap(\.bpm)), energy = middle(found.compactMap(\.energy))
        // How far apart two tracks are in what was measured, against how much the library varies in it.
        let heard = found.map(\.sound).filter { !$0.isEmpty }, all = library.map(\.sound).filter { !$0.isEmpty }
        let spread = (heard.first ?? []).indices.map { i -> (at: Double, by: Double) in
            let mean = all.reduce(0) { $0 + $1[i] } / Double(all.count)
            return (heard.reduce(0) { $0 + $1[i] } / Double(heard.count), max(0.01, (all.reduce(0) { $0 + pow($1[i] - mean, 2) } / Double(all.count)).squareRoot()))
        }
        // What a track like the average of these would add up to.
        let whole = share.reduce(0) { $0 + $1.value * rare[$1.key, default: 0] }
        guard whole > 0 else { return [] }
        return library.compactMap { track -> (Alike, Double)? in
            guard !taken.contains(track.url) else { return nil }
            let mine = track.marks.filter { share[$0] != nil }
            var score = mine.reduce(0) { $0 + share[$1]! * rare[$1, default: 0] } / whole
            // Tempo, energy and what was measured only order tracks that already share something.
            guard score > 0, score >= least else { return nil }
            if let tempo, let bpm = track.bpm { score += 0.25 * max(0, 1 - abs(Double(bpm) - tempo) / 6) }
            if let energy, let level = track.energy { score += 0.15 * max(0, 1 - abs(Double(level) - energy) / 3) }
            if !track.sound.isEmpty, !spread.isEmpty {
                let far = zip(track.sound, spread).reduce(0) { $0 + pow(($1.0 - $1.1.at) / $1.1.by, 2) } / Double(spread.count)
                score += 0.3 * max(0, 1 - far.squareRoot() / 1.5)
            }
            let shares = mine.sorted { (share[$0]! * rare[$0, default: 0], $1) > (share[$1]! * rare[$1, default: 0], $0) }
            // The short form says nothing new beside the long one.
            let told = shares.filter { tag in !shares.contains { $0 != tag && core($0) == tag } }
            return (Alike(url: track.url, shares: Array(told.prefix(3))), score)
        }
        .sorted { ($0.1, $1.0.url.path) > ($1.1, $0.0.url.path) }.prefix(limit).map(\.0)
    }
}
