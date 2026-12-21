// Run from the repository root:
// swiftc -swift-version 6 Mocawave/DJAnalysisQueue.swift scripts/tests/djqueue-fixture.swift -o /tmp/djqueue-fixture
// /tmp/djqueue-fixture
import AVFoundation
import Foundation

@main struct Fixture {
    @MainActor static func main() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("moca-queue-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let good = directory.appendingPathComponent("audio.wav")
        let missing = directory.appendingPathComponent("missing.wav")
        let bad = directory.appendingPathComponent("invalid.wav")
        try Data("invalid".utf8).write(to: bad)
        let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44100)!
        buffer.frameLength = 44100
        do {
            let file = try AVAudioFile(forWriting: good, settings: format.settings)
            try file.write(from: buffer)
        }
        let cache = directory.appendingPathComponent("cache")
        let queue = DJAnalysisQueue(cacheDirectory: cache)
        queue.enqueue([good, good, missing, bad])
        queue.enqueue([good, missing])
        precondition(queue.pending.count == 3)
        while !queue.pending.isEmpty {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        precondition(queue.results.count == 1)
        precondition(abs((queue.results[good]?.duration ?? 0) - 1) < 0.01)
        precondition(queue.failed == [missing, bad])
        queue.enqueue([good, missing])
        while !queue.pending.isEmpty {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        precondition(queue.failed.contains(missing))
        let cacheOnly = DJAnalysisQueue(cacheDirectory: cache, reader: { _ in nil })
        cacheOnly.enqueue([good])
        while !cacheOnly.pending.isEmpty {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        precondition(cacheOnly.results[good] == queue.results[good])
        let originalSize = try good.resourceValues(forKeys: [.fileSizeKey]).fileSize
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -120)],
                                              ofItemAtPath: good.path)
        precondition(try! good.resourceValues(forKeys: [.fileSizeKey]).fileSize == originalSize)
        cacheOnly.enqueue([good])
        while !cacheOnly.pending.isEmpty {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        precondition(cacheOnly.failed.contains(good))
        queue.enqueue([good])
        while !queue.pending.isEmpty {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        precondition(abs((queue.results[good]?.duration ?? 0) - 1) < 0.01)
        let cachedFiles = try FileManager.default.contentsOfDirectory(at: cache, includingPropertiesForKeys: nil)
        precondition(cachedFiles.count == 1)
        try Data("corrupt cache".utf8).write(to: cachedFiles[0])
        let recoveryQueue = DJAnalysisQueue(cacheDirectory: cache)
        recoveryQueue.enqueue([good])
        while !recoveryQueue.pending.isEmpty {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        precondition(recoveryQueue.results[good] == queue.results[good])
        try FileManager.default.removeItem(at: cachedFiles[0])
        recoveryQueue.enqueue([good])
        while !recoveryQueue.pending.isEmpty {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        precondition(recoveryQueue.results[good] == queue.results[good])
        precondition(FileManager.default.fileExists(atPath: cachedFiles[0].path))
        buffer.frameLength = 22050
        do {
            let file = try AVAudioFile(forWriting: good, settings: format.settings)
            try file.write(from: buffer)
        }
        cacheOnly.enqueue([good])
        while !cacheOnly.pending.isEmpty {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        precondition(cacheOnly.failed.contains(good))
        precondition(cacheOnly.results[good] == nil)
        queue.enqueue([good])
        while !queue.pending.isEmpty {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        precondition(abs((queue.results[good]?.duration ?? 0) - 0.5) < 0.01)
        try FileManager.default.copyItem(at: good, to: missing)
        queue.enqueue([missing])
        while !queue.pending.isEmpty {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        precondition(queue.results[missing] != nil)
        precondition(!queue.failed.contains(missing))
        print("PASS: duration, missing/corrupt files, dedup, persistent cache, invalidation, retry")
    }
}
