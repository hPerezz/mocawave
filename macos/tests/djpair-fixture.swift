import AVFoundation
import Foundation

/// What two neighbours fight over, the first kick and volume of a file, and copies at one volume.
@main struct Fixture {
    static func main() async throws {
        pairs()
        repairs()
        try files()
        print("PASS: low end, leads, feel, first kick, volume, cut peaks and copies")
    }

    static func pairs() {
        typealias Side = DJPair.Side
        func texts(_ a: Side, _ b: Side, _ mix: DJMix? = nil) -> [DJRub] { DJPair.rubs(a, b, mix: mix, length: mix == nil ? nil : 300) }
        precondition(texts(.init(), .init()).isEmpty)
        precondition(texts(.init(low: 3), .init(low: 1.5)).isEmpty && texts(.init(low: 1), .init(low: 4)).isEmpty)
        precondition(texts(.init(low: 3), .init(low: 1)).map(\.hard) == [false] && texts(.init(low: 4), .init(low: 0.5)).map(\.hard) == [true])

        // Another family is fine while it moves the same way.
        let rolling = DJSound(voice: 0, drums: 0.7, bass: 0.7, percussion: 0.7, aggressive: 0, dark: 0), song = DJSound(voice: 0, drums: 0.3, bass: 0.3, percussion: 0.3, aggressive: 0, dark: 0)
        precondition(texts(.init(style: "Deep House", sound: rolling), .init(style: "Indie Dance", sound: song)).count == 1)
        precondition(texts(.init(style: "Deep House", sound: rolling), .init(style: "Indie Dance", sound: rolling)).isEmpty)
        precondition(texts(.init(style: "Deep House", sound: rolling), .init(style: "Organic House", sound: song)).isEmpty)

        // The bass blocks tell the same story as the warning, and show without the listening models.
        func bass(_ low: Double) -> Int { DJSound.levels(nil, low: low)[0].value }
        precondition(DJSound.levels(rolling, low: -1).map(\.name) == ["Groove", "Vocals", "Bass"] && DJSound.levels(rolling, low: nil).count == 2 && DJSound.levels(nil, low: nil).isEmpty)
        precondition(bass(-0.5) == 4 && bass(-2.4) == 2 && bass(-9) == 1 && bass(0.4) == 5)
        for step in 0...50 { let low = 1 - Double(step) / 10; if low >= -3.5 { precondition(bass(low - DJPair.lowDrop) < bass(low), "\(low)") } }

        // Heard times decide when they are there; words only warn.
        precondition(texts(.init(vocals: "some", traits: ["Winding Sax Melody"]), .init(vocals: "lead")).map(\.hard) == [false])
        precondition(texts(.init(vocals: "lead"), .init(vocals: "lead")).isEmpty)
        let sax = DJTrackParts(solo: [.init(from: 200, to: 290)], searched: true), late = DJTrackParts(voice: [.init(from: 60, to: 120)], searched: true)
        let early = DJTrackParts(voice: [.init(from: 5, to: 50)], searched: true)
        let mix = DJMix(bars: 8, out: 270, into: 0, leaves: 30, overlap: 30)
        precondition(texts(.init(vocals: "lead", traits: ["Sax Solo"], parts: sax), .init(vocals: "lead", parts: late), mix).isEmpty)
        let clash = texts(.init(parts: sax), .init(parts: early), mix)
        precondition(clash.count == 1 && clash[0].hard && clash[0].text.contains("15s"), "\(clash)")
    }

    static func repairs() {
        func info(_ bpm: Int, _ key: String) -> DJTrackMetadata { .init(title: nil, artist: nil, duration: 300, bpm: bpm, key: key) }
        // Tempo or key alone can hide; together they stand out.
        precondition(DJSetTransition(info(124, "8A"), info(128, "8A")).fit != .jump && DJSetTransition(info(124, "10A"), info(124, "7A")).fit != .jump)
        precondition(DJSetTransition(info(124, "10A"), info(128, "7A")).fit == .jump)
        precondition(DJDropFit((info(128, "7A"), nil), after: (info(124, "10A"), nil), before: nil).light == .no)
        let good = DJDropFit((info(124, "8A"), nil), after: (info(124, "8A"), nil), before: nil)
        precondition(good.light == .yes && good.rubbed(by: []) == good)
        precondition(good.rubbed(by: [.init(hard: false, text: "a")]).light == .maybe && good.rubbed(by: [.init(hard: false, text: "a"), .init(hard: true, text: "b")]).reason.hasSuffix("b"))
    }

    static let rate = 44_100.0

    /// Twelve seconds of chords alone, then a kick every half second.
    static func song(_ gain: Float) -> [Float] {
        (0..<Int(rate * 90)).map { i in
            let t = Double(i) / rate
            var x = 0.12 * sin(2 * .pi * 440 * t) + 0.08 * sin(2 * .pi * 1234 * t)
            if t >= 12 { let since = (t - 12).truncatingRemainder(dividingBy: 0.5); x += 0.7 * exp(-since * 14) * sin(2 * .pi * 60 * since) }
            return max(-1, min(1, Float(x) * gain))
        }
    }

    static func write(_ sound: [Float], _ url: URL) throws {
        try autoreleasepool {
            let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 24])
            let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(sound.count))!
            buffer.frameLength = buffer.frameCapacity
            for channel in 0..<2 { sound.withUnsafeBufferPointer { buffer.floatChannelData![channel].update(from: $0.baseAddress!, count: sound.count) } }
            try file.write(from: buffer)
        }
    }

    static func files() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        // The reference tone of the loudness standard: a full-scale 997 Hz sine on one side reads -3.01, on both sides 0.
        let tone = temp.appendingPathComponent("tone.wav")
        try write((0..<Int(rate * 10)).map { Float(0.1 * sin(2 * .pi * 997 * Double($0) / rate)) }, tone)
        precondition(abs(DJLoudness.read(tone)!.lufs + 20) < 0.1, "\(DJLoudness.read(tone)!.lufs)")

        let quiet = temp.appendingPathComponent("quiet.wav"), loud = temp.appendingPathComponent("loud.wav")
        try write(song(0.3), quiet)
        try write(song(2.2), loud)
        let a = DJLoudness.read(quiet)!, b = DJLoudness.read(loud)!
        precondition(abs(a.kick! - 12) < 0.04 && abs(a.bar! - 2) < 0.002, "\(a)")
        precondition(a.clipped == 0 && !a.isHarsh && b.isHarsh && b.lufs - a.lufs > 12, "\(b)")

        let before = try Data(contentsOf: loud)
        for (url, known) in [(quiet, a), (loud, b)] {
            let copy = try DJLevelCopy.make(url, known, music: temp), now = DJLoudness.read(copy)!
            precondition(abs(now.lufs - DJLevelCopy.target) < 1.5 && now.peak <= DJLevelCopy.ceiling + 0.05 && now.clipped == 0, "\(url.lastPathComponent) \(now)")
            precondition(abs(now.kick! - 12) < 0.04)
            let lengths = try [copy, url].map { try AVAudioFile(forReading: $0).length }
            precondition(lengths[0] == lengths[1])
            func made() throws -> Date { try FileManager.default.attributesOfItem(atPath: copy.path)[.modificationDate] as! Date }
            let first = try made(), again = try DJLevelCopy.make(url, known, music: temp), second = try made()
            precondition(again == copy && first == second)
        }
        let after = try Data(contentsOf: loud), left = try FileManager.default.contentsOfDirectory(atPath: DJLevelCopy.folder(temp).path)
        precondition(after == before && left.count == 2, "\(left)")

        // A flat top gets round again, and what was not cut is not touched.
        let round = (0..<2000).map { Float(1.12 * sin(2 * .pi * 400 * Double($0) / rate)) }, cut = round.map { max(-1, min(1, $0)) }
        var mended = cut
        DJLevelCopy.mend(&mended)
        precondition(zip(mended, cut).allSatisfy { abs($1) >= 0.9995 || $0 == $1 } && mended.max()! > 1.02)
        let error = { (x: [Float]) in zip(x, round).reduce(Float(0)) { $0 + ($1.0 - $1.1) * ($1.0 - $1.1) } }
        precondition(error(mended) < error(cut) * 0.7, "\(error(mended)) \(error(cut))")
    }
}
