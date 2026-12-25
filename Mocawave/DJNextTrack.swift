import Foundation

@MainActor
enum DJNextTrack {
    struct Track {
        let url: URL
        let bpm: Int?
        let camelot: String?
        let energy: Int?
    }

    struct Suggestion {
        let url: URL
        let reason: String
    }

    private struct Candidate {
        let suggestion: Suggestion
        let relation: CamelotRelation
        let tempoGap: Double
        let energyGap: Double?
        let order: Int
    }

    static func suggest(after: URL, tracks: [Track]) -> [Suggestion] {
        guard after.isFileURL,
              let index = tracks.firstIndex(where: { $0.url == after }),
              let bpm = tracks[index].bpm, bpm > 0,
              let key = tracks[index].camelot.flatMap({ CamelotKey($0) }) else { return [] }
        let energy = tracks[index].energy
        var seen = Set(tracks[...index].map(\.url))
        var candidates: [Candidate] = []

        for (order, track) in tracks.dropFirst(index + 1).enumerated() {
            guard track.url.isFileURL, seen.insert(track.url).inserted,
                  let nextBPM = track.bpm, nextBPM > 0,
                  let nextKey = track.camelot.flatMap({ CamelotKey($0) }) else { continue }
            let tempoGap = abs(Double(nextBPM) - Double(bpm))
            guard tempoGap / Double(bpm) <= 0.04 else { continue }
            let relation = CamelotRelation(from: key, to: nextKey)
            let harmony: String
            switch relation {
            case .same: harmony = "same key"
            case .adjacent: harmony = "adjacent key"
            case .relative: harmony = "relative key"
            default: continue
            }

            var reason = "\(bpm) → \(nextBPM) BPM · \(key.shown) → \(nextKey.shown) (\(harmony))"
            var energyGap: Double?
            if let energy, (1...10).contains(energy),
               let nextEnergy = track.energy, (1...10).contains(nextEnergy) {
                energyGap = abs(Double(nextEnergy) - Double(energy))
                reason += " · energy \(energy) → \(nextEnergy)"
            }
            candidates.append(Candidate(suggestion: Suggestion(url: track.url, reason: reason),
                                        relation: relation, tempoGap: tempoGap,
                                        energyGap: energyGap, order: order))
        }

        // Prefer stronger harmonic relations, then smaller tempo changes.
        // Within each exact tie, energy only reorders slots occupied by known energies.
        // Unknown energies retain their original place in manual order.
        candidates.sort { ($0.relation, $0.tempoGap, $0.order) < ($1.relation, $1.tempoGap, $1.order) }
        var start = 0
        while start < candidates.count {
            let first = candidates[start]
            let end = candidates[start...].firstIndex {
                $0.relation != first.relation || $0.tempoGap != first.tempoGap
            } ?? candidates.endIndex
            let comparable = (start..<end).filter { candidates[$0].energyGap != nil }
            let ranked = comparable.map { candidates[$0] }.sorted {
                ($0.energyGap!, $0.order) < ($1.energyGap!, $1.order)
            }
            for (slot, candidate) in zip(comparable, ranked) {
                candidates[slot] = candidate
            }
            start = end
        }
        return candidates.prefix(3).map(\.suggestion)
    }
}
