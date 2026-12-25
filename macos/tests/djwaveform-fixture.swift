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
