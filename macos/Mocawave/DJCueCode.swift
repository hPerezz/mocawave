import Foundation

/// What each hot cue means. Every track uses the same letters and colours, so the pads read alike all night.
/// A letter whose moment a track does not have stays empty; the others never move up to fill it.
nonisolated enum DJCueCode: Int, CaseIterable, Sendable {
    case enter, kick, voice, voiceEnds, solo, soloEnds, breakdown, leave

    var letter: String { String(UnicodeScalar(UInt8(65 + rawValue))) }

    /// Short: a player shows about a dozen characters.
    var name: String {
        switch self {
        case .enter: return "IN"
        case .kick: return "KICK"
        case .voice: return "VOX IN"
        case .voiceEnds: return "VOX OUT"
        case .solo: return "SOLO IN"
        case .soloEnds: return "SOLO OUT"
        case .breakdown: return "BREAK"
        case .leave: return "OUT"
        }
    }

    /// What the letter is for, on screen.
    var meaning: String {
        switch self {
        case .enter: return String(localized: "Start here")
        case .kick: return String(localized: "Kick starts")
        case .voice: return String(localized: "Vocal starts")
        case .voiceEnds: return String(localized: "Vocal is over")
        case .solo: return String(localized: "Solo starts")
        case .soloEnds: return String(localized: "Solo is over")
        case .breakdown: return String(localized: "First break")
        case .leave: return String(localized: "Bring in the next")
        }
    }

    /// Green goes in, red goes out. The same hue, lighter then darker, opens and closes a voice or a solo.
    var colour: (red: Int, green: Int, blue: Int) {
        switch self {
        case .enter: return (40, 226, 20)
        case .kick: return (195, 175, 4)
        case .voice: return (222, 68, 207)
        case .voiceEnds: return (180, 50, 255)
        case .solo: return (80, 180, 255)
        case .soloEnds: return (48, 90, 255)
        case .breakdown: return (224, 100, 27)
        case .leave: return (230, 40, 40)
        }
    }
}

nonisolated struct DJHotCue: Equatable, Sendable {
    let code: DJCueCode
    let time: Double
    var label: String? = nil
    var confidence: DJCueConfidence = .high
}

nonisolated enum DJCueConfidence: String, Codable, Sendable {
    case low, medium, high

    func label(_ name: String) -> String { self == .medium ? name + " ?" : name }
}

/// When things play in a track, heard or measured. Seconds of the file.
nonisolated struct DJTrackParts: Codable, Equatable, Sendable {
    struct Span: Codable, Equatable, Sendable {
        let from, to: Double
        var confidence: DJCueConfidence? = nil
    }
    var voice: [Span] = []
    /// A lead instrument that would fight a voice: sax, guitar.
    var solo: [Span] = []
    /// The first beat of the kick, for tracks that start without one.
    var kick: Double? = nil
    /// Kick and bass against the whole track, in dB. Two tracks set to the same volume differ by this much below.
    var low: Double? = nil

    /// Someone looked for voices and solos, so none here means it has none.
    var searched: Bool?
    /// Which version of the listening found the voices and solos, and when. nil from before it said so.
    var recipe: String? = nil
    var at: String? = nil
    var found: Bool { searched == true || !voice.isEmpty || !solo.isEmpty }

    /// Seconds per bar, measured on the kick.
    var bar: Double?

    // Populated on a copy at read time. Never freeze a user's grid into the saved Astra timestamps.
    var grid: Grid?
    var stemVoice: [Span]?
    var drumKick: Double?

    struct Grid: Codable, Equatable, Sendable {
        let lines: [Double]
        let period: Double
        let sure: Bool

        /// Use real downbeats inside a tempo map. Extrapolate only beyond its ends.
        func snap(_ time: Double, _ code: DJCueCode) -> Double? {
            guard time.isFinite, time >= 0, period.isFinite, period > 0.5,
                  let first = lines.first, let last = lines.last, first.isFinite, last.isFinite else { return nil }
            let lower, upper: Double
            if time < first || time >= last {
                let anchor = time < first ? first : last
                let previous = floor((time - anchor) / period)
                lower = anchor + previous * period
                upper = anchor + (previous + 1) * period
            } else {
                guard let i = lines.firstIndex(where: { $0 > time }), i > 0 else { return nil }
                lower = lines[i - 1]
                upper = lines[i]
            }
            // A timestamp exactly on the line stays there even with floating point noise.
            if abs(time - lower) < 0.000001 || abs(time - upper) < 0.000001 { return time }
            switch code {
            case .voice, .solo: return max(0, lower)
            case .voiceEnds, .soloEnds: return upper
            case .breakdown: return max(0, time - lower <= upper - time ? lower : upper)
            default: return time
            }
        }
    }

    struct Point: Sendable {
        let cue: DJHotCue
        let hot: Bool
    }

    /// The DJ hears one opening and one closing pad per part. Memory cues also cover inner passages.
    func passageCues(duration: Double) -> [Point] {
        var result: [Point] = []
        for (heard, open, close) in [(voice, DJCueCode.voice, DJCueCode.voiceEnds), (solo, .solo, .soloEnds)] {
            let measured = open == .voice ? stemVoice : nil
            let source = measured.flatMap { $0.isEmpty ? nil : $0 } ?? heard
            let valid = source.filter { $0.from >= 0 && $0.from < duration && $0.to.isFinite && $0.to > $0.from }
                .sorted { $0.from < $1.from }
            let long = valid.filter { $0.to - $0.from >= 6 }
            let spans = long.isEmpty ? valid : long
            for index in spans.indices where index < 2 || index == spans.count - 1 {
                let span = spans[index]
                for code in [open, close] {
                    let starts = code == open
                    let time = starts ? span.from : span.to
                    let hot = starts ? index == 0 : index == spans.count - 1
                    var target = grid?.snap(time, code) ?? time
                    var confidence = span.confidence ?? .medium
                    if let measured {
                        // Prefer measured boundaries. An adjacent-bar disagreement widens the safe mix window.
                        let edges = heard.filter { $0.confidence != .low }.map { starts ? $0.from : $0.to }
                        let edge = hot ? (starts ? edges.min() : edges.max()) : edges.min { abs($0 - time) < abs($1 - time) }
                        if !measured.isEmpty, let edge, let grid, let other = grid.snap(edge, code) {
                            if abs(target - other) > grid.period * 1.5 { confidence = .low }
                            else if abs(target - other) > 0.001 {
                                confidence = .medium
                                target = starts ? min(target, other) : max(target, other)
                            }
                        } else if confidence == .high { confidence = .medium }
                    }
                    if grid == nil || target >= duration || !target.isFinite { confidence = .low }
                    else if grid?.sure != true && confidence == .high { confidence = .medium }
                    let cue = DJHotCue(code: code, time: target, label: confidence.label(code.name), confidence: confidence)
                    result.append(.init(cue: cue, hot: hot))
                }
            }
        }
        return result
    }

    /// In an intro with no beat there is nothing to count by, so whole bars before the first kick, near the time asked for.
    func onBar(_ time: Double) -> Double? {
        guard let kick, let bar, bar > 0.5, kick > time + 1 else { return nil }
        // In fours when there is room, the way a mix is counted.
        for step in [bar * 4, bar] {
            let count = min(((kick - time) / step).rounded(), (kick / step).rounded(.down))
            if count > 0 { return kick - count * step }
        }
        return nil
    }

    /// By file path. Missing or unreadable means nothing was measured yet.
    static func saved(in folder: URL) -> [URL: DJTrackParts] {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("DJParts.json")),
              let found = try? JSONDecoder().decode([String: DJTrackParts].self, from: data) else { return [:] }
        return Dictionary(found.map { (URL(fileURLWithPath: $0.key).standardizedFileURL, $0.value) }) { first, _ in first }
    }
}
