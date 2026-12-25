import Accelerate
import AVFoundation

/// Copies of a set's tracks at one volume, for players that cannot even it out. The artist's own files are only read.
/// Loud tracks come down, so next to nothing is squeezed; a gentle limiter only catches what a quiet track gains.
nonisolated enum DJLevelCopy {
    static let key = "DJExport.level"
    static var isOn: Bool { UserDefaults.standard.bool(forKey: key) }
    /// The same number for every set, so tracks from two exports also match.
    static let target = -11.5
    /// Room for what lies between samples, in dB.
    static let ceiling = -1.0

    static func folder(_ music: URL) -> URL { music.appendingPathComponent("Mocawave/Same volume", isDirectory: true) }

    /// Where the copy of a track goes. The digest keeps two files with one name apart, and a changed original gets a new copy.
    static func place(_ url: URL, _ loudness: DJLoudness, music: URL) -> URL {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in "\(url.path)|\(loudness.bytes)|\(Int(loudness.modified))|\(target)".utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        let name = String(url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: ":", with: "-").prefix(120))
        return folder(music).appendingPathComponent("\(name) [\(String(hash, radix: 16).suffix(6))].wav")
    }

    /// Room the copies still to be made will take, in bytes.
    static func room(_ tracks: [URL], _ loudness: [URL: DJLoudness], durations: [URL: Double], music: URL) -> Double {
        tracks.reduce(0) { sum, url in
            guard let known = loudness[url], !FileManager.default.fileExists(atPath: place(url, known, music: music).path) else { return sum }
            return sum + (durations[url] ?? 360) * 48_000 * 6
        }
    }

    /// Writes the copy unless it is there. The samples keep their places, so every cue still falls where it did.
    static func make(_ url: URL, _ loudness: DJLoudness, music: URL) throws -> URL {
        let target = place(url, loudness, music: music)
        guard !FileManager.default.fileExists(atPath: target.path) else { return target }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let file = try AVAudioFile(forReading: url), format = file.processingFormat
        guard file.length > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)) else { throw CocoaError(.fileReadCorruptFile) }
        try file.read(into: buffer)
        guard let data = buffer.floatChannelData, buffer.frameLength > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let count = Int(buffer.frameLength), channels = Int(format.channelCount)
        var sound = (0..<channels).map { Array(UnsafeBufferPointer(start: data[$0], count: count)) }
        level(&sound, by: Self.target - loudness.lufs, rate: format.sampleRate)
        for channel in 0..<channels { sound[channel].withUnsafeBufferPointer { data[channel].update(from: $0.baseAddress!, count: count) } }

        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let draft = target.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).wav")
        do {
            // Closed before it is moved, or its last seconds would be missing.
            try autoreleasepool {
                let out = try AVAudioFile(forWriting: draft, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: format.sampleRate,
                                          AVNumberOfChannelsKey: channels, AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false],
                                          commonFormat: .pcmFormatFloat32, interleaved: format.isInterleaved)
                try out.write(from: buffer)
            }
            try FileManager.default.moveItem(at: draft, to: target)
        } catch {
            try? FileManager.default.removeItem(at: draft)
            throw error
        }
        return target
    }

    /// Mends the peaks that were cut flat, sets the volume, and holds what would still go over the ceiling.
    static func level(_ sound: inout [[Float]], by decibels: Double, rate: Double) {
        let gain = Float(pow(10, decibels / 20)), top = Float(pow(10, ceiling / 20))
        for channel in sound.indices {
            mend(&sound[channel])
            sound[channel] = vDSP.multiply(gain, sound[channel])
        }
        guard let count = sound.first?.count, count > 1 else { return }
        // The highest point of both sides, also between samples, decides for both: the picture does not lean.
        var need = [Float](repeating: 1, count: count), over = false
        for channel in sound {
            channel.withUnsafeBufferPointer { x in
                need.withUnsafeMutableBufferPointer { need in
                    for start in stride(from: 0, to: count, by: 512) {
                        let part = start..<min(count, start + 512)
                        guard vDSP.maximumMagnitude(x[part]) > top * 0.7 else { continue }
                        for i in part {
                            var high = abs(x[i])
                            if high > top * 0.7, i > 0, i + 2 < count {
                                let near = 9 * (x[i] + x[i + 1]), far = x[i - 1] + x[i + 2]
                                high = max(high, abs(near - far) / 16)
                            }
                            if high > top { need[i] = min(need[i], top / high); over = true }
                        }
                    }
                }
            }
        }
        guard over else { return }
        // Down before the peak arrives (3 ms) and back up slowly (120 ms), so the beat keeps its shape.
        let ahead = max(1, Int(rate * 0.003)), back = Float(1 - exp(-1 / (rate * 0.12)))
        var held = need
        held.withUnsafeMutableBufferPointer { held in
            for i in stride(from: count - 2, through: 0, by: -1) where held[i + 1] < 1 {
                held[i] = min(held[i], held[i + 1] + (1 - held[i + 1]) / Float(ahead) + 1e-5)
            }
            var now: Float = 1
            for i in 0..<count {
                now = held[i] < now ? held[i] : now + (held[i] - now) * back
                held[i] = now
            }
        }
        for channel in sound.indices { sound[channel] = vDSP.clip(vDSP.multiply(sound[channel], held), to: -top...top) }
    }

    /// A peak cut flat gets its round top back, guessed from how it rose and fell. Long flats are a sound of their own and stay.
    static func mend(_ x: inout [Float]) {
        var i = 2
        while i < x.count - 3 {
            if i % 512 == 0, i + 512 < x.count, vDSP.maximumMagnitude(x[i..<i + 512]) < 0.9995 { i += 512; continue }
            guard abs(x[i]) >= 0.9995 else { i += 1; continue }
            var end = i
            while end + 1 < x.count, abs(x[end + 1]) >= 0.9995, (x[end + 1] > 0) == (x[i] > 0) { end += 1 }
            let length = end - i + 1
            if length >= 3, length <= 32, end + 2 < x.count {
                let span = Float(length + 1), from = x[i - 1], to = x[end + 1]
                let rise = (from - x[i - 2]) * span, fall = (x[end + 2] - to) * span
                for n in i...end {
                    let t = Float(n - i + 1) / span, t2 = t * t, t3 = t2 * t
                    let guess = (2 * t3 - 3 * t2 + 1) * from + (t3 - 2 * t2 + t) * rise + (3 * t2 - 2 * t3) * to + (t3 - t2) * fall
                    // Never lower than what is there, and at most 3 dB more.
                    let most = abs(x[n]) * 1.41
                    x[n] = x[n] > 0 ? min(most, max(x[n], guess)) : max(-most, min(x[n], guess))
                }
            }
            i = end + 1
        }
    }
}
