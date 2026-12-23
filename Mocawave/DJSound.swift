import Foundation

/// What the listening models measured in the sound itself, on this Mac. Kept raw, so the levels can be tuned without measuring again.
nonisolated struct DJSound: Codable, Equatable, Sendable {
    /// 0…1 each: how much singing there is over the track, how present each part is, and how it feels.
    var voice, drums, bass, percussion, aggressive, dark: Double

    /// 1 to 5. The steps split 126 dance tracks into fairly even groups, except vocals, where 1 is a track with next to none.
    var levels: [DJLevel] {
        [DJLevel(name: "Groove", value: Self.step((drums + bass + percussion) / 3, [0.24, 0.31, 0.40, 0.57]),
                 about: "How much drums, bass and percussion carry the track"),
         DJLevel(name: "Vocals", value: Self.step(voice, [0.06, 0.2, 0.4, 0.6]), about: "How much of the track has singing"),
         DJLevel(name: "Dark", value: Self.step(dark + 0.25 * min(aggressive, 0.4), [0.528, 0.547, 0.569, 0.605]), about: "How dark and heavy it feels")]
    }

    static func step(_ value: Double, _ stops: [Double]) -> Int { 1 + stops.filter { value >= $0 }.count }
}

nonisolated struct DJLevel: Equatable, Identifiable, Sendable {
    let name: String
    let value: Int
    let about: String
    var id: String { name }
}
