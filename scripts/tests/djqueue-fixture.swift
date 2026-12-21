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
        let queue = DJAnalysisQueue()
        queue.enqueue([good, good, missing, bad])
        queue.enqueue([good, missing])
        precondition(queue.pending.count == 3)
        while !queue.pending.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        precondition(queue.results.count == 1)
        precondition(abs((queue.results[good]?.duration ?? 0) - 1) < 0.01)
        precondition(queue.failed == [missing, bad])
        queue.enqueue([good, missing])
        precondition(queue.pending.isEmpty)
        print("PASS: duration, missing/corrupt files, dedup, queue completion")
    }
}
