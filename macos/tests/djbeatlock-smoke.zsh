#!/bin/zsh
# Finds how far apart the hits of two tracks are when the marked beats are wrong, on files made here.
set -euo pipefail
repo=${0:A:h:h:h}; app="$repo/macos/Mocawave"
temp=$(mktemp -d); trap 'rm -rf "$temp"' EXIT
cat > "$temp/Fixture.swift" <<'SWIFT'
import AVFoundation
@main struct Fixture {
    static let rate = 44_100.0
    /// A kick on every beat and a hat between them, or noise with no beat at all.
    static func track(_ url: URL, bpm: Double, first: Double, beats: Bool = true) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!, count = Int(40 * rate)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))!
        buffer.frameLength = AVAudioFrameCount(count)
        let out = buffer.floatChannelData!
        var seed: UInt64 = UInt64(bpm * 1000)
        func noise() -> Float { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Float(seed >> 40) / Float(1 << 23) - 1 }
        for index in 0..<count { out[0][index] = noise() * (beats ? 0.001 : 0.3) }
        if beats {
            for half in 0..<Int(39 * bpm / 30) {
                let start = Int((first + Double(half) * 30 / bpm) * rate)
                for index in 0..<4000 where start + index < count {
                    let time = Double(index) / rate
                    out[0][start + index] += half % 2 == 0 ? Float(exp(-time * 30) * sin(time * 2 * .pi * 60)) * 0.8 : noise() * Float(exp(-time * 120)) * 0.3
                }
            }
        }
        for index in 0..<count { out[1][index] = out[0][index] }
        try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2,
                                                    AVLinearPCMBitDepthKey: 16]).write(from: buffer)
    }
    static func main() throws {
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        let a = folder.appendingPathComponent("a.wav"), b = folder.appendingPathComponent("b.wav"), hiss = folder.appendingPathComponent("c.wav")
        try track(a, bpm: 122, first: 0.5); try track(b, bpm: 120, first: 0.3); try track(hiss, bpm: 120, first: 0, beats: false)
        let bar = 240 / 122.0, speed = 122.0 / 120.0
        func gap(_ to: URL, wrong: Double) -> Double? {
            DJBeatLock.gap(a, at: 0.5 + 2 * bar, to, at: 0.3 + wrong, length: 16 * bar, speed: speed, beat: bar / 4)
        }
        for wrong in [-0.06, -0.02, 0.055, 0.09] {
            let found = gap(b, wrong: wrong) ?? 0
            precondition(abs(found * speed + wrong) < 0.003, "\(wrong) off, found \(found)")
        }
        precondition(abs(gap(b, wrong: 0) ?? 0) < 0.003, "Right already")
        precondition(gap(hiss, wrong: 0.05) == nil, "Nothing to go by")
        print("PASS: hits meet even when the marked beat is wrong")
    }
}
SWIFT
swiftc -swift-version 5 -parse-as-library "$app"/{DJBeatLock,DJHeardSections,GridRefiner,Cues,MocaTheme,Camelot}.swift "$temp/Fixture.swift" -o "$temp/lock" 2>&1 | grep error: || true
"$temp/lock" "$temp"
