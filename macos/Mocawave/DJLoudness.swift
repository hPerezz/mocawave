import Accelerate
import AVFoundation

/// When the arithmetic here changes, so does its version in RECIPES, api/src/cloud_bundle.py.
/// How loud a file really is, how much of that is kick and bass, and whether its peaks are cut. Measured on this Mac in about a second.
nonisolated struct DJLoudness: Codable, Equatable, Sendable {
    /// Integrated loudness, as streaming services and broadcasters measure it (ITU-R BS.1770).
    var lufs: Double
    /// Kick and bass (35 to 120 Hz) where they play, against the whole track, in dB.
    var low: Double
    /// The first kick of a beat that goes on, in seconds, and the length of a bar when it could be counted.
    var kick: Double?
    var bar: Double?
    /// The highest sample, in dB. 0 is the ceiling.
    var peak: Double
    /// Peaks a minute that were cut flat.
    var clipped: Double
    var bytes: Int
    var modified: Double
    /// When it was measured. nil from before this was written down.
    var at: Date? = nil

    /// Now and then is a click nobody hears. This many is a harsh master.
    var isHarsh: Bool { clipped >= 60 }

    static func read(_ url: URL) -> DJLoudness? {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard let stamp = DJFileQuality.stamp(url), let file = try? AVAudioFile(forReading: url), file.length > 0 else { return nil }
        let rate = file.processingFormat.sampleRate, channels = Int(file.processingFormat.channelCount)
        guard rate >= 8000, channels > 0, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1 << 16) else { return nil }
        var weight = (0..<channels).map { _ in Biquads(Biquads.loudness(rate)) }
        var low = Biquads(Biquads.band(35, 120, rate))
        let step = Int(rate / 100)
        var fine: [Double] = [], bass: [Double] = [], sums = (0.0, 0.0), filled = 0
        var peak: Float = 0, runs = 0, run = [Int](repeating: 0, count: channels), frames = 0
        while (try? file.read(into: buffer)) != nil, buffer.frameLength > 0, let data = buffer.floatChannelData {
            let count = Int(buffer.frameLength)
            frames += count
            var mono = [Float](repeating: 0, count: count), loud = [Float](repeating: 0, count: count)
            for channel in 0..<channels {
                let samples = Array(UnsafeBufferPointer(start: data[channel], count: count))
                peak = max(peak, vDSP.maximumMagnitude(samples))
                // Only stretches that touch the ceiling are looked at sample by sample.
                for start in stride(from: 0, to: count, by: 512) {
                    let part = start..<min(count, start + 512)
                    guard vDSP.maximumMagnitude(samples[part]) >= 0.9995 else { run[channel] = 0; continue }
                    for i in part { if abs(samples[i]) >= 0.9995 { run[channel] += 1; if run[channel] == 3 { runs += 1 } } else { run[channel] = 0 } }
                }
                loud = vDSP.add(loud, vDSP.square(weight[channel].apply(samples)))
                mono = vDSP.add(mono, samples)
            }
            let deep = vDSP.square(low.apply(vDSP.multiply(1 / Float(channels), mono)))
            var index = 0
            while index < count {
                let take = min(step - filled, count - index)
                sums.0 += Double(vDSP.sum(loud[index..<index + take]))
                sums.1 += Double(vDSP.sum(deep[index..<index + take]))
                filled += take
                index += take
                if filled == step { fine.append(sums.0 / Double(step)); bass.append(sums.1 / Double(step)); sums = (0, 0); filled = 0 }
            }
        }
        let power = stride(from: 0, to: fine.count - 9, by: 10).map { fine[$0..<$0 + 10].reduce(0, +) / 10 }
        guard let lufs = integrated(power), frames > 0 else { return nil }
        // Two seconds at a time, four fifths up: how deep it goes while the beat plays, whatever the intro does.
        let levels = stride(from: 0, to: max(1, bass.count - 199), by: 200).map { start -> Double in
            let part = bass[start..<min(bass.count, start + 200)]
            return 10 * log10(part.reduce(0, +) / Double(part.count) + 1e-12)
        }.sorted()
        let beat = firstKick(bass.map { 10 * log10($0 + 1e-14) })
        return DJLoudness(lufs: lufs, low: levels[min(levels.count - 1, levels.count * 4 / 5)] - lufs, kick: beat.kick, bar: beat.bar, peak: 20 * log10(Double(max(peak, 1e-6))),
                          clipped: Double(runs) / (Double(frames) / rate / 60), bytes: stamp.bytes, modified: stamp.modified, at: Date())
    }

    /// From the level of kick and bass every hundredth of a second. A beat goes on when six of the next eight seconds are
    /// as loud as the rest. Agrees to the hundredth with the drums taken out of the mix.
    static func firstKick(_ low: [Double]) -> (kick: Double?, bar: Double?) {
        let seconds = stride(from: 0, to: low.count - 99, by: 100).map { low[$0..<$0 + 100].max()! }
        guard seconds.count > 8 else { return (nil, nil) }
        let usual = seconds.sorted()[(seconds.count - 1) * 4 / 5] - 6, strong = seconds.map { $0 > usual }
        guard let first = strong.indices.first(where: { strong[$0] && strong[$0..<min(strong.count, $0 + 8)].filter { $0 }.count >= 6 }) else { return (nil, nil) }
        let loud = seconds[first..<min(seconds.count, first + 8)].max()! - 12
        var hits: [Int] = []
        let begin = max(0, first - 1) * 100, end = min((first + 40) * 100, low.count)
        for i in begin..<end where low[i] > loud {
            let last: Int = hits.last ?? -100
            guard i - last > 25 else { continue }
            let before: Double = low[max(0, i - 6)..<i].min() ?? -140
            if before < low[i] - 10 { hits.append(i) }
        }
        guard let kick = hits.first.map({ Double($0) / 100 }) else { return (nil, nil) }
        guard hits.count >= 16 else { return (kick, nil) }
        // The tempo whose beats the most hits fall on, from 100 to 140 BPM. One that few agree with is not used.
        var best = (agree: 0.0, beat: 0.0)
        for step in 0..<3429 {
            let beat = 0.42857 + Double(step) * 0.00005
            var x = 0.0, y = 0.0
            for hit in hits {
                let turn: Double = 2 * .pi * Double(hit) / 100 / beat
                x += cos(turn)
                y += sin(turn)
            }
            let agree: Double = (x * x + y * y).squareRoot() / Double(hits.count)
            if agree > best.agree { best = (agree, beat) }
        }
        return (kick, best.agree > 0.85 ? best.beat * 4 : nil)
    }

    /// Why a file sounds harsh when it is loud.
    var warning: String? {
        isHarsh ? String(localized: "The peaks of this file were cut to make it louder, so it can sound harsh on a big system. Same Volume, in the export, softens them.") : nil
    }

    /// Blocks of 400 ms every 100 ms, leaving out silence and then what is far softer than the rest.
    static func integrated(_ power: [Double]) -> Double? {
        guard power.count >= 4 else { return nil }
        let blocks: [Double] = (3..<power.count).map { power[($0 - 3)...$0].reduce(0, +) / 4 }
        func level(_ mean: Double) -> Double { -0.691 + 10 * log10(mean + 1e-15) }
        func mean(_ part: [Double]) -> Double? { part.isEmpty ? nil : part.reduce(0, +) / Double(part.count) }
        let heard = blocks.filter { level($0) > -70 }
        guard let gate = mean(heard).map({ level($0) - 10 }) else { return nil }
        return mean(heard.filter { level($0) > gate }).map(level)
    }
}

/// Second-order filters in a row that remember where they were between buffers.
nonisolated struct Biquads {
    typealias Section = [Double]      // b0 b1 b2 a1 a2
    private var filter: vDSP.Biquad<Float>?

    init(_ sections: [Section]) {
        filter = vDSP.Biquad(coefficients: sections.flatMap { $0 }, channelCount: 1, sectionCount: vDSP_Length(sections.count), ofType: Float.self)
    }

    mutating func apply(_ samples: [Float]) -> [Float] { filter?.apply(input: samples) ?? samples }

    private static func pass(_ frequency: Double, _ q: Double, _ rate: Double, high: Bool) -> Section {
        let w = 2 * Double.pi * frequency / rate, alpha = sin(w) / (2 * q), a0 = 1 + alpha, side = high ? 1 + cos(w) : 1 - cos(w)
        return [side / 2 / a0, (high ? -side : side) / a0, side / 2 / a0, -2 * cos(w) / a0, (1 - alpha) / a0]
    }

    /// Fourth order on each side.
    static func band(_ low: Double, _ high: Double, _ rate: Double) -> [Section] {
        [0.5412, 1.3066].flatMap { [pass(low, $0, rate, high: true), pass(high, $0, rate, high: false)] }
    }

    /// The K weighting of BS.1770 for any sample rate.
    static func loudness(_ rate: Double) -> [Section] {
        let k: Double = tan(.pi * 1681.974450955533 / rate), q = 0.7071752369554196, vh = pow(10, 3.999843853973347 / 20), vb = pow(vh, 0.4996667741545416)
        let a0 = 1 + k / q + k * k
        let kq = k / q, kk = k * k
        let shelf: Section = [(vh + vb * kq + kk) / a0, 2 * (kk - vh) / a0, (vh - vb * kq + kk) / a0, 2 * (kk - 1) / a0, (1 - kq + kk) / a0]
        let h = tan(.pi * 38.13547087602444 / rate), hq = 0.5003270373238773, h0 = 1 + h / hq + h * h
        let rumble: Section = [1, -2, 1, 2 * (h * h - 1) / h0, (1 - h / hq + h * h) / h0]
        return [shelf, rumble]
    }
}
