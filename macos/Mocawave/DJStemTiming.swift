import Accelerate
import AVFoundation

/// Local evidence only. Never requests a separation or downloads a render.
actor DJStemTiming {
    static let shared = DJStemTiming()
    struct Evidence: Sendable {
        var voice: [DJTrackParts.Span]?
        var kick: Double?
    }
    private struct Stamp: Equatable {
        let url: URL
        let size: Int
        let modified: Date
        init?(_ url: URL) {
            guard let info = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                  let size = info.fileSize, let modified = info.contentModificationDate else { return nil }
            self.url = url
            self.size = size
            self.modified = modified
        }
    }
    private var cache: [URL: ([Stamp], Evidence)] = [:]

    func read(_ url: URL) async -> Evidence? {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        var files: [String: URL] = [:]
        if let cached = await StemStore.shared.cached(for: url) {
            for file in cached.files { files[file.kind.rawValue] = file.url }
        }
        if files.isEmpty {
            let dir = await StemExport.directory(for: url.deletingPathExtension().lastPathComponent)
            guard let list = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return nil }
            for kind in ["vocals", "drums", "bass", "other", "guitar", "piano"] {
                let prefix = (dir.lastPathComponent + " - " + kind).lowercased()
                let matches = list.filter { $0.pathExtension.lowercased() == "wav" &&
                    $0.deletingPathExtension().lastPathComponent.lowercased().hasPrefix(prefix) }
                if matches.count == 1 { files[kind] = matches[0] }
            }
        }
        guard files["vocals"] != nil || files["drums"] != nil else { return nil }
        let paths = files.values.sorted { $0.path < $1.path }
        let key = ([url] + paths).compactMap(Stamp.init)
        guard key.count == paths.count + 1 else { return nil }
        if let old = cache[url], old.0 == key { return old.1 }
        // Matching filenames alone cannot distinguish different edits. Check the summed audio and trim delay.
        guard !Task.isCancelled, let offset = StemStore.measureOffset(stems: paths, source: url),
              offset.score >= StemStore.alignMinScore, let first = paths.first,
              let stem = try? AVAudioFile(forReading: first), let mix = try? AVAudioFile(forReading: url) else { return nil }
        let rate = stem.processingFormat.sampleRate
        let delay = Double(offset.lag) / rate
        let duration = Double(mix.length) / mix.processingFormat.sampleRate
        func valid(_ file: URL) -> Bool {
            guard let audio = try? AVAudioFile(forReading: file) else { return false }
            return abs(Double(audio.length) / rate - delay - duration) < 0.2
        }
        var result = Evidence()
        if let file = files["vocals"], valid(file), let voice = try? AVAudioFile(forReading: file),
           let levels = Self.levels(mix), let isolated = Self.levels(voice), !levels.isEmpty {
            let threshold = levels.sorted()[Int(Double(levels.count - 1) * 0.9)] - 22
            if threshold > -90 {
                result.voice = Self.spans(isolated, threshold: threshold, delay: delay)
            }
        }
        if let file = files["drums"], valid(file), !Task.isCancelled,
           let kick = DJLoudness.read(file)?.kick { result.kick = max(0, kick - delay) }
        guard !Task.isCancelled else { return nil }
        cache[url] = (key, result)
        return result
    }

    /// 250 ms RMS windows, as in the vocal reference measurement in api/src/parts.py.
    private static func levels(_ file: AVAudioFile) -> [Double]? {
        let format = file.processingFormat, count = AVAudioFrameCount(format.sampleRate / 4)
        guard count > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count) else { return nil }
        var levels: [Double] = []
        do {
            while !Task.isCancelled {
                try file.read(into: buffer)
                guard buffer.frameLength == count, let channels = buffer.floatChannelData else { break }
                var mono = Array(UnsafeBufferPointer(start: channels[0], count: Int(count)))
                for channel in 1..<Int(format.channelCount) {
                    vDSP_vadd(mono, 1, channels[channel], 1, &mono, 1, vDSP_Length(count))
                }
                let level = vDSP.rootMeanSquare(mono) / Float(format.channelCount)
                levels.append(20 * log10(Double(level) + 1e-7))
            }
        } catch { return nil }
        return levels
    }

    nonisolated static func spans(_ levels: [Double], threshold: Double, delay: Double) -> [DJTrackParts.Span] {
        func passages(_ cut: Double) -> [(Double, Double)] {
            var found: [(Double, Double)] = []
            for i in levels.indices where levels[i] > cut {
                let start = Double(i) * 0.25 - delay
                if let last = found.last, start - last.1 <= 6 {
                    found[found.count - 1].1 = start + 0.25
                } else { found.append((max(0, start), start + 0.25)) }
            }
            return found.filter { $0.1 - $0.0 >= 1.5 }
        }
        let variants = [passages(threshold - 3), passages(threshold + 3)]
        return passages(threshold).map { start, end in
            let stable = variants.allSatisfy { list in
                list.contains { abs($0.0 - start) <= 0.5 && abs($0.1 - end) <= 0.5 }
            }
            return .init(from: start, to: end, confidence: stable ? .high : .medium)
        }
    }
}
