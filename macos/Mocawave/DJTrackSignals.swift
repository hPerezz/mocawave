import Foundation

/// Energy on one scale everywhere: E1 (calm) to E10 (peak), as the analysis shown in Analyze measures it.
nonisolated struct DJEnergy: Equatable, Sendable {
    let tenths: Int
    /// False while it is only a guess from tempo and density, until the track is analysed.
    let measured: Bool

    /// The analysis wins, then the verified profile. The guess was fitted to 20 tracks that have both.
    init?(measured value: Int?, _ metadata: DJTrackMetadata?) {
        if let value = value ?? metadata?.profile?.energy {
            tenths = min(10, max(1, value))
            measured = true
        } else if let guess = DJSetComposer.energy(metadata) {
            tenths = min(10, max(1, Int((1.5 + 6.5 * guess).rounded())))
            measured = false
        } else { return nil }
    }
}

/// The song's sections as a set needs them: where the drops and breaks are, and how much each one gives.
nonisolated struct DJTrackShape: Equatable, Sendable {
    enum Part: String, Codable, Sendable {
        case intro = "Intro", build = "Build", drop = "Drop", breakdown = "Break", outro = "Outro"
        case verse = "Verse", preChorus = "Pre-chorus", chorus = "Chorus", bridge = "Bridge", solo = "Solo"
    }

    struct Mark: Codable, Equatable, Sendable {
        let part: Part
        let time: Double
    }

    let marks: [Mark]

    func part(at time: Double) -> Part? { marks.last { $0.time <= time }?.part }

    /// 0…1 at a second of the track: the section sets the level, a build climbs to its drop.
    func intensity(at time: Double) -> Double? {
        guard let index = marks.lastIndex(where: { $0.time <= time }) else { return marks.isEmpty ? nil : 0.45 }
        switch marks[index].part {
        case .drop, .chorus: return 1
        case .breakdown, .bridge: return 0.35
        case .verse, .solo: return 0.65
        case .intro, .outro: return 0.5
        case .build, .preChorus:
            guard marks.indices.contains(index + 1) else { return 0.7 }
            let length = max(1, marks[index + 1].time - marks[index].time)
            return 0.5 + 0.4 * (time - marks[index].time) / length
        }
    }

    /// The drop worth landing on midnight: the first one after a break, else the first of all. In a song, its first chorus.
    var mainDrop: Double? {
        for (index, mark) in marks.enumerated() where mark.part == .drop {
            if marks[..<index].contains(where: { $0.part == .breakdown }) { return mark.time }
        }
        return (marks.first { $0.part == .drop } ?? marks.first { $0.part == .chorus })?.time
    }
}
