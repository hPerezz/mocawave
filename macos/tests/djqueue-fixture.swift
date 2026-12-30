// Run from the repository root:
// swiftc -swift-version 6 macos/Mocawave/Camelot.swift macos/Mocawave/DJAnalysisQueue.swift macos/tests/djqueue-fixture.swift -o /tmp/djqueue-fixture
// /tmp/djqueue-fixture
import AVFoundation
import CryptoKit
import Foundation

private actor ReadGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private(set) var calls = 0

    func read(_ url: URL) async -> DJTrackMetadata? {
        calls += 1
        let byte = try! Data(contentsOf: url).first!
        if calls == 1 {
            await withCheckedContinuation { continuation = $0 }
        }
        return DJTrackMetadata(title: nil, artist: nil, duration: Double(byte))
    }

    func unblock() {
        continuation?.resume()
        continuation = nil
    }
}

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
        let synthetic = directory.appendingPathComponent("synthetic.wav")
        try Data([1]).write(to: synthetic)
        let originalDate = try synthetic.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate!
        let replacementQueue = DJAnalysisQueue(cacheDirectory: cache, reader: { url in
            let byte = try! Data(contentsOf: url).first!
            return DJTrackMetadata(title: nil, artist: nil, duration: Double(byte))
        })
        replacementQueue.enqueue([synthetic])
        while !replacementQueue.pending.isEmpty { try await Task.sleep(nanoseconds: 20_000_000) }
        precondition(replacementQueue.results[synthetic]?.duration == 1)
        try Data([2]).write(to: synthetic, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: originalDate], ofItemAtPath: synthetic.path)
        replacementQueue.enqueue([synthetic])
        while !replacementQueue.pending.isEmpty { try await Task.sleep(nanoseconds: 20_000_000) }
        precondition(replacementQueue.results[synthetic]?.duration == 2)
        let activeFile = directory.appendingPathComponent("active.wav")
        try Data([1]).write(to: activeFile)
        let gate = ReadGate()
        let activeQueue = DJAnalysisQueue(cacheDirectory: cache, reader: gate.read)
        activeQueue.enqueue([activeFile])
        while await gate.calls == 0 { try await Task.sleep(nanoseconds: 20_000_000) }
        try Data([3]).write(to: activeFile, options: .atomic)
        activeQueue.enqueue([activeFile, activeFile], refreshActive: true)
        activeQueue.enqueue([activeFile], refreshActive: true)
        precondition(activeQueue.pending == [activeFile])
        precondition(activeQueue.active == activeFile && activeQueue.batchTotal == 1)
        await gate.unblock()
        while !activeQueue.pending.isEmpty { try await Task.sleep(nanoseconds: 20_000_000) }
        precondition(activeQueue.results[activeFile]?.duration == 3)
        precondition(activeQueue.failed.isEmpty)
        precondition(activeQueue.active == nil)
        let calls = await gate.calls
        precondition(calls == 2)
        try FileManager.default.copyItem(at: good, to: missing)
        queue.enqueue([missing])
        while !queue.pending.isEmpty {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        precondition(queue.results[missing] != nil)
        precondition(!queue.failed.contains(missing))
        // Keep both URLs in the same queue while a failing file is repaired.
        let retry = directory.appendingPathComponent("retry.wav")
        let unrelated = directory.appendingPathComponent("unrelated.wav")
        try Data([0]).write(to: retry)
        try Data([7]).write(to: unrelated)
        let retryCache = directory.appendingPathComponent("retry-cache")
        let retryQueue = DJAnalysisQueue(cacheDirectory: retryCache, reader: { url in
            guard let byte = try? Data(contentsOf: url).first, byte > 0 else { return nil }
            return DJTrackMetadata(title: nil, artist: nil, duration: Double(byte))
        })
        retryQueue.enqueue([retry, unrelated])
        while !retryQueue.pending.isEmpty { try await Task.sleep(nanoseconds: 20_000_000) }
        precondition(retryQueue.failed == [retry])
        precondition(retryQueue.results[retry] == nil)
        precondition(retryQueue.results[unrelated]?.duration == 7)
        try Data([4]).write(to: retry)
        retryQueue.enqueue([retry, retry])
        precondition(retryQueue.pending == [retry])
        precondition(retryQueue.failed.isEmpty)
        while !retryQueue.pending.isEmpty { try await Task.sleep(nanoseconds: 20_000_000) }
        precondition(retryQueue.results[retry]?.duration == 4)
        precondition(retryQueue.results[unrelated]?.duration == 7)
        precondition(retryQueue.failed.isEmpty)

        // Preserve the real cache stamp/path and corrupt only the duration.
        let retryCacheFiles = try FileManager.default.contentsOfDirectory(at: retryCache, includingPropertiesForKeys: nil)
        var repairedEntries = 0
        for file in retryCacheFiles {
            let data = try Data(contentsOf: file)
            var entry = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            guard entry["path"] as? String == retry.path else { continue }
            var metadata = entry["metadata"] as! [String: Any]
            metadata["duration"] = 0
            entry["metadata"] = metadata
            try JSONSerialization.data(withJSONObject: entry).write(to: file, options: .atomic)
            repairedEntries += 1
        }
        precondition(repairedEntries == 1)
        precondition(DJAnalysisQueue.cachedDuration(for: retry, directory: retryCache) == nil)
        precondition(DJAnalysisQueue.cachedDuration(for: unrelated, directory: retryCache) == 7)
        retryQueue.enqueue([retry])
        while !retryQueue.pending.isEmpty { try await Task.sleep(nanoseconds: 20_000_000) }
        precondition(retryQueue.results[retry]?.duration == 4)
        precondition(retryQueue.failed.isEmpty)
        precondition(DJAnalysisQueue.cachedDuration(for: retry, directory: retryCache) == 4)
        precondition(retryQueue.results[unrelated]?.duration == 7)
        precondition(DJAnalysisQueue.cachedDuration(for: unrelated, directory: retryCache) == 7)
        let low = directory.appendingPathComponent("low.wav")
        let high = directory.appendingPathComponent("high.wav")
        for (url, frequency) in [(low, 80.0), (high, 6_000.0)] {
            buffer.frameLength = 44100
            for index in 0..<Int(buffer.frameLength) {
                buffer.floatChannelData![0][index] = Float(0.35 * sin(Double(index) * frequency * 2 * .pi / 44100))
            }
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
        }
        let lowMetadata = await DJAnalysisQueue.readMetadata(low)
        let highMetadata = await DJAnalysisQueue.readMetadata(high)
        guard let lowTraits = lowMetadata?.traits, let highTraits = highMetadata?.traits else {
            preconditionFailure("Expected PCM audio traits")
        }
        precondition(lowTraits.bass > highTraits.bass)
        precondition(lowTraits.brightness < highTraits.brightness)
        for traits in [lowTraits, highTraits] {
            precondition([traits.bass, traits.brightness, traits.density, traits.dynamics].allSatisfy {
                $0.isFinite && (0...1).contains($0)
            })
        }
        // Profile updates must be observed even when metadata is a cache hit.
        let profiles = cache.appendingPathComponent("Profiles", isDirectory: true)
        try FileManager.default.createDirectory(at: profiles, withIntermediateDirectories: true)
        func digest(_ data: Data) -> String {
            SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
        let audioDigest = digest(try Data(contentsOf: good))
        let pathDigest = digest(Data(good.path.utf8))
        let profileFile = profiles.appendingPathComponent(pathDigest + ".json")
        let profile: [String: Any] = [
            "schema": 1, "source_sha256": audioDigest,
            "genre": ["value": "House", "source": "audio classifier", "origin": "analysis", "why": "áudio 0.9 @ 125 BPM"],
            "energy": ["value": 6, "source": "audio classifier", "origin": "analysis"],
            "sections": [
                ["start_s": 0, "end_s": 0.2, "energy_db_relative": 0, "tags": []],
                ["start_s": 0.2, "end_s": 0.4, "energy_db_relative": -3, "tags": ["drums_low_bass_present"]]
            ],
            "stems_provenance": [
                "source_sha256": audioDigest,
                "drums_sha256": String(repeating: "a", count: 64),
                "bass_sha256": String(repeating: "b", count: 64),
                "thresholds": ["drums_max_fraction": 0.1, "bass_min_fraction": 0.5]
            ]
        ]
        try JSONSerialization.data(withJSONObject: profile).write(to: profileFile)
        cacheOnly.enqueue([good])
        while !cacheOnly.pending.isEmpty { try await Task.sleep(nanoseconds: 20_000_000) }
        precondition(cacheOnly.results[good]?.profile?.genre == "House")
        precondition(cacheOnly.results[good]?.profile?.energy == 6)
        precondition(cacheOnly.results[good]?.profile?.tags == ["drums_low_bass_present"])
        // Metadata write on a cold cache must also omit the attached profile.
        let mainCacheFile = cache.appendingPathComponent(pathDigest + ".json")
        try FileManager.default.removeItem(at: mainCacheFile)
        queue.enqueue([good])
        while !queue.pending.isEmpty { try await Task.sleep(nanoseconds: 20_000_000) }
        precondition(queue.results[good]?.profile != nil)
        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: mainCacheFile)) as! [String: Any]
        precondition((saved["metadata"] as! [String: Any])["profile"] == nil)
        var stale = profile
        stale["source_sha256"] = String(repeating: "c", count: 64)
        try JSONSerialization.data(withJSONObject: stale).write(to: profileFile, options: .atomic)
        cacheOnly.enqueue([good])
        while !cacheOnly.pending.isEmpty { try await Task.sleep(nanoseconds: 20_000_000) }
        precondition(cacheOnly.results[good]?.profile == nil)
        var changed = profile
        changed["energy"] = ["value": 8, "source": "audio classifier", "origin": "analysis"]
        changed["stems_provenance"] = NSNull()
        try JSONSerialization.data(withJSONObject: changed).write(to: profileFile, options: .atomic)
        cacheOnly.enqueue([good])
        while !cacheOnly.pending.isEmpty { try await Task.sleep(nanoseconds: 20_000_000) }
        precondition(cacheOnly.results[good]?.profile?.energy == 8)
        precondition(cacheOnly.results[good]?.profile?.tags == [])
        try FileManager.default.removeItem(at: profileFile)
        cacheOnly.enqueue([good])
        while !cacheOnly.pending.isEmpty { try await Task.sleep(nanoseconds: 20_000_000) }
        precondition(cacheOnly.results[good]?.profile == nil)
        print("PASS: verified optional profiles")
        print("PASS: duration, missing/corrupt files, dedup, cache, invalidation, retry, audio traits")
    }
}
