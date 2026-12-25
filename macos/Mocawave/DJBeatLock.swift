import Accelerate
import AVFoundation
import Foundation

/// Listens to the stretch two tracks share and finds how far apart their hits really are. The marked beat of a track can
/// be tens of milliseconds off, which nobody sees on screen and everybody hears in the hats.
nonisolated enum DJBeatLock {
    /// Seconds of the mix that are compared.
    static let longest = 40.0

    /// Seconds of the mix the next track is late (positive) or early at the marked beats. nil when the sound does not tell.
    static func gap(_ from: URL, at start: Double, _ to: URL, at into: Double, length: Double, speed: Double, beat: Double) -> Double? {
        let length = min(length, longest)
        guard let ours = listen(from, at: start, seconds: length, speed: 1),
              let theirs = listen(to, at: into, seconds: length, speed: speed) else { return nil }
        return gap(ours, theirs, beat: beat)
    }

    /// Energy per millisecond of the mix, so a track that will be slowed down is measured slowed down.
    private static func listen(_ url: URL, at start: Double, seconds: Double, speed: Double) -> GridRefiner.Fine? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let format = file.processingFormat, rate = format.sampleRate
        let first = AVAudioFramePosition(max(0, start) * rate)
        let count = min(AVAudioFrameCount(seconds * speed * rate), AVAudioFrameCount(max(0, file.length - first)))
        guard count > AVAudioFrameCount(rate), let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count) else { return nil }
        file.framePosition = first
        guard (try? file.read(into: buffer, frameCount: count)) != nil, let data = buffer.floatChannelData else { return nil }
        var mono = [Float](repeating: 0, count: Int(buffer.frameLength))
        for channel in 0..<Int(format.channelCount) {
            vDSP.add(mono, UnsafeBufferPointer(start: data[channel], count: mono.count), result: &mono)
        }
        var splitter = GridRefiner.Splitter(rate: rate * speed, top: 5000)
        splitter.add(mono)
        return splitter.fine
    }

    /// Where each band starts to rise, one value per millisecond.
    private static func hits(_ band: [Float]) -> [Float] {
        guard band.count > 40 else { return [] }
        let smooth = vDSP.slidingWindowSum(band, usingWindowLength: 5)
        let logs = vForce.log10(vDSP.add(max(vDSP.maximum(smooth) * 1e-4, 1e-13), smooth))
        return vDSP.threshold(vDSP.subtract(logs[10...], logs[..<(logs.count - 10)]), to: 0, with: .clampToThreshold)
    }

    /// How alike two stretches are with the second moved by each of `-reach...reach` milliseconds.
    private static func alike(_ a: ArraySlice<Float>, _ b: ArraySlice<Float>, reach: Int) -> [Float] {
        let x = vDSP.add(-vDSP.mean(a), a), y = vDSP.add(-vDSP.mean(b), b)
        let size = (vDSP.sumOfSquares(x) * vDSP.sumOfSquares(y)).squareRoot()
        guard size > 0 else { return [Float](repeating: 0, count: 2 * reach + 1) }
        return (-reach...reach).map { move in
            let count = x.count - abs(move)
            return vDSP.dot(x[max(0, -move)..<(max(0, -move) + count)], y[max(0, move)..<(max(0, move) + count)]) / size
        }
    }

    static func gap(_ a: GridRefiner.Fine, _ b: GridRefiner.Fine, beat: Double) -> Double? {
        // Kicks and hats. Voices and chords in between start late and would pull the answer their way.
        let reach = Int(beat * 500), bands = [(a.low, b.low, Float(0.35)), (a.high, b.high, 0.65)]
        let pairs = bands.map { (hits($0.0), hits($0.1), $0.2) }
        guard let count = pairs.map({ min($0.0.count, $0.1.count) }).min(), count > 8 * reach else { return nil }
        /// The best move for a stretch. Hats repeat every half beat, so a move that is nearly as good and shorter wins.
        func best(_ range: Range<Int>) -> (move: Int, score: Float, still: Float) {
            var sum = [Float](repeating: 0, count: 2 * reach + 1)
            for (x, y, weight) in pairs { sum = vDSP.add(sum, vDSP.multiply(weight, alike(x[range], y[range], reach: reach))) }
            let judged: [Float] = sum.indices.map { index in
                let far = Float(abs(index - reach)) / Float(reach)
                return sum[index] - 0.2 * far
            }
            let top = judged.firstIndex(of: vDSP.maximum(judged)) ?? reach
            return (top - reach, sum[top], sum[reach])
        }
        let whole = best(0..<count)
        guard whole.score > 0.2, whole.score > whole.still + 0.02 else { return nil }
        // A chance likeness does not repeat: most stretches of eight beats have to agree, give or take half a beat.
        let step = 16 * reach
        if count >= 2 * step {
            let parts = stride(from: 0, through: count - step, by: step).map { best($0..<($0 + step)).move }
            let agree = parts.filter { part in
                let apart = abs(part - whole.move) % reach
                return min(apart, reach - apart) <= 15
            }
            guard agree.count * 2 > parts.count else { return nil }
        }
        return Double(whole.move) / 1000
    }
}
