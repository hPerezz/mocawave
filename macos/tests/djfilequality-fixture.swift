import AVFoundation
import Foundation

/// Noise with everything in it, the same noise cut at 16 kHz as a low bitrate does, and real curves from both kinds of files.
@main struct FileQualityFixture {
    static func write(_ samples: [Float], to url: URL, settings: [String: Any]) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
        buffer.frameLength = buffer.frameCapacity
        for (index, sample) in samples.enumerated() { buffer.floatChannelData![0][index] = sample }
        try AVAudioFile(forWriting: url, settings: settings).write(from: buffer)
    }

    static func main() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var generator = SystemRandomNumberGenerator()
        let noise = (0..<220_500).map { _ in Float.random(in: -0.3...0.3, using: &generator) }
        let taps = 255, middle = taps / 2, edge = 2 * 16_000.0 / 44_100
        let filter = (0..<taps).map { n -> Float in
            let x = Double(n - middle), sinc = x == 0 ? edge : sin(.pi * edge * x) / (.pi * x)
            return Float(sinc * (0.42 - 0.5 * cos(2 * .pi * Double(n) / Double(taps - 1)) + 0.08 * cos(4 * .pi * Double(n) / Double(taps - 1))))
        }
        var cut = [Float](repeating: 0, count: noise.count - taps)
        noise.withUnsafeBufferPointer { noise in filter.withUnsafeBufferPointer { filter in
            for i in cut.indices { var sum: Float = 0; for t in 0..<taps { sum += noise[i + t] * filter[t] }; cut[i] = sum }
        } }
        let wav: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16]
        let aac: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000]
        let full = folder.appendingPathComponent("full.wav"), poor = folder.appendingPathComponent("poor.wav"), small = folder.appendingPathComponent("small.m4a")
        try write(noise, to: full, settings: wav); try write(cut, to: poor, settings: wav); try write(noise, to: small, settings: aac)

        guard let good = await DJFileQuality.read(full), let bad = await DJFileQuality.read(poor), let low = await DJFileQuality.read(small) else { fatalError("Unexpected: not read") }
        precondition(!good.isLow && good.warning == nil && good.label == "WAV", "Unexpected: \(good)")
        precondition(bad.isLow && (15.5...16.5).contains(bad.cut ?? 0) && bad.warning!.contains("kHz"), "Unexpected: \(bad)")
        precondition(low.isLow && low.kbps! < DJFileQuality.least && low.format == "AAC", "Unexpected: \(low)")
        precondition(try! JSONDecoder().decode(DJFileQuality.self, from: JSONEncoder().encode(bad)) == bad)
        let stamp = DJFileQuality.stamp(poor)!
        precondition(stamp == (bad.bytes, bad.modified))
        let missing = await DJFileQuality.read(folder.appendingPathComponent("none.wav"))
        precondition(missing == nil)

        // Real files. Cut: a 128 kbps source saved again as 320. Fine: hi-hats up to 20 kHz over a cut background, a soft fade, a cut at 18.5.
        precondition(DJFileQuality.cut([-16, -16, -17, -18, -21, -67, -72, -72, -71, -72, -72, -72, -72, -72, -72, -72]) == 16)
        precondition(DJFileQuality.cut([-9, -8, -11, -13, -14, -16, -19, -46, -63, -69, -69, -69, -71, -70, -71, -71]) == 17)
        precondition(DJFileQuality.cut([-7, -8, -11, -10, -24, -38, -37, -39, -36, -36, -41, -36, -42, -75, -79, -80]) == nil)
        precondition(DJFileQuality.cut([-20, -24, -29, -35, -40, -41, -44, -45, -47, -46, -47, -48, -49, -53, -54, -59]) == nil)
        precondition(DJFileQuality.cut([-9, -10, -12, -14, -15, -17, -20, -24, -34, -58, -59, -59, -59, -59, -59, -59]) == nil)
        print("PASS: file quality from the format and from where the sound stops")
    }
}
