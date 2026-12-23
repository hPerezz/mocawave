import Foundation

nonisolated enum DJTimedSet {
    struct Entry: Sendable {
        let url: URL
        let start: Double
        let duration: Double
        /// Seconds shared with the preceding track.
        let overlap: Double
        /// Where to start the track, and where the next one comes in, in its own seconds.
        var cueIn = 0.0
        var cueOut: Double? = nil
        /// Bars of the mix that starts at `cueOut`, and whether each side's "1" can be trusted.
        var bars: Int? = nil
        var sureIn = true
        var sureOut = true
    }

    static func displayedOverlap(_ seconds: Double) -> String {
        formattedOverlap(seconds) + " s"
    }

    private static func formattedOverlap(_ seconds: Double) -> String {
        String(format: "%.1f", seconds)
    }

    static func needsRehearsal(_ entry: Entry, at index: Int) -> Bool {
        guard index > 0 else { return false }
        // Use the same displayed precision as the planner's overlap column.
        return Double(formattedOverlap(entry.overlap)).map { $0 < 10 } ?? false
    }

    enum PlanningError: LocalizedError {
        case invalid(String)
        case coverage(String)

        var errorDescription: String? {
            switch self {
            case .invalid(let message), .coverage(let message): return message
            }
        }
    }

    private struct Track {
        let url: URL
        let duration: Double
    }

    private struct Selection {
        let tracks: [Track]
        let overlaps: [Double]
        let score: Double
    }

    private static func limit(_ lhs: Track, _ rhs: Track) -> Double {
        min(60, 0.35 * min(lhs.duration, rhs.duration))
    }

    private static func selection(_ tracks: [Track], boundary: Track?, length: Double, firstOverlapLimit: Double? = nil) -> Selection? {
        let total = tracks.reduce(0) { $0 + $1.duration }
        let adjacent = boundary.map { tracks + [$0] } ?? tracks
        var caps = zip(adjacent, adjacent.dropFirst()).map(limit)
        if let firstOverlapLimit, !caps.isEmpty {
            caps[0] = min(caps[0], firstOverlapLimit)
        }
        let excess = total - length
        let tolerance = 1e-7
        guard excess >= -tolerance, excess <= caps.reduce(0, +) + tolerance else { return nil }
                // Equalize deviation from the preferred overlap, subject to individual limits.
        var low = 0.0
        var high = 60.0
        for _ in 0..<48 {
            let middle = (low + high) / 2
            if caps.reduce(0, { $0 + min(middle, $1) }) < excess {
                low = middle
            } else {
                high = middle
            }
        }
        let overlaps = caps.map { min((low + high) / 2, $0) }
        let score = overlaps.reduce(0) { $0 + pow($1 - 20, 2) } / Double(max(1, overlaps.count))
        return Selection(tracks: tracks, overlaps: overlaps, score: score)
    }

    private static func choose(_ tracks: [Track], boundary: Track?, length: Double) -> Selection? {
        if let full = selection(tracks, boundary: boundary, length: length) {
            return full
        }
        var best: Selection?
        // Prefer ordered runs. The search also permits a late anchor to use a
        // shorter run of tracks from anywhere in the preceding playlist.
        for first in tracks.indices {
            var run: [Track] = []
            var total = 0.0
            var cap = 0.0
            for last in first..<tracks.count {
                let track = tracks[last]
                if let previous = run.last { cap += limit(previous, track) }
                run.append(track)
                total += track.duration
                if total < length { continue }
                let boundaryCap = boundary.map { limit(track, $0) } ?? 0
                if total - cap - boundaryCap > length + 1e-7 { break }
                guard let candidate = selection(run, boundary: boundary, length: length) else { continue }
                if best == nil || candidate.score < best!.score {
                    best = candidate
                }
            }
        }
        return best
    }

    static func plan(urls: [URL], durations: [URL: Double], target: Double, anchor: URL?,
                     impact: Double, at: Double) throws -> [Entry] {
        guard target.isFinite, target > 0 else {
            throw PlanningError.invalid("Enter a positive set duration.")
        }
        let tracks = try urls.map { url -> Track in
            guard let duration = durations[url], duration.isFinite, duration > 0 else {
                throw PlanningError.invalid("Analyze the duration of \(url.lastPathComponent) before planning the set.")
            }
            return Track(url: url, duration: duration)
        }

        func entries(_ selected: Selection, start: Double) -> [Entry] {
            var time = start
            return selected.tracks.enumerated().map { index, track in
                let overlap = index == 0 ? 0 : selected.overlaps[index - 1]
                time -= overlap
                let entry = Entry(url: track.url, start: time, duration: track.duration, overlap: overlap)
                time += track.duration
                return entry
            }
        }

        guard let anchor else {
            guard let selected = choose(tracks, boundary: nil, length: target) else {
                throw PlanningError.coverage("The playlist cannot fill the requested duration within the available overlaps. Add tracks or adjust the duration.")
            }
            return entries(selected, start: 0)
        }
        guard let index = tracks.firstIndex(where: { $0.url == anchor }) else {
            throw PlanningError.invalid("Choose an anchor track from the current playlist.")
        }
        let track = tracks[index]
        let anchorStart = at - impact
        guard impact.isFinite, at.isFinite, impact >= 0, impact < track.duration,
              anchorStart >= 0, anchorStart + track.duration <= target + 1e-7 else {
            throw PlanningError.invalid("Choose an impact within the anchor and a time that lets the full anchor fit into the set.")
        }
        guard let before = choose(Array(tracks[..<index]), boundary: track, length: anchorStart) else {
            throw PlanningError.coverage("Add or rearrange tracks before the anchor, or choose a different impact time.")
        }
        // Include the anchor in the second selection so its outgoing overlap
        // participates in the same duration calculation as the remaining tracks.
        let tail = Array(tracks[index...])
        let remaining = target - anchorStart
        let outgoingLimit = track.duration - impact
        var after = selection(tail, boundary: nil, length: remaining, firstOverlapLimit: outgoingLimit)
        if after == nil {
            var total = 0.0
            var capacity = 0.0
            for end in index..<tracks.count {
                total += tracks[end].duration
                if end > index {
                    let cap = limit(tracks[end - 1], tracks[end])
                    capacity += end == index + 1 ? min(cap, outgoingLimit) : cap
                }
                if total - capacity > remaining + 1e-7 { break }
                if total < remaining - 1e-7 { continue }
                if let candidate = selection(Array(tracks[index...end]), boundary: nil, length: remaining, firstOverlapLimit: outgoingLimit),
                   after == nil || candidate.score < after!.score {
                    after = candidate
                }
            }
        }
        guard let after else {
            throw PlanningError.coverage("Add or rearrange tracks after the anchor, or shorten the requested set duration.")
        }
        var result = entries(before, start: 0)
        var tailEntries = entries(after, start: anchorStart)
        tailEntries[0] = Entry(url: track.url, start: anchorStart, duration: track.duration,
                               overlap: before.overlaps.last ?? 0)
        result.append(contentsOf: tailEntries)
        return result
    }
}
