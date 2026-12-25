import AVFoundation
import Foundation

@main
struct Fixture {
    static func main() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("DJWaveformFixture-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }

        func makeWave(_ name: String, frames: AVAudioFrameCount,
                      level: (Int) -> Float) throws -> URL {
            let url = directory.appendingPathComponent(name + ".wav")
            let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
            buffer.frameLength = frames
            let data = buffer.floatChannelData!
            for frame in 0..<Int(frames) {
                data[0][frame] = level(frame)
                data[1][frame] = -data[0][frame]
            }
            try file.write(from: buffer)
            return url
        }

        let track = try makeWave("antiphase", frames: 96 * 2000) { frame in
            switch frame / 2000 {
            case 0..<24: return 0.4
            case 24..<48: return 0.04
            case 48..<72: return 0.8
            default: return 0.2
            }
        }
        let levels = DJWaveformReader.read(track)!
        precondition(levels.count == 96)
        precondition(levels.allSatisfy { (0...1).contains($0) })
        for index in 0..<96 {
            let expected: Float = index < 24 ? 0.5 : index < 48 ? 0.05 : index < 72 ? 1 : 0.25
            precondition(abs(levels[index] - expected) < 0.02, "Unexpected level at bin \(index)")
        }

        // One part each of lows, mids and highs, then silence: each fills its own band, and little is left in the others.
        let tones = try makeWave("tones", frames: 96 * 2000) { frame in
            let (hz, level) = [(60.0, 0.5), (1_000, 0.5), (9_000, 0.5), (0, 0)][frame / 48_000]
            return Float(sin(2 * .pi * hz * Double(frame) / 48_000) * level)
        }
        // Both sides alike: the bands are read from the two together.
        let mono = directory.appendingPathComponent("mono.wav"), format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
        do {
            let source = try AVAudioFile(forReading: tones), sound = AVAudioPCMBuffer(pcmFormat: source.processingFormat, frameCapacity: 192_000)!
            try source.read(into: sound)
            let one = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 192_000)!
            one.frameLength = sound.frameLength
            one.floatChannelData![0].update(from: sound.floatChannelData![0], count: Int(sound.frameLength))
            try AVAudioFile(forWriting: mono, settings: format.settings).write(from: one)
        }
        let split = DJWaveformReader.bars(mono)!
        precondition(split.hasBands)
        for (bin, full) in [(12, 0), (36, 1), (60, 2), (84, 3)] {
            for (band, levels) in [split.low!, split.mid!, split.high!].enumerated() {
                precondition(band == full ? levels[bin] > 235 : levels[bin] < 64, "Band \(band) at \(bin): \(levels[bin])")
            }
        }

        let silence = try makeWave("silence", frames: 1000) { _ in 0 }
        precondition(DJWaveformReader.read(silence) == Array(repeating: 0, count: 96))
        let short = try makeWave("short", frames: 3) { _ in 0.3 }
        precondition(DJWaveformReader.read(short) == Array(repeating: 1, count: 96))
        let malformed = directory.appendingPathComponent("invalid.wav")
        try Data("invalid".utf8).write(to: malformed)
        precondition(DJWaveformReader.read(malformed) == nil)
        precondition(DJWaveformReader.read(directory) == nil)
        precondition(DJWaveformReader.read(URL(string: "https://example.invalid/audio.wav")!) == nil)
        print("DJ waveform fixture passed")
    }
}
