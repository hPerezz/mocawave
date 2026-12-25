import AVFoundation
import Foundation
import XCTest
@testable import Mocawave

final class WaveformPreviewTests: XCTestCase {
    private nonisolated final class PreviewRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var previews: [[Float]] = []

        func record(_ samples: [Float]) {
            lock.lock()
            defer { lock.unlock() }
            previews.append(samples)
        }

        func snapshot() -> [[Float]] {
            lock.lock()
            defer { lock.unlock() }
            return previews
        }
    }

    func testPreviewsUseFixedTimelineAndLeaveFinalValuesUnchanged() throws {
        let sampleRate = 44_100.0
        let frameCount = 100_003
        let target = 100
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1))
        let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frameCount)))
        pcm.frameLength = AVAudioFrameCount(frameCount)
        let data = try XCTUnwrap(pcm.floatChannelData)
        for frame in 0..<frameCount {
            let time = Float(frame) / Float(sampleRate)
            data[0][frame] = sinf(time * 2 * .pi * 90) * Float(frame + 1) / Float(frameCount)
        }

        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: pcm)
        }

        let recorder = PreviewRecorder()
        let final = try WaveformAnalyzer.analyze(url: url, targetSamples: target, onPreview: recorder.record)
        let withoutPreview = try WaveformAnalyzer.analyze(url: url, targetSamples: target)
        XCTAssertEqual(final, withoutPreview)

        let previews = recorder.snapshot()
        let completedBins = [2, 10, 25, 50, 75]
        XCTAssertEqual(previews.count, completedBins.count)
        for (preview, completed) in zip(previews, completedBins) {
            XCTAssertEqual(preview.count, target)
            XCTAssertTrue(preview.prefix(completed).allSatisfy { $0 > 0 && $0 <= 1 })
            XCTAssertEqual(preview.prefix(completed).max(), 1)
            XCTAssertTrue(preview.dropFirst(completed).allSatisfy { $0 == 0 })
        }
    }
}
