import Accelerate
import AVFoundation
import Foundation

/// The small wave of a list: how loud each part is, and how much of it is lows, mids and highs.
nonisolated struct DJWaveformBars: Codable, Equatable, Sendable {
    /// 0–1 against the loudest part.
    var levels: [Float]
    /// 0–255 against the loudest part of the same band. nil in files from before bands.
    var low: [UInt8]? = nil
    var mid: [UInt8]? = nil
    var high: [UInt8]? = nil

    var hasBands: Bool { low != nil && mid != nil && high != nil }
}

/// Second order Butterworth filters in a row, over sound that arrives in pieces.
private nonisolated final class DJBandFilter {
    private let setup: vDSP_biquad_Setup
    private var delay: [Float]

    init?(_ cuts: [(hz: Double, passesHighs: Bool)], rate: Double) {
        let sections = cuts.flatMap { cut -> [Double] in
            let turn = 2 * Double.pi * min(cut.hz, rate * 0.45) / rate
            let c = cos(turn), alpha = sin(turn) / 2.0.squareRoot(), a0 = 1 + alpha
            let edge = cut.passesHighs ? 1 + c : 1 - c
            return [edge / 2 / a0, (cut.passesHighs ? -edge : edge) / a0, edge / 2 / a0, -2 * c / a0, (1 - alpha) / a0]
        }
        guard let setup = vDSP_biquad_CreateSetup(sections, vDSP_Length(cuts.count)) else { return nil }
        self.setup = setup
        delay = [Float](repeating: 0, count: 2 * cuts.count + 2)
    }

    deinit { vDSP_biquad_DestroySetup(setup) }

    func run(_ input: [Float], _ output: inout [Float], _ count: Int) {
        vDSP_biquad(setup, &delay, input, 1, &output, 1, vDSP_Length(count))
    }
}

nonisolated enum DJWaveformReader {
    static let binCount = 96

    static func read(_ url: URL) -> [Float]? { bars(url)?.levels }

    static func bars(_ url: URL) -> DJWaveformBars? {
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

            // The same borders as the wave of the player.
            let rate = file.processingFormat.sampleRate
            let filters = [[(250.0, false)], [(250.0, true), (4_000.0, false)], [(4_000.0, true)]].compactMap { DJBandFilter($0.map { (hz: $0.0, passesHighs: $0.1) }, rate: rate) }
            var bands = [[Double]](repeating: .init(repeating: 0, count: binCount), count: filters.count)
            var mono = [Float](repeating: 0, count: Int(buffer.frameCapacity)), filtered = mono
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
                vDSP_vclr(&mono, 1, vDSP_Length(frames))
                for channel in 0..<channelCount { vDSP_vadd(mono, 1, channels[channel], 1, &mono, 1, vDSP_Length(frames)) }
                for (band, filter) in filters.enumerated() {
                    filter.run(mono, &filtered, frames)
                    var offset = 0
                    while offset < frames {
                        let frame = position + Int64(offset)
                        let bin = min(binCount - 1, Int(Double(frame) * Double(binCount) / Double(total)))
                        let end = min(total, Int64(ceil(Double(bin + 1) * Double(total) / Double(binCount))))
                        let length = min(frames - offset, max(1, Int(end - frame)))
                        var sum: Float = 0
                        filtered.withUnsafeBufferPointer { vDSP_svesq($0.baseAddress! + offset, 1, &sum, vDSP_Length(length)) }
                        if sum.isFinite { bands[band][bin] += Double(sum) }
                        offset += length
                    }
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
            guard let peak = levels.max(), peak.isFinite, peak > 0 else { return .init(levels: levels) }
            let shapes = bands.map { sums -> [UInt8] in
                let parts = zip(sums, counts).map { $1 > 0 ? sqrt($0 / Double($1)) / Double(channelCount) : 0 }
                // A band with next to nothing in it stays empty instead of being blown up to full size.
                guard let top = parts.max(), top > Double(peak) * 0.002 else { return .init(repeating: 0, count: binCount) }
                return parts.map { UInt8(min(255, max(0, ($0 / top * 255).rounded()))) }
            }
            let whole = levels.map { min(1, max(0, $0 / peak)) }
            guard shapes.count == 3, total >= Int64(binCount) else { return .init(levels: whole) }
            return .init(levels: whole, low: shapes[0], mid: shapes[1], high: shapes[2])
        } catch {
            return nil
        }
    }
}
