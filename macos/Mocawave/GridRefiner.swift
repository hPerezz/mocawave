import Accelerate
import Foundation

/// Puts the grid on the kick and says how sure it is of the "1".
///
/// The comb in `CueDetector` finds the tempo, but on frames 11.6 ms apart, and it can lock on an offbeat bass.
/// Here the same decode is read at 1 ms:
/// 1. Beat: which quarter of the beat has the strongest attacks.
/// 2. Attack: where the typical kick starts to rise, and whether that place moves along the track.
/// 3. Bar: which of the four beats the changes of section fall on.
/// Steps 1 and 3 weigh a few clues. The weights were fitted on 260 tracks and checked on 235 others against
/// Rekordbox grids; the share each choice wins is the confidence.
nonisolated enum GridRefiner {
    /// Energy per millisecond: below 150 Hz, 150 Hz to 2 kHz, above 2 kHz.
    struct Fine: Sendable {
        var low: [Float] = []
        var mid: [Float] = []
        var high: [Float] = []
    }

    /// Splits the decoded signal in three and measures each over 1 ms, block by block.
    struct Splitter {
        private(set) var fine = Fine()
        private let rate: Double
        private var low: vDSP.Biquad<Float>?, body: vDSP.Biquad<Float>?
        /// Samples of an unfinished millisecond, per band.
        private var rest: [[Float]] = [[], [], []]
        private var seen = 0

        /// `top` is where the high band starts.
        init(rate: Double, top: Double = 2000) {
            self.rate = rate
            low = Self.lowPass(150, rate)
            body = Self.lowPass(top, rate)
        }

        private static func lowPass(_ cutoff: Double, _ rate: Double) -> vDSP.Biquad<Float>? {
            let w = 2 * Double.pi * cutoff / rate, alpha = sin(w) / 2.0.squareRoot(), c = cos(w), a0 = 1 + alpha
            return vDSP.Biquad(coefficients: [(1 - c) / 2 / a0, (1 - c) / a0, (1 - c) / 2 / a0, -2 * c / a0, (1 - alpha) / a0],
                               channelCount: 1, sectionCount: 1, ofType: Float.self)
        }

        mutating func add(_ block: [Float]) {
            guard !block.isEmpty, let l = low?.apply(input: block), let b = body?.apply(input: block) else { return }
            let bands = [rest[0] + l, rest[1] + vDSP.subtract(b, l), rest[2] + vDSP.subtract(block, b)]
            let start = seen - rest[0].count, count = bands[0].count
            seen += block.count
            var energy: [[Float]] = [[], [], []]
            var used = 0
            for (band, samples) in bands.enumerated() {
                samples.withUnsafeBufferPointer { samples in
                    var from = 0, ms = fine.low.count
                    while true {
                        let to = Int(Double(ms + 1) * rate / 1000) - start
                        guard to <= count else { break }
                        var value: Float = 0
                        vDSP_measqv(samples.baseAddress! + from, 1, &value, vDSP_Length(to - from))
                        energy[band].append(value)
                        from = to
                        ms += 1
                    }
                    used = from
                }
            }
            fine.low += energy[0]; fine.mid += energy[1]; fine.high += energy[2]
            rest = bands.map { Array($0[used...]) }
        }
    }

    /// The comb hears a kick this much later than it starts.
    static let combLatency = 0.053
    /// Rekordbox draws the beat this long before our "quarter of the climb".
    private static let foot = 3.5
    static let beatWeights: [Double] = [1.779, 0.711, 4.102, 0.634, 0.875, -0.796, -0.281]
    static let barWeights: [Double] = [4.02, 18.426, 0.523, 0.796, 0.212]

    /// `phase` is the comb's beat, in seconds. nil when the track is too short to tell.
    static func grid(_ fine: Fine, bpm: Double, phase: Double) -> BeatGrid? {
        let logs = Logs(fine)
        var period = 60_000 / bpm
        var start = (phase + combLatency) * 1000
        guard let beats = beatEvidence(logs, period: period, start: start) else { return nil }
        let quarter = choose(beats, beatWeights)
        start += Double(quarter.index) / 4 * period
        guard let attack = attack(logs, period: period, start: start) else { return nil }
        period = attack.period
        start = attack.start
        guard let bars = barEvidence(fine, logs, period: period, start: start) else { return nil }
        let one = choose(bars, barWeights)
        let sure = min(quarter.share, one.share) * (attack.wander >= 4 ? 0.6 : 1)
        return BeatGrid(bpm: (60_000 / period * 10_000).rounded() / 10_000,
                        downbeat: (start + Double(one.index) * period) / 1000, confidence: sure)
    }

    /// Softmax over four candidates: the winner and its share.
    static func choose(_ evidence: [[Double]], _ weights: [Double]) -> (index: Int, share: Double) {
        let scores = evidence.map { zip($0, weights).reduce(0) { $0 + $1.0 * $1.1 } }
        let top = scores.max() ?? 0
        let shares = scores.map { exp($0 - top) }
        return (scores.firstIndex(of: top) ?? 0, 1 / shares.reduce(0, +))
    }

    struct Logs {
        let low: [Float], mid: [Float], high: [Float]
        init(_ fine: Fine) {
            func log(_ x: [Float]) -> [Float] {
                let floor = max((x.max() ?? 0) * 1e-4, 1e-14)
                return vForce.log10(vDSP.add(floor, x))
            }
            low = log(fine.low); mid = log(fine.mid); high = log(fine.high)
        }
    }

    // MARK: - Beat

    /// For each quarter of the beat: how hard the three bands rise there and how much they hold after it,
    /// each against the best quarter. The last clue is having been the comb's own choice.
    static func beatEvidence(_ logs: Logs, period: Double, start: Double) -> [[Double]]? {
        let count = logs.low.count
        let first = Int(((300 - start) / period).rounded(.up)), last = Int((Double(count) - 400 - start) / period)
        guard last - first >= 32 else { return nil }
        var found = (0..<4).map { quarter -> [Double] in
            let beats = (first..<last).map { Int((start + (Double($0) + Double(quarter) / 4) * period).rounded()) }
            return [logs.low, logs.mid, logs.high].flatMap { band -> [Double] in
                let shape = smooth(typical(band, beats, -60, 100), 5)
                let rise = (8..<75).map { shape[$0 + 16] - shape[$0] }.max() ?? 0
                return [Double(rise), Double(mean(shape[60..<140]) - mean(shape[10..<45]))]
            }
        }
        for clue in 0..<6 {
            let top = max(found.map { $0[clue] }.max() ?? 0, 0.05)
            for quarter in 0..<4 { found[quarter][clue] = max(-3, found[quarter][clue] / top) }
        }
        return found.enumerated().map { $1 + [$0 == 0 ? 1 : 0] }
    }

    // MARK: - Attack

    /// Moves the beat to where the kick starts and corrects the tempo by how that place drifts.
    /// `wander` is how far, in ms, stretches of 32 kicks typically sit from the straight line.
    static func attack(_ logs: Logs, period: Double, start: Double) -> (period: Double, start: Double, wander: Double)? {
        let before = 130, after = 170, reach = 25
        let count = logs.low.count
        let first = Int((150 - start) / period) + 1, last = Int((Double(count) - 200 - start) / period)
        guard last - first >= 32 else { return nil }
        var beats = Array(first..<last)
        func place(_ beat: Int) -> Int { Int((start + Double(beat) * period).rounded()) }
        let heights = beats.map { beat -> Float in
            let window = logs.low[(place(beat) - before)..<(place(beat) + after)]
            return vDSP.maximum(window) - vDSP.minimum(window)
        }
        let enough = max(0.35, heights.sorted()[heights.count * 3 / 5] / 2)
        let kicks = zip(beats, heights).filter { $0.1 > enough }.map(\.0)
        if kicks.count >= 24 { beats = kicks }

        func shape(_ part: ArraySlice<Int>) -> [Float] { smooth(typical(logs.low, part.map(place), -before, after), 3) }
        /// Where the strongest rise near `centre` has climbed a quarter of its way.
        func foot(_ w: [Float], _ centre: Int, _ reach: Int) -> (place: Int, rise: Float) {
            let low = max(0, centre - reach - 7), high = min(w.count - 14, centre + reach)
            func rise(_ i: Int) -> Float { w[i + 14] - w[i] }
            guard low < high, let p = (low..<high).max(by: { rise($0) < rise($1) }) else { return (centre, 0) }
            let bottom: Float = w[max(0, p - 8)..<(p + 3)].min() ?? 0
            let climb = w[p..<min(w.count, p + 40)]
            let mark: Float = bottom + 0.25 * ((climb.max() ?? 0) - bottom)
            return (climb.firstIndex { $0 > mark } ?? p, rise(p))
        }
        let whole = foot(shape(beats[...]), before, reach)
        var at: [Double] = [], off: [Double] = []
        for from in stride(from: 0, to: beats.count - 23, by: 32) {
            let part = beats[from..<min(beats.count, from + 32)]
            let one = foot(shape(part), whole.place, 12)
            guard one.rise > 0.25 * whole.rise else { continue }
            at.append(Double(part.reduce(0, +)) / Double(part.count))
            off.append(Double(one.place - before))
        }
        /// Middle offset and typical distance from it, for a tempo `slope` ms per beat slower.
        func line(_ slope: Double) -> (offset: Double, wander: Double) {
            let rest = zip(at, off).map { $1 - slope * $0 }, middle = median(rest)
            return (middle, median(rest.map { abs($0 - middle) }))
        }
        var slope = 0.0
        guard at.count >= 4 else { return (period, start + Double(whole.place - before) - Self.foot, 99) }
        var slopes: [Double] = []
        for i in at.indices { for j in at.indices where at[j] - at[i] >= 60 { slopes.append((off[j] - off[i]) / (at[j] - at[i])) } }
        if !slopes.isEmpty { slope = median(slopes) }
        // Nearly all club music sits on a whole BPM: take it when the kicks fit it about as well.
        let round = 60_000 / (60_000 / (period + slope)).rounded() - period
        if abs(60_000 / (period + slope) - 60_000 / (period + round)) < 0.05, line(round).wander <= line(slope).wander + 1.5 { slope = round }
        let best = line(slope)
        return (period + slope, start + best.offset - Self.foot, best.wander)
    }

    // MARK: - Bar

    /// For each of the four beats, how much speaks for it being the "1": the twelve biggest changes of sound,
    /// the best 8-bar cycle, the first steady kick, the weight of its kick, and the count of all changes.
    static func barEvidence(_ fine: Fine, _ logs: Logs, period: Double, start: Double) -> [[Double]]? {
        let first = Int(((50 - start) / period).rounded(.up)), last = Int((Double(fine.low.count) - 60 - start) / period) - 1
        let count = last - first
        guard count >= 32 else { return nil }
        func edge(_ k: Int) -> Int { min(fine.low.count, max(0, Int(start + Double(first + k) * period))) }
        func beat(_ k: Int) -> Int { ((first + k) % 4 + 4) % 4 }

        let bands = [fine.low, fine.mid, fine.high].map { band -> [Double] in
            let power = (0..<count).map { k in Double(mean(band[edge(k)..<max(edge(k) + 1, edge(k + 1))])) }
            let top = max(power.max() ?? 0, 1e-14)
            return power.map { 10 * log10(max($0 / top, pow(10, -4.5))) }
        }
        let kicks = (0..<count).map { k -> Double in
            let at = min(logs.low.count - 41, max(31, Int((start + Double(first + k) * period).rounded())))
            return Double(vDSP.maximum(logs.low[at..<(at + 40)]) - mean(logs.low[(at - 30)..<(at - 5)]))
        }

        var change = [Double](repeating: 0, count: count)
        for k in 4..<(count - 4) {
            change[k] = sqrt(bands.reduce(0) { sum, band in
                let step = (band[k..<(k + 4)].reduce(0, +) - band[(k - 4)..<k].reduce(0, +)) / 4
                return sum + step * step
            })
        }
        let usual = median(change)
        let peaks = (4..<(count - 4)).filter { change[$0] > usual * 1.5 && change[$0] == change[($0 - 3)..<($0 + 4)].max() }
        var biggest = [Double](repeating: 0, count: 4), votes = biggest, weight = biggest, steady = biggest, cycle = biggest
        for k in peaks.sorted(by: { change[$0] > change[$1] }).prefix(12) { biggest[beat(k)] += change[k] }
        for k in peaks { votes[beat(k)] += 1 }

        let limit = change.sorted()[min(count - 1, count * 98 / 100)]
        var phrase = [Double](repeating: 0, count: 32), seen = phrase
        for k in 0..<count {
            let slot = ((first + k) % 32 + 32) % 32
            phrase[slot] += min(change[k], limit)
            seen[slot] += 1
        }
        for slot in 0..<32 where seen[slot] > 0 { cycle[slot % 4] = max(cycle[slot % 4], phrase[slot] / seen[slot]) }

        let typicalKick = kicks.reduce(0, +) / Double(count)
        for one in 0..<4 {
            let mine = kicks.indices.filter { beat($0) == one }
            weight[one] = mine.reduce(0) { $0 + kicks[$1] } / Double(max(1, mine.count)) - typicalKick
        }
        let hard = kicks.sorted()[count * 7 / 10] * 0.7, loud = bands[0].sorted()[count * 4 / 5] - 6
        let hits = kicks.indices.map { kicks[$0] > hard && bands[0][$0] > loud }
        if let k = (0..<(count - 8)).first(where: { hits[$0..<($0 + 8)].filter { $0 }.count >= 7 }) { steady[beat(k)] = 1 }

        func shared(_ x: [Double]) -> [Double] { let sum = x.reduce(0, +); return sum > 0 ? x.map { $0 / sum } : x }
        let clues = [shared(biggest), shared(cycle), steady, weight, shared(votes)]
        return (0..<4).map { one in clues.map { $0[one] } }
    }

    // MARK: - Small tools

    /// The median shape of `band` around these places.
    private static func typical(_ band: [Float], _ places: [Int], _ from: Int, _ to: Int) -> [Float] {
        let places = places.filter { $0 + from >= 0 && $0 + to <= band.count }
        guard !places.isEmpty else { return [Float](repeating: 0, count: to - from) }
        var column = [Float](repeating: 0, count: places.count)
        return (from..<to).map { shift in
            for (i, place) in places.enumerated() { column[i] = band[place + shift] }
            vDSP_vsort(&column, vDSP_Length(column.count), 1)
            return column[column.count / 2]
        }
    }

    private static func smooth(_ x: [Float], _ width: Int) -> [Float] {
        let half = width / 2
        return x.indices.map { mean(x[max(0, $0 - half)...min(x.count - 1, $0 + half)]) }
    }

    private static func mean(_ x: ArraySlice<Float>) -> Float { x.isEmpty ? 0 : vDSP.mean(x) }

    private static func median(_ x: [Double]) -> Double {
        let sorted = x.sorted()
        return sorted.isEmpty ? 0 : sorted.count % 2 == 1 ? sorted[sorted.count / 2] : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
    }
}
