import Foundation

/// What two neighbours would fight over in a mix, beyond tempo and key: the low end, two leads at once, a change of
/// feel. Each rule comes from a mix that went wrong in front of the speakers, and says why in words.
nonisolated enum DJPair {
    struct Side: Sendable {
        /// Our main genre.
        var style: String? = nil
        var sound: DJSound? = nil
        /// "none", "some" or "lead", and what was heard.
        var vocals: String? = nil
        var traits: [String] = []
        /// Kick and bass against the whole track, in dB.
        var low: Double? = nil
        var parts: DJTrackParts? = nil

        var groove: Double? { sound.map { ($0.drums + $0.bass + $0.percussion) / 3 } }
        var hasSolo: Bool { parts.map { !$0.solo.isEmpty } ?? traits.contains { trait in
            ["sax", "trumpet", "solo"].contains { trait.localizedCaseInsensitiveContains($0) } } }
    }

    /// Less than this between two tracks at the same volume is not heard as a drop.
    static let lowDrop = 1.8
    /// Leads together for less than this pass as a handover.
    static let together = 4.0

    static func rubs(_ a: Side, _ b: Side, mix: DJMix? = nil, length: Double? = nil) -> [DJRub] {
        var found: [DJRub] = []
        if let was = a.low, let now = b.low, was - now >= lowDrop {
            let drop = String(format: "%.0f", was - now)
            found.append(.init(hard: was - now >= 3, text: String(localized: "kick and bass drop \(drop) dB")))
        }
        if let was = a.style, let now = b.style, DJTag.family(was) != DJTag.family(now),
           let from = a.groove, let to = b.groove, abs(from - to) >= 0.3 {
            found.append(.init(hard: false, text: String(localized: "different feel, \(was) → \(now)")))
        }
        if let lead = leads(a, b, mix: mix, length: length) { found.append(lead) }
        return found
    }

    /// Two leads over each other. Measured when both tracks were taken apart and the mix is known; otherwise a warning to listen for.
    private static func leads(_ a: Side, _ b: Side, mix: DJMix?, length: Double?) -> DJRub? {
        if let mine = a.parts, let next = b.parts, mine.found, next.found, let mix, let length {
            // Seconds of the mix, counted from where the next track comes in.
            func inMix(_ spans: [DJTrackParts.Span], from zero: Double) -> [(Double, Double)] {
                spans.map { (max(0, $0.from - zero), min(length - mix.out, $0.to - zero)) }.filter { $0.1 > $0.0 }
            }
            func shared(_ x: [(Double, Double)], _ y: [(Double, Double)]) -> Double {
                x.reduce(0) { sum, s in sum + y.reduce(0) { $0 + max(0, min(s.1, $1.1) - max(s.0, $1.0)) } }
            }
            let voice = inMix(mine.voice, from: mix.out), solo = inMix(mine.solo, from: mix.out)
            let newVoice = inMix(next.voice, from: mix.into), newSolo = inMix(next.solo, from: mix.into)
            let cases = [(shared(voice, newVoice), String(localized: "two vocals at once")),
                         (shared(solo, newVoice), String(localized: "vocal over the solo")),
                         (shared(voice, newSolo), String(localized: "solo over the vocal")),
                         (shared(solo, newSolo), String(localized: "two solos at once"))]
            guard let worst = cases.max(by: { $0.0 < $1.0 }), worst.0 >= together else { return nil }
            return .init(hard: worst.0 >= 12, text: worst.1 + " · \(Int(worst.0.rounded()))s")
        }
        guard a.hasSolo && b.vocals == "lead" || b.hasSolo && a.vocals == "lead" else { return nil }
        return .init(hard: false, text: String(localized: "a solo next to a vocal, keep them apart"))
    }
}

/// What the DJ heard when one track went into another. Only in that order: B into A is another mix.
nonisolated struct DJMixOpinion: Codable, Equatable, Sendable {
    var works: Bool?
    var comment: String?
    var at: Date?

    var isEmpty: Bool { works == nil && comment == nil }

    func cleaned() -> DJMixOpinion {
        let text = String((comment ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(2_000))
        return .init(works: works, comment: text.isEmpty ? nil : text, at: at)
    }
}

/// Two songs the DJ feels belong together, in any order. A hunch, not a judged mix: `DJMixOpinion` is for those.
nonisolated struct DJLink: Codable, Equatable, Sendable {
    let a: String
    let b: String
    var at: Date?
}

/// Every mix the DJ judged, by song, so it holds for any file of it and in any set. An ear beats a measurement.
nonisolated struct DJMixBook: Equatable, Sendable {
    typealias Saved = [String: [String: DJMixOpinion]]
    private var said: Saved = [:]
    private var shown: [String: String] = [:]
    /// The songs that go well with each one, the first connected first.
    private var near: [String: [String]] = [:]

    init(_ saved: Saved = [:], links: [DJLink] = [], copies: [URL: URL] = [:]) {
        for (copy, song) in copies { shown[copy.path] = song.path }
        for link in links {
            let (a, b) = (shown[link.a] ?? link.a, shown[link.b] ?? link.b)
            guard a != b, near[a]?.contains(b) != true else { continue }
            near[a, default: []].append(b)
            near[b, default: []].append(a)
        }
        for (a, others) in saved {
            for (b, opinion) in others {
                let (from, to) = (shown[a] ?? a, shown[b] ?? b)
                if let known = said[from]?[to], known.at ?? .distantPast > opinion.at ?? .distantPast { continue }
                said[from, default: [:]][to] = opinion
            }
        }
    }

    subscript(a: URL, b: URL) -> DJMixOpinion? { said[shown[a.path] ?? a.path]?[shown[b.path] ?? b.path] }

    func partners(_ url: URL) -> [String] { near[shown[url.path] ?? url.path] ?? [] }

    func linked(_ a: URL, _ b: URL) -> Bool { partners(a).contains(shown[b.path] ?? b.path) }

    /// Every connection once.
    var links: [(a: String, b: String)] { near.flatMap { a, others in others.filter { a < $0 }.map { (a, $0) } }.sorted { ($0.0, $0.1) < ($1.0, $1.1) } }

    var all: [(from: String, to: String, opinion: DJMixOpinion)] {
        said.flatMap { a, others in others.map { (a, $0.key, $0.value) } }.sorted { ($0.from, $0.to) < ($1.from, $1.to) }
    }

    /// What rubs between two tracks, once the DJ had a say.
    func rubs(_ a: URL, _ b: URL, measured: () -> [DJRub]) -> [DJRub] {
        switch self[a, b]?.works {
        case true?: return [.init(hard: false, text: String(localized: "you said this mix works"), said: true)]
        case false?: return [.init(hard: true, text: String(localized: "you said this mix does not work"), said: false)] + measured()
        case nil: return measured() + (linked(a, b) ? [.init(hard: false, text: String(localized: "you connected these two"), liked: true)] : [])
        }
    }
}
