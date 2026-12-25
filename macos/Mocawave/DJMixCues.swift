import Foundation

@MainActor
enum DJMixCues {
    struct Track {
        let duration: Double
        let cues: [Cue]
        let grid: BeatGrid?
    }

    struct Pair {
        let outCue: Cue
        let inCue: Cue
        let bars: Int?
    }

    static func suggest(from source: Track, to destination: Track) -> Pair? {
        guard let outCue = marker(.outro, in: source),
              let inCue = marker(.intro, in: destination) else { return nil }

        let bars = [16, 8, 4].first {
            fits($0, after: outCue, in: source) && fits($0, after: inCue, in: destination)
        }
        return Pair(outCue: outCue, inCue: inCue, bars: bars)
    }

    private static func valid(_ cue: Cue, in track: Track) -> Bool {
        track.duration.isFinite && track.duration > 0 &&
            cue.time.isFinite && cue.time >= 0 && cue.time < track.duration &&
            cue.confidence.isFinite && (0...1).contains(cue.confidence) &&
            (cue.isManual || cue.confidence > Cue.suggestionThreshold)
    }

    private static func marker(_ kind: CueKind, in track: Track) -> Cue? {
        track.cues.filter {
            valid($0, in: track) && $0.kind == kind &&
                (kind == .outro ? $0.time >= track.duration / 2 : $0.time < track.duration / 2)
        }.sorted {
            if $0.isManual != $1.isManual { return $0.isManual }
            if $0.confidence != $1.confidence { return $0.confidence > $1.confidence }
            return $0.time < $1.time
        }.first
    }

    private static func fits(_ bars: Int, after cue: Cue, in track: Track) -> Bool {
        guard let grid = track.grid, grid.bpm.isFinite, (30...300).contains(grid.bpm),
              grid.beatsPerBar == 4, grid.downbeat.isFinite else { return false }
        let limit = track.cues.filter {
            valid($0, in: track) && $0.kind != .cue && $0.time > cue.time
        }.map(\.time).min() ?? track.duration

        // Allow only markers already within a quarter beat of an actual bar line.
        let tolerance = grid.beatPeriod / 4
        if let map = grid.downbeats {
            guard !map.isEmpty, map.allSatisfy({ $0.isFinite && $0 >= 0 }),
                  zip(map, map.dropFirst()).allSatisfy({ $0 < $1 }),
                  let index = map.indices.min(by: {
                      abs(map[$0] - cue.time) < abs(map[$1] - cue.time)
                  }),
                  abs(map[index] - cue.time) <= tolerance,
                  bars < map.count - index else { return false }
            return map[index + bars] + max(cue.time - map[index], 0) <= limit
        }

        // Double arithmetic avoids an overflowing Int conversion on malformed grids.
        let index = ((cue.time - grid.downbeat) / grid.barPeriod).rounded()
        let start = grid.downbeat + index * grid.barPeriod
        let end = start + Double(bars) * grid.barPeriod
        return start.isFinite && end.isFinite && end > start &&
            abs(start - cue.time) <= tolerance && end + max(cue.time - start, 0) <= limit
    }
}
