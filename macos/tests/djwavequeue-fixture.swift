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

    func read(_ url: URL) -> [Float]? {
        let call = lock.withLock {
            calls += 1
            return calls
        }
        if call == 1 {
            for _ in 0..<200 {
                if Task.isCancelled {
                    lock.withLock { cancelled = true }
                    // Simulate a reader returning a stale value while unwinding.
                    return Array(repeating: 0.1, count: 96)
                }
                Thread.sleep(forTimeInterval: 0.01)
            }
            fatalError("In-flight decoding was not cancelled")
        }
        return Array(repeating: 0.9, count: 96)
    }
}

@main struct Fixture {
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
            return expected
        })
        queue.request(visible)
        queue.request(visible)
        queue.request(offscreen)
        queue.release(offscreen)
        queue.release(visible)
        try await waitFor { queue.results[visible] == expected }
        queue.release(visible)
        precondition(queue.results.isEmpty)
        queue.request(URL(string: "https://example.invalid/test.wav")!)
        precondition(queue.results.isEmpty)

        let cached = DJWaveformQueue(cacheDirectory: cache, reader: { _ in
            fatalError("Persistent cache was missed")
        })
        cached.request(visible)
        try await waitFor { cached.results[visible] == expected }
        cached.release(visible)

        try Data([3, 4]).write(to: visible)
        let replacement = Array(repeating: Float(0.25), count: 96)
        let refreshed = DJWaveformQueue(cacheDirectory: cache, reader: { _ in replacement })
        refreshed.request(visible)
        try await waitFor { refreshed.results[visible] == replacement }
        refreshed.release(visible)

        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -120)],
                                             ofItemAtPath: visible.path)
        queue.request(visible)
        try await waitFor { queue.results[visible] == expected }
        queue.release(visible)
        let live = DJWaveformQueue(cacheDirectory: root.appendingPathComponent("live-cache"), reader: { url in
            let byte = try! Data(contentsOf: url).first!
            return Array(repeating: Float(byte) / 10, count: 96)
        })
        try Data([1]).write(to: visible)
        let originalDate = try visible.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate!
        live.request(visible)
        try await waitFor { live.results[visible] == Array(repeating: 0.1, count: 96) }
        try Data([9]).write(to: visible, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: originalDate], ofItemAtPath: visible.path)
        live.refreshVisible(in: [visible, offscreen, visible])
        try await waitFor { live.results[visible] == Array(repeating: 0.9, count: 96) }
        live.release(visible)
        precondition(live.results.isEmpty)
        let slow = SlowReader()
        let cancellable = DJWaveformQueue(cacheDirectory: root.appendingPathComponent("slow-cache"),
                                         reader: slow.read)
        cancellable.request(visible)
        try await waitFor { slow.started }
        cancellable.release(visible)
        cancellable.request(visible)
        try await waitFor { cancellable.results[visible] == Array(repeating: 0.9, count: 96) }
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
