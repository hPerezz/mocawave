import Foundation

/// What the listening models measured in the sound itself, on this Mac. Kept raw, so the levels can be tuned without measuring again.
nonisolated struct DJSound: Codable, Equatable, Sendable {
    /// 0…1 each: how much singing there is over the track, how present each part is, and how it feels.
    var voice, drums, bass, percussion, aggressive, dark: Double
    /// Which version of the models measured this, and when. nil from before they said so.
    var recipe: String? = nil
    var at: String? = nil

    var measures: [Double] { [voice, drums, bass, percussion, aggressive, dark] }

    /// 1 to 5. The steps split 126 dance tracks into fairly even groups, except vocals, where 1 is a track with next to none.
    /// `low` is measured in the file itself (`DJLoudness.low`), so bass shows even without the listening models.
    static func levels(_ sound: DJSound?, low: Double?) -> [DJLevel] {
        var levels: [DJLevel] = []
        if let sound {
            levels = [DJLevel(name: "Groove", value: step((sound.drums + sound.bass + sound.percussion) / 3, [0.24, 0.31, 0.40, 0.57]),
                              about: "How much drums, bass and percussion carry the track"),
                      DJLevel(name: "Vocals", value: step(sound.voice, [0.06, 0.2, 0.4, 0.6]), about: "How much of the track has singing")]
        }
        // About 1 dB a step: a drop the set warns about (`DJPair.lowDrop`) is always at least one block less.
        if let low {
            levels.append(DJLevel(name: "Bass", value: step(low, [-3.5, -2.2, -1.2, -0.3]), about: "How hard kick and bass press in the drops, with every track at the same volume"))
        }
        return levels
    }

    static func step(_ value: Double, _ stops: [Double]) -> Int { 1 + stops.filter { value >= $0 }.count }
}

nonisolated struct DJLevel: Equatable, Identifiable, Sendable {
    let name: String
    let value: Int
    let about: String
    var id: String { name }
}
