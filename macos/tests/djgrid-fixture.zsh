#!/bin/zsh
# The beat on the kick, the "1", how sure it is, the artist's own "1", and Rekordbox's clock, on the production code.
set -euo pipefail
repo=${0:A:h:h:h}
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
cat > "$temp/Fixture.swift" <<'SWIFT'
import AVFoundation

@main struct Fixture {
    static let rate = 44_100.0

    /// Four minutes of kicks from `first`, a bass between them, and sections that change every 16 bars on the "1".
    static func track(bpm: Double, first: Double, one: Int, to url: URL) throws {
        let beat = 60 / bpm, count = Int(240 * rate)
        let buffer = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!, frameCapacity: AVAudioFrameCount(count))!
        buffer.frameLength = AVAudioFrameCount(count)
        let out = buffer.floatChannelData![0]
        for i in 0..<count { out[i] = 0 }
        var random = SystemRandomNumberGenerator()
        for k in 0..<Int((239 - first) / beat) {
            let at = first + Double(k) * beat
            let section = max(0, k - one) / 64
            func add(_ start: Double, _ length: Double, _ sound: (Double) -> Double) {
                let from = Int((start * rate).rounded())
                for i in 0..<Int(length * rate) where from + i < count { out[from + i] += Float(sound(Double(i) / rate)) }
            }
            if section % 4 != 2 { add(at, 0.2) { 0.7 * exp(-$0 * 18) * sin(2 * .pi * (50 * $0 + 4 * (1 - exp(-$0 * 40)))) } }
            if section > 0, section % 4 != 2 { add(at + beat / 2, beat * 0.45) { 0.25 * min(1, $0 * 60) * sin(2 * .pi * 60 * $0) } }
            if section % 2 == 1 { add(at + beat / 2, 0.04) { 0.12 * exp(-$0 * 90) * Double.random(in: -1...1, using: &random) } }
            if section >= 2 { add(at, beat) { 0.06 * sin(2 * .pi * 440 * $0) } }
        }
        try AVAudioFile(forWriting: url, settings: buffer.format.settings).write(from: buffer)
    }

    static func main() throws {
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        // Whole and broken tempos, any first beat, any beat as the "1".
        for (bpm, first, one) in [(124.0, 0.213, 0), (128, 0.05, 2), (121.37, 0.4, 1), (126, 0.317, 3)] {
            let url = folder.appendingPathComponent("\(bpm).wav")
            try track(bpm: bpm, first: first, one: one, to: url)
            guard let grid = try CueDetector.analyze(url: url, bpmHint: bpm.rounded()).grid else { preconditionFailure("no grid") }
            let real = first + Double(one) * 60 / bpm
            for time in [real, real + 100 * 240 / bpm] {
                let miss = time - grid.nearestBarTime(to: time)
                precondition(abs(miss) < 0.008, "\(bpm): the \"1\" is \(Int(miss * 1000)) ms away")
            }
            precondition(grid.isSure, "\(bpm): only \(grid.confidence ?? 0) sure")
        }

        // The artist's "1" moves the bars and the sections found on them, and a new reading keeps it.
        let mine = Cue(kind: .cue, time: 3.3, confidence: 1, isManual: true)
        let read = CueAnalysis(grid: BeatGrid(bpm: 120, downbeat: 0.5, confidence: 0.4), cues: [Cue(kind: .drop, time: 64.5, confidence: 0.9), mine])
        precondition(read.grid?.isSure == false)
        let marked = read.marking(one: 31.05)      // half a second off the old bars: one beat later
        precondition(marked.grid!.isSure && abs(marked.grid!.downbeat - 1) < 1e-9)
        precondition(abs(marked.cues[0].time - 65) < 0.001 || abs(marked.cues[0].time - 63) < 0.001)
        precondition(marked.cues[1].time == 3.3)
        let again = CueAnalysis(grid: BeatGrid(bpm: 120, downbeat: 0.49, confidence: 0.95), cues: []).keeping(marked)
        precondition(abs(again.grid!.downbeat - 0.99) < 1e-9 && again.grid!.isMarked == true && again.cues == [mine])
        let old = try JSONDecoder().decode(BeatGrid.self, from: Data(#"{"bpm":120,"downbeat":0.5,"beatsPerBar":4}"#.utf8))
        precondition(old.confidence == nil && !old.isSure)

        // Rekordbox's clock: nothing for WAV, and one fixed delay for each kind of MP3.
        func frame(_ word: String?, encoder: String = "", delay: Int = 0) -> [UInt8] {
            var bytes: [UInt8] = [0xFF, 0xFB, 0x90, 0x00] + [UInt8](repeating: 0, count: 396)
            guard let word else { return bytes }
            bytes.replaceSubrange(36..<40, with: Array(word.utf8))
            bytes[43] = 0x0F
            let at = 44 + 4 + 4 + 100 + 4
            bytes.replaceSubrange(at..<(at + encoder.utf8.count), with: Array(encoder.utf8))
            bytes[at + 21] = UInt8(delay >> 4)
            bytes[at + 22] = UInt8(delay & 15) << 4
            return bytes
        }
        func samples(_ frame: [UInt8]) -> Int { Int((DJRekordboxClock.offset(frame: frame) * rate).rounded()) }
        precondition(samples(frame(nil)) == 529)
        precondition(samples(frame("Info", encoder: "Lavc60.31", delay: 576)) == 1105)
        precondition(samples(frame("Info", encoder: "LAME3.100", delay: 576)) == 2257)
        precondition(DJRekordboxClock.offset(folder.appendingPathComponent("124.0.wav")) == 0)
        // Through the file, behind a tag with a picture in it, and into the XML.
        let mp3 = folder.appendingPathComponent("kick.mp3")
        try Data(Array("ID3".utf8) + [3, 0, 0, 0, 0, 0x4E, 0x20] + [UInt8](repeating: 0xFF, count: 10_016) + frame("Info", encoder: "LAME3.100", delay: 576)).write(to: mp3)
        precondition(abs(DJRekordboxClock.offset(mp3) - 2257 / rate) < 1e-9)
        let xml = String(decoding: try DJRekordboxXML.encode(name: "Set", tracks: [.init(url: mp3, title: "A", artist: "B", duration: 100, cues: [mine])]), as: UTF8.self)
        precondition(xml.contains("Start=\"3.351\""))
        print("Grid fixture passed")
    }
}
SWIFT
swiftc -O -swift-version 5 "$temp/Fixture.swift" "$repo"/macos/Mocawave/{GridRefiner,CueDetector,StructureDecoder,Cues,DJHeardSections,Camelot,MocaTheme,DJCueCode,DJRekordboxXML}.swift -o "$temp/fixture" 2>&1 | grep -E "error" || true
"$temp/fixture" "$temp"
