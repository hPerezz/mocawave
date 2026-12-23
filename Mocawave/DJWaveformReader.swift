import Accelerate
import AVFoundation
import Foundation

nonisolated enum DJWaveformReader {
    static let binCount = 96

    static func read(_ url: URL) -> [Float]? {
        guard url.isFileURL, !Task.isCancelled else { return nil }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        let keys: Set<URLResourceKey> = [
            .isRegularFileKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey
        ]
        guard let properties = try? url.resourceValues(forKeys: keys),
              properties.isRegularFile == true else { return nil }
        if properties.isUbiquitousItem == true,
           properties.ubiquitousItemDownloadingStatus != .current,
           properties.ubiquitousItemDownloadingStatus != .downloaded {
            return nil
        }

        do {
            let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
            let total = file.length
            let channelCount = Int(file.processingFormat.channelCount)
            guard total > 0, channelCount > 0, channelCount <= 64,
                  let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8192) else {
                return nil
            }

            var energy = [Double](repeating: 0, count: binCount)
            var counts = [Int64](repeating: 0, count: binCount)
            var position: Int64 = 0
            while position < total {
                guard !Task.isCancelled else { return nil }
                do {
                    try file.read(into: buffer, frameCount: AVAudioFrameCount(min(total - position, Int64(buffer.frameCapacity))))
                } catch where position > total / 100 * 98 { break }
                // Some MP3s end a little before the length they declare: keep what was read.
                if buffer.frameLength == 0, position > total / 100 * 98 { break }
                guard buffer.frameLength > 0, let channels = buffer.floatChannelData else { return nil }

                let frames = Int(buffer.frameLength)
                var offset = 0
                while offset < frames {
                    let frame = position + Int64(offset)
                    let bin = min(binCount - 1, Int(Double(frame) * Double(binCount) / Double(total)))
                    let end = min(total, Int64(ceil(Double(bin + 1) * Double(total) / Double(binCount))))
                    let length = min(frames - offset, max(1, Int(end - frame)))
                    for channel in 0..<channelCount {
                        var sum: Float = 0
                        vDSP_svesq(channels[channel].advanced(by: offset), 1, &sum, vDSP_Length(length))
                        guard sum.isFinite else { return nil }
                        energy[bin] += Double(sum)
                    }
                    counts[bin] += Int64(length)
                    offset += length
                }
                position += Int64(frames)
            }

            guard !Task.isCancelled else { return nil }
            var levels = zip(energy, counts).map { sum, count -> Float in
                guard count > 0 else { return 0 }
                return Float(sqrt(sum / Double(count) / Double(channelCount)))
            }
            // Very short files can have fewer frames than display bins.
            if total < Int64(binCount) {
                var last = levels[0]
                for index in levels.indices {
                    if counts[index] > 0 { last = levels[index] }
                    else { levels[index] = last }
                }
            }
            guard let peak = levels.max(), peak.isFinite, peak > 0 else { return levels }
            return levels.map { min(1, max(0, $0 / peak)) }
        } catch {
            return nil
        }
    }
}
