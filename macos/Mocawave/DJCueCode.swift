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
}

/// When things play in a track, heard or measured. Seconds of the file.
nonisolated struct DJTrackParts: Codable, Equatable, Sendable {
    struct Span: Codable, Equatable, Sendable { let from, to: Double }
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
