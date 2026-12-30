import Foundation

/// Ranks tracks for one place in a set. Every signal answers one question with a score from 0 to 1 and
/// a short text, and `weights` says how much each one counts: a new signal is one more case, one weight
/// and one function, and nothing else has to change.
nonisolated struct DJMatch: Identifiable, Equatable, Sendable {
    enum Signal: String, CaseIterable, Sendable { case key, tempo, energy, drums, sound, genre, timing, mix }

    struct Reading: Equatable, Sendable {
        let score: Double
        let text: String
        /// Good enough to point out to the artist.
        var fits: Bool { score >= 0.75 }
    }

    struct Track: Sendable {
        let url: URL
        let metadata: DJTrackMetadata
        var groove: DJGroove? = nil
        /// 1–10 and our style, as Analyze shows them.
        var energy: Int? = nil
        var style: String? = nil
        /// What it would fight over with a neighbour: low end, leads, feel.
        var pair: DJPair.Side? = nil
        /// What the DJ gave it, 1 to 5.
        var stars: Int? = nil

        /// 0 calm … 1 peak.
        var level: Double? { energy.map { Double($0) / 10 } ?? DJSetComposer.energy(metadata) }
    }

    /// The place being filled: who plays before and after, and what is there now (nil when a track is being added).
    struct Place: Sendable {
        let current: Track?
        let previous: Track?
        let next: Track?
        /// The mixes the DJ already judged.
        var mixes = DJMixBook()
        /// What the new track should sound like: the one it replaces, or the two it goes between.
        var models: [Track] { current.map { [$0] } ?? [previous, next].compactMap { $0 } }
    }

    static let weights: [Signal: Double] = [.key: 3, .tempo: 3, .energy: 2.5, .drums: 2, .sound: 1, .genre: 1, .timing: 1, .mix: 2.5]

    /// Taste tips the scale between tracks that fit about as well. It never makes a bad mix look good.
    static func taste(_ stars: Int?) -> Double {
        switch stars {
        case 5: return 1.08
        case 4: return 1.04
        case 2: return 0.9
        case 1: return 0.75
        default: return 1
        }
    }

    private static func sides(_ track: Track, _ place: Place) -> [(Track, Track)] {
        [place.previous.map { ($0, track) }, place.next.map { (track, $0) }].compactMap { $0 }
    }

    /// A mix the DJ approved goes up the list, and so does a song they connected. One they turned down goes to the end.
    private static func heard(_ track: Track, _ place: Place) -> Double {
        sides(track, place).reduce(1) { $0 * (place.mixes[$1.0.url, $1.1.url]?.works.map { $0 ? 1.2 : 0.4 } ?? (place.mixes.linked($1.0.url, $1.1.url) ? 1.15 : 1)) }
    }

    let url: URL
    let score: Double
    let readings: [Signal: Reading]
    var id: URL { url }

    /// `drift` gives how far, in seconds, the set would miss its marks with that track in place.
    static func rank(_ candidates: [Track], for place: Place, drift: (Track) -> Double?) -> [DJMatch] {
        candidates.map { candidate in
            var readings: [Signal: Reading] = [:]
            for signal in Signal.allCases { readings[signal] = read(signal, candidate, place, drift: drift) }
            let known = readings.reduce(0) { $0 + weights[$1.key, default: 0] }
            let total = readings.reduce(0) { $0 + weights[$1.key, default: 0] * $1.value.score }
            // What could not be measured lowers confidence a little instead of counting as a mismatch.
            let coverage = known / weights.values.reduce(0, +)
            let score = known > 0 ? min(1, total / known * (0.8 + 0.2 * coverage) * taste(candidate.stars) * heard(candidate, place)) : 0
            return DJMatch(url: candidate.url, score: score, readings: readings)
        }
        .sorted { ($1.score, $0.url.path) < ($0.score, $1.url.path) }
    }

    private static func read(_ signal: Signal, _ track: Track, _ place: Place, drift: (Track) -> Double?) -> Reading? {
        switch signal {
        case .key: return key(track, place)
        case .tempo: return tempo(track, place)
        case .energy: return energy(track, place)
        case .drums: return drums(track, place)
        case .sound: return sound(track, place)
        case .genre: return genre(track, place)
        case .mix: return mix(track, place)
        case .timing:
            return drift(track).map { seconds in
                Reading(score: max(0, 1 - seconds / 120), text: seconds == 0 ? String(localized: "keeps the set on time") : "moves the set by \(Int(seconds.rounded()))s")
            }
        }
    }

    /// Both mixes matter, and the worse one is what the floor hears.
    private static func both(_ scores: [Double]) -> Double? {
        guard let worst = scores.min() else { return nil }
        return (scores.reduce(0, +) / Double(scores.count) + worst) / 2
    }

    private static func key(_ track: Track, _ place: Place) -> Reading? {
        func code(_ track: Track?) -> CamelotKey? { track?.metadata.key.flatMap { CamelotKey($0) } }
        guard let mine = code(track) else { return nil }
        let pairs = [code(place.previous).map { ($0, mine) }, code(place.next).map { (mine, $0) }].compactMap { $0 }
        let scores = pairs.map { pair -> Double in
            switch CamelotRelation(from: pair.0, to: pair.1) {
            case .same: return 1
            case .adjacent: return 0.95
            case .relative: return 0.9
            case .diagonal: return 0.7
            case .energyBoost: return 0.6
            case .semitone: return 0.4
            case .clash: return 0.05
            }
        }
        return both(scores).map { Reading(score: $0, text: around(place, mine.shown) { code($0)?.shown }) }
    }

    private static func tempo(_ track: Track, _ place: Place) -> Reading? {
        guard let mine = track.metadata.bpm, mine > 0 else { return nil }
        let scores = [place.previous, place.next].compactMap { $0?.metadata.bpm }.filter { $0 > 0 }.map { other -> Double in
            let change = [0.5, 1, 2].map { abs(Double(mine) * $0 / Double(other) - 1) }.min()!
            return min(1, max(0, 1 - (change - 0.015) / 0.075))
        }
        return both(scores).map { Reading(score: $0, text: around(place, "\(mine)") { $0?.metadata.bpm.map(String.init) } + " BPM") }
    }

    private static func energy(_ track: Track, _ place: Place) -> Reading? {
        let levels = place.models.compactMap(\.level)
        guard let mine = track.level, !levels.isEmpty else { return nil }
        let gap = mine - levels.reduce(0, +) / Double(levels.count)
        let text = abs(gap) < 0.07 ? String(localized: "same energy") : gap > 0 ? String(localized: "more energy") : String(localized: "less energy")
        return Reading(score: max(0, 1 - abs(gap) / 0.35), text: text)
    }

    private static func drums(_ track: Track, _ place: Place) -> Reading? {
        guard let mine = track.groove else { return nil }
        let scores = [place.previous, place.current, place.next].compactMap { $0?.groove?.similarity(to: mine) }
        guard !scores.isEmpty else { return nil }
        // Measured on real sets, unrelated house tracks sit near 0.5 and close grooves above 0.7.
        let score = min(1, max(0, (scores.reduce(0, +) / Double(scores.count) - 0.4) / 0.4))
        let text = score >= 0.75 ? String(localized: "similar groove") : String(localized: "different groove")
        return Reading(score: score, text: mine.isFourOnFloor ? "4×4 kick, " + text : text)
    }

    private static func sound(_ track: Track, _ place: Place) -> Reading? {
        let models = place.models.compactMap(\.metadata.traits)
        guard let a = track.metadata.traits, !models.isEmpty else { return nil }
        let bass = a.bass - models.map(\.bass).reduce(0, +) / Double(models.count)
        let bright = a.brightness - models.map(\.brightness).reduce(0, +) / Double(models.count)
        let score = max(0, 1 - (abs(bass) + abs(bright)) / 0.6)
        let text = score >= 0.75 ? String(localized: "similar tone") : abs(bass) > abs(bright) ? (bass > 0 ? String(localized: "heavier bass") : String(localized: "lighter bass")) : (bright > 0 ? String(localized: "brighter") : String(localized: "darker"))
        return Reading(score: score, text: text)
    }

    private static func mix(_ track: Track, _ place: Place) -> Reading? {
        var known = false
        let rubs = sides(track, place).flatMap { a, b in
            place.mixes.rubs(a.url, b.url) {
                guard let x = a.pair, let y = b.pair else { return [] }
                known = true
                return DJPair.rubs(x, y)
            }
        }
        guard known || !rubs.isEmpty else { return nil }
        return Reading(score: min(1, max(0, 1 - rubs.reduce(0) { $0 + $1.cost })), text: rubs.map(\.text).joined(separator: ", "))
    }

    /// Between two styles, following either one is fine.
    private static func genre(_ track: Track, _ place: Place) -> Reading? {
        place.models.compactMap { genre(track, like: $0) }.max { $0.score < $1.score }
    }

    private static func genre(_ track: Track, like model: Track) -> Reading? {
        func words(_ track: Track) -> Set<String> {
            let text = track.metadata.profile?.genre ?? track.metadata.fileGenre ?? ""
            return Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
                .subtracting(["music", "and", "other", "dance", "electronic", "electronica"])
        }
        if let mine = track.style, let now = model.style {
            let near = DJTag.family(mine) == DJTag.family(now)
            return Reading(score: mine == now ? 1 : near ? 0.75 : 0.2,
                           text: mine == now ? String(localized: "same style, \(mine)") : near ? String(localized: "close style, \(mine)") : String(localized: "\(mine), not \(now)"))
        }
        let a = words(track), b = words(model)
        guard !a.isEmpty, !b.isEmpty else { return nil }
        let score = Double(a.intersection(b).count) / Double(min(a.count, b.count))
        return Reading(score: score, text: score >= 0.75 ? String(localized: "same genre") : track.metadata.profile?.genre ?? track.metadata.fileGenre ?? "")
    }

    private static func around(_ place: Place, _ mine: String, _ value: (Track?) -> String?) -> String {
        [value(place.previous), mine, value(place.next)].compactMap { $0 }.joined(separator: " → ")
    }
}
