import Foundation

/// Complete grid windows in source seconds. Both ends follow the tempo map.
struct StemLoopPlanner {
    let grid: BeatGrid
    let duration: Double
    let count: Int
    private let starts: ClosedRange<Int>

    init?(grid: BeatGrid?, duration: Double, count: Int) {
        guard let grid, grid.barPeriod.isFinite, grid.barPeriod > 0, grid.downbeat.isFinite,
              duration.isFinite, duration > 0, count > 0 else { return nil }
        let first = grid.firstDisplayBarIndex
        let last = grid.bar(at: duration + 1e-8) - count
        guard first <= last else { return nil }
        self.grid = grid
        self.duration = duration
        self.count = count
        starts = first...last
    }

    private func window(_ bar: Int) -> Range<Double> {
        max(0, grid.time(ofBar: bar))..<min(duration, grid.time(ofBar: bar + count))
    }

    func at(_ seconds: Double) -> Range<Double> {
        window(max(starts.lowerBound, min(starts.upperBound, grid.bar(at: seconds + 0.001))))
    }

    /// Estimate power from the common amplitude^0.7 envelopes in StemStore.
    /// Integrate fractional edge bins, then compare means so slower bars don't get a bonus.
    func peak(envelopes: [[Float]]) -> Range<Double>? {
        guard let bins = envelopes.map(\.count).max(), bins > 0 else { return nil }
        var integral = Array(repeating: 0.0, count: bins + 1)
        for lane in envelopes where lane.count == bins {
            for (i, sample) in lane.enumerated() where sample.isFinite && sample > 0 {
                integral[i + 1] += pow(Double(sample), 2.0 / 0.7)
            }
        }
        for i in 0..<bins { integral[i + 1] += integral[i] }
        func energy(until seconds: Double) -> Double {
            let x = seconds / duration * Double(bins)
            let i = min(Int(x), bins - 1)
            return integral[i] + (x - Double(i)) * (integral[i + 1] - integral[i])
        }
        var best: Range<Double>?
        var maximum = 0.0
        for bar in starts {
            let range = window(bar)
            let mean = (energy(until: range.upperBound) - energy(until: range.lowerBound))
                / (range.upperBound - range.lowerBound)
            if mean > maximum * (1 + 1e-10) {
                best = range
                maximum = mean
            }
        }
        return best
    }
}
