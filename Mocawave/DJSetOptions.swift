import Foundation

nonisolated enum DJSetOptions {
    static func generate(sources: [[URL]], metadata: [URL: DJTrackMetadata], target: Double,
                         anchor: URL?, impact: Double, at: Double) -> [[URL]] {
        var seen = Set<URL>()
        let original = sources.flatMap { $0 }.filter { seen.insert($0).inserted }
        var interleaved: [URL] = []
        seen.removeAll()
        var active = sources.filter { !$0.isEmpty }
        var index = 0
        while !active.isEmpty {
            for source in active {
                let url = source[index]
                if seen.insert(url).inserted { interleaved.append(url) }
            }
            index += 1
            active.removeAll { $0.count <= index }
        }

        // Limit transition ranking and timed searches; retain the complete source
        // order as a fallback if this working pool cannot form a timed set.
        let poolLimit = 500
        func workingPool(_ order: [URL]) -> [URL] {
            var pool = Array(order.prefix(poolLimit))
            if let anchor, order.contains(anchor), !pool.contains(anchor) {
                pool.append(anchor)
            }
            return pool
        }

        let sonicPool = workingPool(interleaved)
        let sonic = DJSonicOrder.arrange(sonicPool, metadata: metadata, seed: nil)
        let energy = sonicPool.enumerated().sorted { lhs, rhs in
            // Build energy within tempo bands so a bright track cannot jump a whole tempo range.
            if let a = metadata[lhs.element]?.bpm, let b = metadata[rhs.element]?.bpm {
                if a / 5 != b / 5 { return a < b }
            } else if (metadata[lhs.element]?.bpm != nil) != (metadata[rhs.element]?.bpm != nil) {
                return metadata[lhs.element]?.bpm != nil
            }
            let left = energyScore(metadata[lhs.element])
            let right = energyScore(metadata[rhs.element])
            if left == right { return lhs.offset < rhs.offset }
            return left < right
        }.map(\.element)
        func expanded(_ prefix: [URL], fallback: [URL]) -> [URL] {
            let included = Set(prefix)
            return prefix + fallback.filter { !included.contains($0) }
        }

        let a = timed(workingPool(original), metadata: metadata, target: target, anchor: anchor,
                      impact: impact, at: at) ?? original
        let b = timed(sonic, metadata: metadata, target: target, anchor: anchor,
                      impact: impact, at: at) ?? expanded(sonic, fallback: interleaved)
        let c = timed(energy, metadata: metadata, target: target, anchor: anchor,
                      impact: impact, at: at) ?? expanded(energy, fallback: interleaved)
        return [a, b, c]
    }

    private static func energyScore(_ track: DJTrackMetadata?) -> Double {
        guard let track else { return 2 }
        let tempo = track.bpm.map { max(0, min(1, (Double($0) - 80) / 100)) } ?? 0.5
        guard let traits = track.traits,
              [traits.bass, traits.brightness, traits.density, traits.dynamics]
                .allSatisfy({ $0.isFinite && (0...1).contains($0) }) else { return 1 + tempo }
        return 0.35 * traits.density + 0.25 * traits.bass + 0.2 * tempo
            + 0.15 * traits.brightness + 0.05 * (1 - traits.dynamics)
    }

    private static func timed(_ order: [URL], metadata: [URL: DJTrackMetadata], target: Double,
                              anchor: URL?, impact: Double, at: Double) -> [URL]? {
        let durations = Dictionary(uniqueKeysWithValues: order.compactMap { url -> (URL, Double)? in
            guard let duration = metadata[url]?.duration, duration.isFinite, duration > 0 else { return nil }
            return (url, duration)
        })
        let known = order.filter { durations[$0] != nil }
        func plan(_ urls: [URL]) -> [URL]? {
            try? DJTimedSet.plan(urls: urls, durations: durations, target: target, anchor: anchor,
                                 impact: impact, at: at).map(\.url)
        }
        // Retain the current anchor and ordering whenever the original arrangement works.
        if let result = plan(known) { return result }
        guard let anchor, let anchorDuration = durations[anchor] else { return nil }
        let anchorStart = at - impact
        let tailLength = target - anchorStart
        guard anchorStart >= 0, tailLength >= anchorDuration else { return nil }
        let remaining = known.filter { $0 != anchor }
        let lengths = remaining.compactMap { durations[$0] }
        func cap(_ a: Double, _ b: Double) -> Double { min(60, 0.35 * min(a, b)) }
        var best: (score: Double, urls: [URL])?
        // For each prospective anchor boundary search for a feasible incoming
        // run and outgoing prefix. Score by closeness to twenty-second mixes.
        for split in 0...remaining.count {
            var before: (start: Int, score: Double)?
            var sum = 0.0
            var capacity = 0.0
            var next = anchorDuration
            if anchorStart == 0 { before = (split, 0) }
            if split > 0 {
                for index in stride(from: split - 1, through: 0, by: -1) {
                    let length = lengths[index]
                    sum += length
                    capacity += cap(length, next)
                    next = length
                    let excess = sum - anchorStart
                    if excess > capacity + 1e-7 { break }
                    if excess < -1e-7 { continue }
                    let score = abs(excess / Double(split - index) - 20)
                    if before == nil || score < before!.score { before = (index, score) }
                }
            }
            guard let before else { continue }
            var after: (end: Int, score: Double)?
            sum = anchorDuration
            capacity = 0
            var previous = anchorDuration
            if abs(sum - tailLength) < 1e-7 { after = (split, 0) }
            for index in split..<remaining.count {
                let length = lengths[index]
                let overlapLimit = cap(previous, length)
                capacity += index == split ? min(overlapLimit, anchorDuration - impact) : overlapLimit
                sum += length
                previous = length
                let excess = sum - tailLength
                if excess > capacity + 1e-7 { break }
                if excess < -1e-7 { continue }
                let score = abs(excess / Double(index - split + 1) - 20)
                if after == nil || score < after!.score { after = (index + 1, score) }
            }
            guard let after else { continue }
            let score = before.score + after.score
            if best == nil || score < best!.score {
                var urls = Array(remaining[before.start..<split])
                urls.append(anchor)
                urls.append(contentsOf: remaining[split..<after.end])
                best = (score, urls)
            }
        }
        return best.flatMap { plan($0.urls) }
    }
}
