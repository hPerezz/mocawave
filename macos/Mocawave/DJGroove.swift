import AVFoundation
import Combine
import CryptoKit
import Foundation

/// What the drums do, independent of tempo and of where the bar starts: how strongly kick, clap and
/// hats repeat after each sixteenth of a bar. Two tracks with close signatures lock together in a mix.
nonisolated struct DJGroove: Codable, Equatable, Sendable {
    /// 16 values per band, 0…1: self-similarity after 1…16 sixteenths.
    let kick: [Double]
    let clap: [Double]
    let hats: [Double]
    /// Share of the rhythm carried by each band.
    let balance: [Double]

    /// 0…1. Bands count by how much of the rhythm they carry in both tracks. The pattern matters more
    /// than how loud it repeats, which depends on the mix.
    func similarity(to other: DJGroove) -> Double {
        func gap(_ a: [Double], _ b: [Double]) -> Double {
            zip(a, b).reduce(0) { $0 + abs($1.0 - $1.1) } / Double(max(1, a.count))
        }
        func shape(_ curve: [Double]) -> [Double] {
            let top = max(0.15, curve.max() ?? 0)
            return curve.map { $0 / top }
        }
        var total = 0.0, weight = 0.0
        for (index, pair) in [(kick, other.kick), (clap, other.clap), (hats, other.hats)].enumerated() {
            let share = (balance[index] + other.balance[index]) / 2
            let distance = 0.7 * gap(shape(pair.0), shape(pair.1)) / 0.55 + 0.3 * gap(pair.0, pair.1) / 0.4
            total += share * max(0, 1 - distance)
            weight += share
        }
        let tilt = zip(balance, other.balance).reduce(0) { $0 + abs($1.0 - $1.1) } / 2
        return weight > 0 ? total / weight * (1 - 0.5 * tilt) : 0
    }

    /// A kick that clearly repeats on every beat. False only means it is not clear, not that it is broken.
    var isFourOnFloor: Bool {
        kick.count == 16 && kick[3] > 0.22 && kick[3] > 0.6 * max(kick[7], kick[15]) && kick[3] > kick[1] * 2
    }

    static func measure(_ url: URL, bpm: Int) -> DJGroove? {
        guard bpm > 0, let file = try? AVAudioFile(forReading: url) else { return nil }
        let rate = file.processingFormat.sampleRate
        guard rate > 0, file.length > Int64(rate * 20) else { return nil }
        let hop = Int(rate / 100)
        let window = AVAudioFrameCount(rate * 18)
        var sums = [[Double]](repeating: [Double](repeating: 0, count: 16), count: 3)
        var strength = [0.0, 0.0, 0.0]
        var used = 0.0
        for place in [0.3, 0.5, 0.7] {
            file.framePosition = min(AVAudioFramePosition(Double(file.length) * place), max(0, file.length - Int64(window)))
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: window),
                  (try? file.read(into: buffer, frameCount: window)) != nil, let data = buffer.floatChannelData else { continue }
            let onsets = bands(data, channels: Int(file.processingFormat.channelCount), frames: Int(buffer.frameLength), rate: rate, hop: hop)
            guard onsets[0].count > 900 else { continue }
            // The stored tempo is a whole number; follow the real one so late sixteenths stay aligned.
            let sixteenth = 6000 / Double(bpm) / 4
            let stretch = Swift.stride(from: 0.985, through: 1.015, by: 0.0025).max { a, b in
                repeats(onsets[0], sixteenth * 16 * a) + repeats(onsets[1], sixteenth * 16 * a)
                    < repeats(onsets[0], sixteenth * 16 * b) + repeats(onsets[1], sixteenth * 16 * b)
            } ?? 1
            for band in 0..<3 {
                strength[band] += onsets[band].reduce(0, +) / Double(onsets[band].count)
                for step in 1...16 { sums[band][step - 1] += max(0, repeats(onsets[band], sixteenth * stretch * Double(step))) }
            }
            used += 1
        }
        let total = strength.reduce(0, +)
        guard used > 0, total > 0 else { return nil }
        let curves = sums.map { $0.map { min(1, $0 / used) } }
        return DJGroove(kick: curves[0], clap: curves[1], hats: curves[2], balance: strength.map { $0 / total })
    }

    /// Rises in loudness, every 10 ms, for kick (< 120 Hz), clap (about 1–5 kHz) and hats (> 7 kHz).
    private static func bands(_ data: UnsafePointer<UnsafeMutablePointer<Float>>, channels: Int, frames: Int,
                              rate: Double, hop: Int) -> [[Double]] {
        func pole(_ hertz: Double) -> Double { 1 - exp(-2 * .pi * hertz / rate) }
        let cuts = [pole(120), pole(1000), pole(5000), pole(7000)]
        var first = [0.0, 0.0, 0.0, 0.0], second = first
        var energy = [0.0, 0.0, 0.0], levels = [[Double]](repeating: [], count: 3)
        for frame in 0..<frames {
            var sample = Double(data[0][frame])
            if channels > 1 { sample = (sample + Double(data[1][frame])) / 2 }
            for index in 0..<4 {
                first[index] += cuts[index] * (sample - first[index])
                second[index] += cuts[index] * (first[index] - second[index])
            }
            let clap = second[2] - second[1], hat = sample - second[3]
            energy[0] += second[0] * second[0]; energy[1] += clap * clap; energy[2] += hat * hat
            if (frame + 1) % hop == 0 {
                for band in 0..<3 { levels[band].append(log10(energy[band] / Double(hop) + 1e-7)); energy[band] = 0 }
            }
        }
        return levels.map { level in zip(level.dropFirst(), level).map { max(0, $0 - $1) } }
    }

    /// Normalised autocorrelation at a fractional lag, taking the best of the nearest 10 ms steps.
    private static func repeats(_ values: [Double], _ lag: Double) -> Double {
        let mean = values.reduce(0, +) / Double(values.count)
        let power = values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)
        guard power > 1e-9 else { return 0 }
        return [Int(lag), Int(lag) + 1].map { step -> Double in
            guard step < values.count else { return 0 }
            var sum = 0.0
            for index in step..<values.count { sum += (values[index] - mean) * (values[index - step] - mean) }
            return sum / Double(values.count - step) / power
        }.max()!
    }
}

/// Measures grooves in the background, only when something asks to compare them, and remembers them.
@MainActor
final class DJGrooveQueue: ObservableObject {
    nonisolated deinit {}

    @Published private(set) var results: [URL: DJGroove] = [:]
    private var known = Set<URL>()
    private var work: [(URL, Int)] = []
    private var running = 0
    private let directory: URL

    init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Mocawave-1.6/DJGroove", isDirectory: true)
    }

    func request(_ tracks: [(url: URL, bpm: Int)]) {
        for track in tracks where known.insert(track.url).inserted { work.append((track.url, track.bpm)) }
        while running < 2, !work.isEmpty { next() }
    }

    private func next() {
        guard !work.isEmpty else { return }
        let (url, bpm) = work.removeFirst()
        let directory = directory
        running += 1
        Task {
            let groove = await Task.detached(priority: .utility) { Self.load(url, bpm: bpm, directory: directory) }.value
            if let groove { results[url] = groove }
            running -= 1
            next()
        }
    }

    private nonisolated struct Entry: Codable {
        let version: Int, path: String, size: Int, modified: Date, bpm: Int
        let groove: DJGroove
    }

    nonisolated private static func load(_ url: URL, bpm: Int, directory: URL) -> DJGroove? {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard let values = try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = values.fileSize, let modified = values.contentModificationDate else { return nil }
        let name = SHA256.hash(data: Data(url.path.utf8)).map { String(format: "%02x", $0) }.joined()
        let file = directory.appendingPathComponent(name + ".json")
        if let data = try? Data(contentsOf: file), let entry = try? JSONDecoder().decode(Entry.self, from: data),
           entry.version == 1, entry.path == url.path, entry.size == size, entry.modified == modified, entry.bpm == bpm {
            return entry.groove
        }
        guard let groove = DJGroove.measure(url, bpm: bpm) else { return nil }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(Entry(version: 1, path: url.path, size: size, modified: modified, bpm: bpm, groove: groove))
            .write(to: file, options: .atomic)
        return groove
    }
}
