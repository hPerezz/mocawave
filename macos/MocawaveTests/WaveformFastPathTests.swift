import Accelerate
import AVFoundation
import XCTest
@testable import Mocawave

final class WaveformFastPathTests: XCTestCase {
    private static let fftSize = 4096
    private static let bassMinHz: Float = 20
    private static let bassMaxHz: Float = 250

    func testMonoAndStereoMatchLegacyAcrossBoundaries() throws {
        for channels in [1, 2] {
            for (frames, targets) in [(18_317, [1, 3, 7, 43]), (4096, [1, 3]), (11, [1, 3, 20, 0]), (1, [1])] {
                let sampleRate: Double = 44_100
                let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: AVAudioChannelCount(channels)))
                let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
                pcm.frameLength = AVAudioFrameCount(frames)
                let data = try XCTUnwrap(pcm.floatChannelData)
                var mono = [Float](repeating: 0, count: frames)
                for frame in 0..<frames {
                    var sum: Float = 0
                    for channel in 0..<channels {
                        let time = Float(frame) / Float(sampleRate)
                        let signal = sinf(time * 2 * .pi * Float(91 + channel * 37)) * Float(frame % 373) / 373
                        data[channel][frame] = signal
                        sum += signal
                    }
                    mono[frame] = sum * (1 / Float(channels))
                }

                let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
                defer { try? FileManager.default.removeItem(at: url) }
                do {
                    let file = try AVAudioFile(forWriting: url, settings: format.settings)
                    try file.write(from: pcm)
                }
                for target in targets {
                    let expected = try Self.legacy(mono: mono, sampleRate: Float(sampleRate), targetSamples: target)
                    let actual = try WaveformAnalyzer.analyze(url: url, targetSamples: target)
                    XCTAssertEqual(actual, expected, "channels=\(channels), frames=\(frames), target=\(target)")
                }
            }
        }
    }

    // Reference implementation retained independently to check legacy bin and last-bin behavior.
    private static func legacy(mono: [Float], sampleRate: Float, targetSamples: Int) throws -> [Float] {
        let totalFrames = Int64(mono.count)
        guard totalFrames > 0 else { return [] }

        let maxTarget = Int(min(totalFrames, Int64(Int.max)))
        let clampedTarget = max(1, min(targetSamples, maxTarget))
        let framesPerSample = Double(totalFrames) / Double(clampedTarget)

        let log2n = vDSP_Length(log2(Float(fftSize)))
        guard let fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(FFT_RADIX2)) else {
            throw WaveformAnalyzer.WaveformError.fftSetupFailed
        }
        defer { vDSP_destroy_fftsetup(fftSetup) }

        var hannWindow = [Float](repeating: 0, count: fftSize)
        vDSP_hann_window(&hannWindow, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))

        var fftBuffer = [Float](repeating: 0, count: fftSize)
        var fftBufferPos = 0
        var samples = [Float](repeating: 0, count: clampedTarget)
        var currentSample = 0
        var currentBassEnergy: Float = 0
        var fftCountInSample = 0
        var frameIndex: Int64 = 0

        let monoData = mono
        let frameLength = mono.count
        do {
            for frame in 0..<frameLength {
                if frame.isMultiple(of: 1024) {
                    try Task.checkCancellation()
                }

                fftBuffer[fftBufferPos] = monoData[frame]
                fftBufferPos += 1

                if fftBufferPos >= fftSize {
                    let energy = bassEnergy(
                        from: fftBuffer, count: fftSize,
                        fftSetup: fftSetup, window: hannWindow,
                        sampleRate: sampleRate
                    )
                    currentBassEnergy += energy
                    fftCountInSample += 1
                    fftBufferPos = 0
                }

                frameIndex += 1
                let sampleIndex = Int(Double(frameIndex) / framesPerSample)
                if sampleIndex > currentSample {
                    if fftBufferPos > 0 {
                        for index in fftBufferPos..<fftSize { fftBuffer[index] = 0 }
                        let energy = bassEnergy(
                            from: fftBuffer, count: fftBufferPos,
                            fftSetup: fftSetup, window: hannWindow,
                            sampleRate: sampleRate
                        )
                        currentBassEnergy += energy
                        fftCountInSample += 1
                        fftBufferPos = 0
                    }
                    samples[currentSample] = fftCountInSample > 0
                        ? currentBassEnergy / Float(fftCountInSample) : 0
                    currentBassEnergy = 0
                    fftCountInSample = 0
                    currentSample = min(sampleIndex, clampedTarget - 1)
                }
            }
        }

        if currentSample < samples.count {
            if fftBufferPos > 0 {
                for index in fftBufferPos..<fftSize { fftBuffer[index] = 0 }
                let energy = bassEnergy(
                    from: fftBuffer, count: fftBufferPos,
                    fftSetup: fftSetup, window: hannWindow,
                    sampleRate: sampleRate
                )
                currentBassEnergy += energy
                fftCountInSample += 1
            }
            samples[currentSample] = fftCountInSample > 0
                ? currentBassEnergy / Float(fftCountInSample) : 0
        }

        normalize(&samples)
        return samples
    }


    private static func bassEnergy(
        from buffer: UnsafePointer<Float>,
        count: Int,
        fftSetup: FFTSetup,
        window: UnsafePointer<Float>,
        sampleRate: Float
    ) -> Float {
        let n = fftSize
        let halfN = n / 2

        // Copy and apply Hann window
        var windowed = [Float](repeating: 0, count: n)
        vDSP_vmul(buffer, 1, window, 1, &windowed, 1, vDSP_Length(count))
        // Zero-pad if count < n (already zero from initialization)

        // Pack into split complex for real FFT
        var realp = [Float](repeating: 0, count: halfN)
        var imagp = [Float](repeating: 0, count: halfN)

        realp.withUnsafeMutableBufferPointer { realBuf in
            imagp.withUnsafeMutableBufferPointer { imagBuf in
                var splitComplex = DSPSplitComplex(
                    realp: realBuf.baseAddress!,
                    imagp: imagBuf.baseAddress!
                )
                windowed.withUnsafeBufferPointer { windowedBuf in
                    let typePtr = windowedBuf.baseAddress!
                        .withMemoryRebound(to: DSPComplex.self, capacity: halfN) { $0 }
                    vDSP_ctoz(typePtr, 2, &splitComplex, 1, vDSP_Length(halfN))
                }
                // Perform FFT
                let log2n = vDSP_Length(log2(Float(n)))
                vDSP_fft_zrip(fftSetup, &splitComplex, 1, log2n, FFTDirection(FFT_FORWARD))

                // Compute magnitudes squared
                var magnitudes = [Float](repeating: 0, count: halfN)
                vDSP_zvmags(&splitComplex, 1, &magnitudes, 1, vDSP_Length(halfN))

                // Sum bass bins (bassMinHz to bassMaxHz)
                let binResolution = sampleRate / Float(n)
                let minBin = max(1, Int(bassMinHz / binResolution))
                let maxBin = min(halfN - 1, Int(bassMaxHz / binResolution))

                if maxBin >= minBin {
                    let binCount = maxBin - minBin + 1
                    var sum: Float = 0
                    vDSP_sve(magnitudes.withUnsafeBufferPointer { $0.baseAddress! + minBin }, 1, &sum, vDSP_Length(binCount))
                    // RMS-like: sqrt of mean magnitude squared
                    let mean = sum / Float(binCount)
                    let result = sqrtf(mean)
                    // Store in realp[0] to get it out of the closure
                    realBuf.baseAddress![0] = result
                } else {
                    realBuf.baseAddress![0] = 0
                }
            }
        }
        return realp[0]
    }


    private static func normalize(_ samples: inout [Float]) {
        guard !samples.isEmpty else { return }

        // Vectorized max finding
        var maxSample: Float = 0
        vDSP_maxv(samples, 1, &maxSample, vDSP_Length(samples.count))

        guard maxSample > 0 else { return }

        // Vectorized division to normalize to 0-1
        vDSP_vsdiv(samples, 1, &maxSample, &samples, 1, vDSP_Length(samples.count))

        // Apply power curve for more contrast on bass energy
        // pow(x, 0.4) gives more punch than sqrt (0.5)
        var count = Int32(samples.count)
        let exponent = Float(0.4)
        // vvpowf(result, exponent, base, count) = base[i]^exponent[i]
        var expArray = [Float](repeating: exponent, count: samples.count)
        vvpowf(&samples, &expArray, samples, &count)
    }

}
