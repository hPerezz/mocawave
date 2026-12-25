import Foundation

@main
struct Fixture {
    @MainActor
    static func main() {
        func track(_ name: String, _ bpm: Int?, _ key: String?, _ energy: Int? = nil) -> DJNextTrack.Track {
            .init(url: URL(fileURLWithPath: "/fixture/" + name + ".wav"),
                  bpm: bpm, camelot: key, energy: energy)
        }
        let source = track("source", 100, "12A", 5)
        let preceding = track("preceding", 100, "12A")
        let same = track("same", 104, "12A", 5)
        let adjacent = track("adjacent", 100, "1A")
        let relative = track("relative", 100, "12B")
        let invalid = [track("missing", nil, "12A"), track("zero", 0, "12A"),
                       track("bad-key", 100, "13A"), track("unknown-key", 100, nil),
                       track("far", 105, "12A"), track("diagonal", 100, "1B")]
        let ranked = DJNextTrack.suggest(after: source.url,
            tracks: [preceding, source, relative, adjacent, same, source, preceding, same] + invalid)
        precondition(ranked.map(\.url) == [same.url, adjacent.url, relative.url])
        precondition(ranked[0].reason.contains("100 → 104 BPM"))
        precondition(ranked[0].reason.contains("12A → 12A"))
        precondition(ranked[0].reason.contains("energy 5 → 5"))
        precondition(ranked[1].reason.contains("adjacent key"))
        precondition(ranked[2].reason.contains("relative key"))
        precondition(DJNextTrack.suggest(after: preceding.url, tracks: [source]).isEmpty)
        precondition(DJNextTrack.suggest(after: invalid[0].url, tracks: [invalid[0], same]).isEmpty)
        precondition(DJNextTrack.suggest(after: invalid[2].url, tracks: [invalid[2], same]).isEmpty)
        precondition(DJNextTrack.suggest(after: source.url, tracks: [source] + invalid).isEmpty)

        let high = track("high", 100, "12A", 9)
        let unknown = track("unknown", 100, "12A")
        let close = track("close", 100, "12A", 4)
        let tied = track("tied", 100, "12A", 6)
        let slower = track("slower", 99, "12A", 5)
        let ties = DJNextTrack.suggest(after: source.url, tracks: [source, high, unknown, close, tied, slower])
        precondition(ties.map(\.url) == [close.url, unknown.url, tied.url])
        precondition(!ties[1].reason.contains("energy"))
        let invalidEnergy = track("invalid-energy", 100, "12A", 11)
        let lowEnergy = track("low-energy", 100, "12A", 0)
        let energyBounds = DJNextTrack.suggest(after: source.url, tracks: [source, invalidEnergy, lowEnergy])
        precondition(energyBounds.count == 2)
        precondition(energyBounds.allSatisfy { !$0.reason.contains("energy") })
        precondition(DJNextTrack.suggest(after: lowEnergy.url, tracks: [lowEnergy, close])
            .allSatisfy { !$0.reason.contains("energy") })
        print("DJ next track fixture passed")
    }
}
