// Run from the repository root:
// swiftc -swift-version 6 macos/Mocawave/DJWaveformReader.swift macos/Mocawave/DJWaveformQueue.swift macos/tests/djwavequeue-fixture.swift -o /tmp/djwavequeue-fixture
// /tmp/djwavequeue-fixture
import Foundation

private nonisolated final class SlowReader: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    private var cancelled = false

    var started: Bool { lock.withLock { calls > 0 } }
    var observedCancellation: Bool { lock.withLock { cancelled } }

    func read(_ url: URL) -> DJWaveformBars? {
        let call = lock.withLock {
            calls += 1
            return calls
        }
        if call == 1 {
            for _ in 0..<200 {
                if Task.isCancelled {
                    lock.withLock { cancelled = true }
                    // Simulate a reader returning a stale value while unwinding.
                    return Fixture.bars(0.1)
                }
                Thread.sleep(forTimeInterval: 0.01)
            }
            fatalError("In-flight decoding was not cancelled")
        }
        return Fixture.bars(0.9)
    }
}

@main struct Fixture {
    nonisolated static func bars(_ level: Float) -> DJWaveformBars {
        let band = [UInt8](repeating: 9, count: 96)
        return .init(levels: Array(repeating: level, count: 96), low: band, mid: band, high: band)
    }

    @MainActor static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("djwave-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = root.appendingPathComponent("cache")
        let visible = root.appendingPathComponent("visible.wav")
        let offscreen = root.appendingPathComponent("offscreen.wav")
        try Data([1]).write(to: visible)
        try Data([2]).write(to: offscreen)
        let expected = Array(repeating: Float(0.5), count: 96)

        let queue = DJWaveformQueue(cacheDirectory: cache, reader: { url in
            precondition(url != offscreen)
            return bars(0.5)
        })
        queue.request(visible)
        queue.request(visible)
        queue.request(offscreen)
        queue.release(offscreen)
        queue.release(visible)
        try await waitFor { queue.results[visible]?.levels == expected }
        queue.release(visible)
        precondition(queue.results.isEmpty)
        queue.request(URL(string: "https://example.invalid/test.wav")!)
        precondition(queue.results.isEmpty)

        let cached = DJWaveformQueue(cacheDirectory: cache, reader: { _ in
            fatalError("Persistent cache was missed")
        })
        cached.request(visible)
        try await waitFor { cached.results[visible]?.levels == expected }
        cached.release(visible)

        // A wave saved before there were bands shows at once, and gets them.
        let file = try FileManager.default.contentsOfDirectory(at: cache, includingPropertiesForKeys: nil)[0]
        var old = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
        for band in ["low", "mid", "high"] { precondition((old[band] as? [Int])?.count == 96); old[band] = nil }
        old["version"] = 2
        try JSONSerialization.data(withJSONObject: old).write(to: file)
        let gate = DispatchSemaphore(value: 0)
        let upgraded = DJWaveformQueue(cacheDirectory: cache, reader: { _ in gate.wait(); return bars(0.5) })
        upgraded.request(visible)
        try await waitFor { upgraded.results[visible]?.levels == expected }
        precondition(upgraded.results[visible]?.hasBands == false)
        gate.signal()
        try await waitFor { upgraded.results[visible]?.hasBands == true }
        upgraded.release(visible)

        // Seen a moment ago: the row that comes back has it at once.
        upgraded.request(visible)
        precondition(upgraded.results[visible]?.hasBands == true)
        upgraded.release(visible)

        // Somebody already read these: one question for all, nothing is decoded, and the disk keeps them.
        let others = try (0..<5).map { index -> URL in
            let file = root.appendingPathComponent("shared-\(index).wav"); try Data([1]).write(to: file); return file.standardizedFileURL
        }
        let shared = root.appendingPathComponent("shared-cache")
        let reuse = DJWaveformQueue(cacheDirectory: shared, reader: { _ in fatalError("Decoded what was already known") })
        var questions = 0
        reuse.fetch = { files in questions += 1; return Dictionary(uniqueKeysWithValues: files.map { ($0, bars(0.4)) }) }
        others.forEach(reuse.request)
        try await waitFor { others.allSatisfy { reuse.results[$0] == bars(0.4) } }
        precondition(questions == 1, "\(questions)")
        let offline = DJWaveformQueue(cacheDirectory: shared, reader: { _ in fatalError("Not kept on disk") })
        offline.request(others[4])
        try await waitFor { offline.results[others[4]] == bars(0.4) }

        // Nobody answers, or answers nonsense: the file is read here, and nobody is asked again for a while.
        for wrong in [nil, .init(levels: [2]) as DJWaveformBars?] {
            let alone = DJWaveformQueue(cacheDirectory: root.appendingPathComponent(UUID().uuidString), reader: { _ in bars(0.7) })
            var asked = 0
            alone.fetch = { files in asked += 1; return wrong.map { bad in Dictionary(uniqueKeysWithValues: files.map { ($0, bad) }) } }
            alone.request(others[0])
            try await waitFor { alone.results[others[0]] == bars(0.7) }
            alone.request(others[1])
            try await waitFor { alone.results[others[1]] == bars(0.7) }
            precondition(asked == (wrong == nil ? 1 : 2), "\(asked)")
        }

        try Data([3, 4]).write(to: visible)
        let replacement = Array(repeating: Float(0.25), count: 96)
        let refreshed = DJWaveformQueue(cacheDirectory: cache, reader: { _ in bars(0.25) })
        refreshed.request(visible)
        try await waitFor { refreshed.results[visible]?.levels == replacement }
        refreshed.release(visible)

        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -120)],
                                             ofItemAtPath: visible.path)
        queue.request(visible)
        try await waitFor { queue.results[visible]?.levels == expected }
        queue.release(visible)
        let live = DJWaveformQueue(cacheDirectory: root.appendingPathComponent("live-cache"), reader: { url in
            let byte = try! Data(contentsOf: url).first!
            return bars(Float(byte) / 10)
        })
        try Data([1]).write(to: visible)
        let originalDate = try visible.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate!
        live.request(visible)
        try await waitFor { live.results[visible]?.levels == Array(repeating: 0.1, count: 96) }
        try Data([9]).write(to: visible, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: originalDate], ofItemAtPath: visible.path)
        live.refreshVisible(in: [visible, offscreen, visible])
        try await waitFor { live.results[visible]?.levels == Array(repeating: 0.9, count: 96) }
        live.release(visible)
        precondition(live.results.isEmpty)
        let slow = SlowReader()
        let cancellable = DJWaveformQueue(cacheDirectory: root.appendingPathComponent("slow-cache"),
                                         reader: slow.read)
        cancellable.request(visible)
        try await waitFor { slow.started }
        cancellable.release(visible)
        cancellable.request(visible)
        try await waitFor { cancellable.results[visible]?.levels == Array(repeating: 0.9, count: 96) }
        precondition(slow.observedCancellation)
        cancellable.release(visible)
        print("PASS: visible reference counts, backlog and active cancellation, re-request, persistent cache, size/mtime invalidation")
    }

    @MainActor private static func waitFor(_ predicate: () -> Bool) async throws {
        for _ in 0..<200 {
            if predicate() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        fatalError("Timed out waiting for waveform")
    }
}
