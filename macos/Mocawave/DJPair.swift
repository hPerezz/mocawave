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
