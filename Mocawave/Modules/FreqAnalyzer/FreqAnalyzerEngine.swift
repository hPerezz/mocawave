import Accelerate
import AVFoundation
import Foundation

/// One stereo band of the field view: where it sits (balance) and how wide it is.
struct StereoBand: Equatable, Sendable {
    let name: String
    let lowHz: Float
    let highHz: Float
    /// Mean power level in the band, dBFS (−120 when silent).
    var levelDB: Float
    /// −1 = all left, 0 = centre, +1 = all right.
    var balance: Float
    /// Side / (mid + side) energy: 0 = mono, 0.5 = uncorrelated stereo, 1 = out of phase.
    var width: Float

    static let layout: [(name: String, low: Float, high: Float)] = [
        ("SUB", 20, 60), ("LOW", 60, 250), ("LO-MID", 250, 1_000),
        ("MID", 1_000, 4_000), ("HIGH", 4_000, 10_000), ("AIR", 10_000, 20_000),
    ]
}

/// The analyzer's numbers (and the range shading), refreshed ~4× a second.
struct AnalyzerReadout: Equatable, Sendable {
    /// Strongest frequency (interpolated between FFT bins).
    var peakHz: Float?
    /// Where the element lives: lowest and highest frequency within `rangeDB` of the loudest bar.
    var range: ClosedRange<Float>?
    /// RMS level, dBFS (smoothed over ~½ s).
    var levelDB: Float
    /// Side share of the energy, 0 (mono) … 1 (out of phase).
    var width: Float
    /// −1 left … +1 right.
    var balance: Float
    var correlation: Float
    var isSilent: Bool

    static let silent = AnalyzerReadout(peakHz: nil, range: nil, levelDB: -120, width: 0, balance: 0,
                                        correlation: 0, isSilent: true)
}

/// What the analyzer views draw: one frame, ~30 per second while there is sound.
struct AnalyzerFrame: Equatable, Sendable {
    /// Bars per octave (Logic's MultiMeter-style band analyzer: 1/6 octave).
    static let bandsPerOctave = 6
    /// 10 octaves, 20 Hz … 20.48 kHz: 60 bars.
    static let pointCount = 60
    static let minHz: Float = 20
    static let maxHz: Float = 20 * 1_024
    /// Bottom of the spectrum scale.
    static let floorDB: Float = -96

    /// Smoothed energy per 1/6-octave band, dBFS (a full-scale sine reads 0; pink noise reads flat).
    var spectrum: [Float]
    /// Peak hold per band, dB.
    var peaks: [Float]
    var bands: [StereoBand]
    /// Polar sample cloud, the last few frames: x −1 (left) … +1 (right), y 0 (out of phase) … 1 (mono),
    /// radius = level; z = freshness 1 (this frame) … → 0 (about to fade out).
    var dots: [SIMD3<Float>]
    /// Pearson correlation of L and R, −1…+1, smoothed (the meter's needle).
    var correlation: Float
    /// The numbers, held: refreshed a few times a second so they can be read, not every frame.
    var readout: AnalyzerReadout
    var isSilent: Bool

    static let rangeDB: Float = 24
    /// Frames between two readout refreshes (~4 per second).
    static let readoutEvery = 8

    static var silent: AnalyzerFrame {
        AnalyzerFrame(spectrum: Array(repeating: floorDB, count: pointCount),
                      peaks: Array(repeating: floorDB, count: pointCount),
                      bands: StereoBand.layout.map { StereoBand(name: $0.name, lowHz: $0.low, highHz: $0.high,
                                                                 levelDB: -120, balance: 0, width: 0) },
                      dots: [], correlation: 0, readout: .silent, isSilent: true)
    }

    /// Lower edge of band `index` (index `pointCount` = the top edge).
    static func edge(_ index: Int) -> Float {
        minHz * pow(2, Float(index) / Float(bandsPerOctave))
    }

    /// Centre (geometric) of band `index`.
    static func frequency(at index: Int) -> Float {
        minHz * pow(2, (Float(index) + 0.5) / Float(bandsPerOctave))
    }

    /// Fraction 0…1 along the log axis.
    static func position(of hz: Float) -> CGFloat {
        CGFloat(log(max(hz, minHz) / minHz) / log(maxHz / minHz))
    }
}

/// Live spectrum + stereo field of one audio stream (a tap), PAZ-style.
///
/// Thread-safe: `ingest` runs on the audio tap thread and only copies samples into a ring under a lock;
/// `nextFrame` runs on the analyzer's own queue (FFT, smoothing, stereo stats). Nothing here touches the UI.
final class FreqAnalyzerEngine: @unchecked Sendable {
    static let fftSize = 4096
    private static let log2n = vDSP_Length(12)
    private static let ringSize = 8192
    /// Samples (from the newest) used for the time-domain stats and the dot cloud.
    private static let statsWindow = 2048
    private static let dotStride = 16
    /// After this long without audio the input counts as silence (a stopped node stops calling its tap).
    private static let staleAfter: TimeInterval = 0.15

    private let lock = NSLock()
    private var ringL = [Float](repeating: 0, count: ringSize)
    private var ringR = [Float](repeating: 0, count: ringSize)
    private var writeIndex = 0
    private var sampleRate: Double = 0
    private var lastWrite: TimeInterval = 0

    // Analysis state (analyzer queue only).
    private let fftSetup: FFTSetup
    private let window: [Float]
    private var bufL = [Float](repeating: 0, count: fftSize)
    private var bufR = [Float](repeating: 0, count: fftSize)
    private var winL = [Float](repeating: 0, count: fftSize)
    private var winR = [Float](repeating: 0, count: fftSize)
    private var reL = [Float](repeating: 0, count: fftSize / 2)
    private var imL = [Float](repeating: 0, count: fftSize / 2)
    private var reR = [Float](repeating: 0, count: fftSize / 2)
    private var imR = [Float](repeating: 0, count: fftSize / 2)
    private var powL = [Float](repeating: 0, count: fftSize / 2)
    private var powR = [Float](repeating: 0, count: fftSize / 2)
    private var cross = [Float](repeating: 0, count: fftSize / 2)
    private var power = [Float](repeating: 0, count: fftSize / 2)
    /// Per-bin power, smoothed: the PEAK readout reads it (steady, and interpolated between bins).
    private var slowPower = [Float](repeating: 0, count: fftSize / 2)
    private var mappedRate: Double = 0
    /// Per bar: the bins whose centre falls in the band (summed), or, for bands narrower than a bin (the
    /// lowest ones), a fractional bin to interpolate.
    private var pointBins: [(lo: Int, hi: Int, frac: Float)] = []
    private var bandBins: [ClosedRange<Int>] = []
    private var frame = AnalyzerFrame.silent
    private var peakAge = [Float](repeating: 0, count: AnalyzerFrame.pointCount)
    /// Smoothed stats behind the held readout.
    private var levelPower: Float = 0
    private var width: Float = 0
    private var balance: Float = 0
    private var framesSinceReadout = 0
    /// Dot clouds of the last frames, newest last (they fade out instead of all jumping at once).
    private var trail: [[SIMD2<Float>]] = []
    private static let trailLength = 6
    private var settled = true

    init() {
        fftSetup = vDSP_create_fftsetup(Self.log2n, FFTRadix(kFFTRadix2))!
        var w = [Float](repeating: 0, count: Self.fftSize)
        vDSP_hann_window(&w, vDSP_Length(Self.fftSize), Int32(vDSP_HANN_DENORM))   // peak 1, coherent gain ½
        window = w
    }

    deinit { vDSP_destroy_fftsetup(fftSetup) }

    // MARK: Tap thread

    func ingest(_ buffer: AVAudioPCMBuffer) {
        guard let data = buffer.floatChannelData else { return }
        let frames = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        guard frames > 0, channels > 0 else { return }
        let interleaved = buffer.format.isInterleaved
        let stride = buffer.stride
        let rate = buffer.format.sampleRate
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        defer { lock.unlock() }
        sampleRate = rate
        lastWrite = now
        var w = writeIndex
        ringL.withUnsafeMutableBufferPointer { l in
            ringR.withUnsafeMutableBufferPointer { r in
                for i in 0..<frames {
                    let left: Float, right: Float
                    if interleaved {
                        left = data[0][i * stride]
                        right = channels > 1 ? data[0][i * stride + 1] : left
                    } else {
                        left = data[0][i]
                        right = channels > 1 ? data[1][i] : left
                    }
                    l[w] = left
                    r[w] = right
                    w += 1
                    if w == Self.ringSize { w = 0 }
                }
            }
        }
        writeIndex = w
    }

    // MARK: Analyzer queue

    /// The next frame, or nil when nothing changed (silence that has fully decayed: no redraw needed).
    func nextFrame(dt: Float) -> AnalyzerFrame? {
        lock.lock()
        let rate = sampleRate
        let live = rate > 0 && ProcessInfo.processInfo.systemUptime - lastWrite < Self.staleAfter
        if live {
            // The newest fftSize samples, oldest first.
            let start = (writeIndex - Self.fftSize + Self.ringSize) % Self.ringSize
            let first = min(Self.fftSize, Self.ringSize - start)
            for i in 0..<first {
                bufL[i] = ringL[start + i]
                bufR[i] = ringR[start + i]
            }
            for i in first..<Self.fftSize {
                bufL[i] = ringL[i - first]
                bufR[i] = ringR[i - first]
            }
        }
        lock.unlock()

        if !live {
            if settled { return nil }
            decayToSilence(dt: dt)
            return frame
        }
        if rate != mappedRate { mapBins(sampleRate: rate) }
        analyze(dt: dt, sampleRate: rate)
        return frame
    }

    private func mapBins(sampleRate: Double) {
        mappedRate = sampleRate
        let df = Float(sampleRate) / Float(Self.fftSize)
        let lastBin = Self.fftSize / 2 - 1
        pointBins = (0..<AnalyzerFrame.pointCount).map { i in
            let lo = Int((AnalyzerFrame.edge(i) / df).rounded(.up))
            let hi = Int((AnalyzerFrame.edge(i + 1) / df).rounded(.up)) - 1
            if hi >= lo, lo <= lastBin { return (max(1, lo), min(lastBin, hi), -1) }
            return (0, 0, min(AnalyzerFrame.frequency(at: i) / df, Float(lastBin)))
        }
        bandBins = StereoBand.layout.map { band in
            let lo = max(1, Int((band.low / df).rounded(.up)))
            let hi = max(lo, min(lastBin, Int((band.high / df).rounded(.down))))
            return lo...hi
        }
    }

    private func analyze(dt: Float, sampleRate: Double) {
        let n = Self.fftSize
        let half = n / 2
        vDSP_vmul(bufL, 1, window, 1, &winL, 1, vDSP_Length(n))
        vDSP_vmul(bufR, 1, window, 1, &winR, 1, vDSP_Length(n))
        fft(&winL, re: &reL, im: &imL)
        fft(&winR, re: &reR, im: &imR)
        // vDSP's real FFT is 2× the DFT; with the Hann window a full-scale sine peaks at n/2 → 0 dBFS.
        let norm = 4 / Float(n * n)
        reL.withUnsafeBufferPointer { aL in imL.withUnsafeBufferPointer { bL in
        reR.withUnsafeBufferPointer { aR in imR.withUnsafeBufferPointer { bR in
        powL.withUnsafeMutableBufferPointer { pL in powR.withUnsafeMutableBufferPointer { pR in
        cross.withUnsafeMutableBufferPointer { cLR in power.withUnsafeMutableBufferPointer { p in
            pL[0] = 0; pR[0] = 0; cLR[0] = 0; p[0] = 0             // DC (and the packed Nyquist bin)
            for k in 1..<half {
                let a = aL[k], b = bL[k], c = aR[k], d = bR[k]
                pL[k] = (a * a + b * b) * norm
                pR[k] = (c * c + d * d) * norm
                cLR[k] = (a * c + b * d) * norm                      // Re(L · conj R)
                p[k] = (pL[k] + pR[k]) * 0.5
            }
            slowPower.withUnsafeMutableBufferPointer { sp in
                for k in 1..<half { sp[k] += 0.1 * (p[k] - sp[k]) }
            }
        } } } } } } } }

        // Bars: energy per 1/6-octave band (bin powers summed, ÷ the Hann window's 1.5-bin noise bandwidth, so
        // a sine reads its level whatever band it falls in), smoothed, with peak hold.
        // Calm ballistics ("RMS slow"): ~100 ms up, ~½ s down; peaks hold 1.5 s, then fall 10 dB/s.
        let attack: Float = 0.3, release: Float = 0.07
        let holdSeconds: Float = 1.5, fallPerSecond: Float = 10
        for i in 0..<AnalyzerFrame.pointCount {
            let map = pointBins[i]
            var p: Float
            if map.frac >= 0 {
                let k = Int(map.frac)
                let t = map.frac - Float(k)
                p = power[max(k, 1)] * (1 - t) + power[min(max(k + 1, 1), half - 1)] * t
            } else {
                var sum: Float = 0
                power.withUnsafeBufferPointer { ptr in
                    vDSP_sve(ptr.baseAddress! + map.lo, 1, &sum, vDSP_Length(map.hi - map.lo + 1))
                }
                p = sum / 1.5
            }
            let db = max(10 * log10(p + 1e-14), AnalyzerFrame.floorDB)
            var s = frame.spectrum[i]
            s += (db > s ? attack : release) * (db - s)
            frame.spectrum[i] = s
            if s >= frame.peaks[i] {
                frame.peaks[i] = s
                peakAge[i] = 0
            } else {
                peakAge[i] += dt
                if peakAge[i] > holdSeconds { frame.peaks[i] = max(s, frame.peaks[i] - fallPerSecond * dt) }
            }
        }

        // Per band: balance and width from the L/R powers and the cross-spectrum.
        for (b, bins) in bandBins.enumerated() {
            var pl: Float = 0, pr: Float = 0, c: Float = 0
            let count = vDSP_Length(bins.count)
            powL.withUnsafeBufferPointer { vDSP_sve($0.baseAddress! + bins.lowerBound, 1, &pl, count) }
            powR.withUnsafeBufferPointer { vDSP_sve($0.baseAddress! + bins.lowerBound, 1, &pr, count) }
            cross.withUnsafeBufferPointer { vDSP_sve($0.baseAddress! + bins.lowerBound, 1, &c, count) }
            let total = pl + pr
            var band = frame.bands[b]
            let level = 10 * log10(total / 2 + 1e-14)
            band.levelDB += (level > band.levelDB ? 0.2 : 0.06) * (level - band.levelDB)
            if total > 1e-9 {
                let mid = max(total + 2 * c, 0), side = max(total - 2 * c, 0)
                // Weighted by how loud the band is now, so a band's quiet tail doesn't swing its arc around.
                let weight: Float = level > band.levelDB - 12 ? 0.07 : 0.02
                band.balance += weight * ((pr - pl) / total - band.balance)
                band.width += weight * (side / max(mid + side, 1e-12) - band.width)
            }
            frame.bands[b] = band
        }

        // Time domain over the newest samples: level, correlation, width, balance, dot cloud.
        let m = Self.statsWindow
        let offset = n - m
        var ll: Float = 0, rr: Float = 0, lr: Float = 0
        bufL.withUnsafeBufferPointer { l in
            bufR.withUnsafeBufferPointer { r in
                vDSP_dotpr(l.baseAddress! + offset, 1, l.baseAddress! + offset, 1, &ll, vDSP_Length(m))
                vDSP_dotpr(r.baseAddress! + offset, 1, r.baseAddress! + offset, 1, &rr, vDSP_Length(m))
                vDSP_dotpr(l.baseAddress! + offset, 1, r.baseAddress! + offset, 1, &lr, vDSP_Length(m))
            }
        }
        let meanPower = (ll + rr) / Float(2 * m)
        let silent = 10 * log10(meanPower + 1e-14) < -80
        levelPower += 0.1 * (meanPower - levelPower)
        if !silent {
            let corr = lr / max(sqrt(ll * rr), 1e-12)
            let side = max(ll + rr - 2 * lr, 0), mid = max(ll + rr + 2 * lr, 0)
            frame.correlation += 0.1 * (corr - frame.correlation)
            width += 0.08 * (side / max(mid + side, 1e-12) - width)
            balance += 0.08 * ((rr - ll) / max(ll + rr, 1e-12) - balance)
        }
        var dots: [SIMD2<Float>] = []
        dots.reserveCapacity(m / Self.dotStride)
        let invSqrt2: Float = 0.70710678
        for i in Swift.stride(from: offset, to: n, by: Self.dotStride) {
            let l = bufL[i], r = bufR[i]
            let amp = sqrt(l * l + r * r)
            guard amp > 1e-4 else { continue }
            let midV = (l + r) * invSqrt2, sideV = (r - l) * invSqrt2   // right of centre = positive
            let angle = atan2(sideV, abs(midV))                          // 0 = mono, ±π/4 = one side, ±π/2 = anti-phase
            let radius = min(max((20 * log10(amp) + 48) / 48, 0), 1)
            dots.append(SIMD2(sin(angle) * radius, cos(angle) * radius))
        }
        pushTrail(dots)

        frame.isSilent = silent && frame.peaks.allSatisfy { $0 <= AnalyzerFrame.floorDB + 0.5 }
        framesSinceReadout += 1
        if framesSinceReadout >= AnalyzerFrame.readoutEvery || frame.readout.isSilent != frame.isSilent {
            framesSinceReadout = 0
            frame.readout = makeReadout(sampleRate: sampleRate)
        }
        settled = false
    }

    /// The numbers, from the smoothed state.
    private func makeReadout(sampleRate: Double) -> AnalyzerReadout {
        guard !frame.isSilent, let top = frame.spectrum.max(), top > -80 else { return .silent }
        let threshold = top - AnalyzerFrame.rangeDB
        var range: ClosedRange<Float>?
        if let first = frame.spectrum.firstIndex(where: { $0 >= threshold }),
           let last = frame.spectrum.lastIndex(where: { $0 >= threshold }) {
            range = AnalyzerFrame.edge(first)...AnalyzerFrame.edge(last + 1)
        }
        return AnalyzerReadout(peakHz: interpolatedPeak(sampleRate: sampleRate), range: range,
                               levelDB: 10 * log10(levelPower + 1e-14), width: width, balance: balance,
                               correlation: frame.correlation, isSilent: false)
    }

    private func pushTrail(_ dots: [SIMD2<Float>]) {
        trail.append(dots)
        if trail.count > Self.trailLength { trail.removeFirst(trail.count - Self.trailLength) }
        var out: [SIMD3<Float>] = []
        out.reserveCapacity(trail.reduce(0) { $0 + $1.count })
        for (age, cloud) in trail.reversed().enumerated() {
            let fresh = 1 - Float(age) / Float(Self.trailLength)
            for dot in cloud { out.append(SIMD3(dot.x, dot.y, fresh)) }
        }
        frame.dots = out
    }

    /// Strongest bin from 20 Hz to 20 kHz, refined with a parabola through its neighbours (log power):
    /// a 50 Hz sine reads 50 Hz, not the nearest bin (11.7 Hz apart at 48 kHz).
    private func interpolatedPeak(sampleRate: Double) -> Float? {
        let df = Float(sampleRate) / Float(Self.fftSize)
        let lo = max(2, Int(AnalyzerFrame.minHz / df)), hi = min(Self.fftSize / 2 - 2, Int(AnalyzerFrame.maxHz / df))
        guard hi > lo else { return nil }
        var best = lo
        for k in lo...hi where slowPower[k] > slowPower[best] { best = k }
        guard slowPower[best] > 1e-10 else { return nil }
        let a = log(slowPower[best - 1] + 1e-20), b = log(slowPower[best] + 1e-20), c = log(slowPower[best + 1] + 1e-20)
        let denominator = a - 2 * b + c
        let delta = denominator < 0 ? min(max(0.5 * (a - c) / denominator, -0.5), 0.5) : 0
        return (Float(best) + delta) * df
    }

    private func fft(_ samples: inout [Float], re: inout [Float], im: inout [Float]) {
        re.withUnsafeMutableBufferPointer { rp in
            im.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                samples.withUnsafeBufferPointer { s in
                    s.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: Self.fftSize / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(Self.fftSize / 2))
                    }
                }
                vDSP_fft_zrip(fftSetup, &split, 1, Self.log2n, FFTDirection(FFT_FORWARD))
            }
        }
    }

    /// No audio coming in (paused, stem stopped): let everything fall at the release rate, then stop.
    private func decayToSilence(dt: Float) {
        var moving = false
        for i in 0..<AnalyzerFrame.pointCount {
            let floor = AnalyzerFrame.floorDB
            frame.spectrum[i] = max(floor, frame.spectrum[i] - 40 * dt)
            frame.peaks[i] = max(frame.spectrum[i], frame.peaks[i] - 40 * dt)
            if frame.peaks[i] > floor + 0.5 { moving = true }
        }
        if !trail.allSatisfy(\.isEmpty) { moving = true }
        for b in frame.bands.indices { frame.bands[b].levelDB = max(-120, frame.bands[b].levelDB - 60 * dt) }
        pushTrail([])                         // the cloud fades out over a few frames
        frame.correlation *= 0.85
        width *= 0.85
        balance *= 0.85
        levelPower = 0
        frame.readout = .silent
        frame.isSilent = true
        for k in slowPower.indices { slowPower[k] = 0 }
        if !moving {
            frame = .silent
            trail = []
            settled = true
        }
    }

    /// Forget the input (after a seek or a source change).
    func reset() {
        lock.lock()
        for i in 0..<Self.ringSize { ringL[i] = 0; ringR[i] = 0 }
        lastWrite = 0
        lock.unlock()
    }
}
