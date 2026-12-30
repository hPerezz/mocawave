import Foundation

extension DJSetAgent {
    /// Small waves the cloud keeps for the same recordings. Only looks, like `look`: a list never waits for Moca to start.
    static func waves(_ files: [URL]) async -> [URL: DJWaveformBars]? {
        struct Wave: Decodable { let bars: [Float]; let low, mid, high: [UInt8]? }
        struct Answer: Decodable { let waves: [String: Wave] }
        guard usesCloud, let call = try? request("waves", ["tracks": files.map(\.path), "version": DJWaveformQueue.version, "cloud": true], timeout: 6),
              let (data, response) = try? await URLSession.shared.data(for: call), (response as? HTTPURLResponse)?.statusCode == 200,
              let answer = try? JSONDecoder().decode(Answer.self, from: data) else { return nil }
        return Dictionary(files.compactMap { file in
            answer.waves[file.path].map { (file, DJWaveformBars(levels: $0.bars, low: $0.low, mid: $0.mid, high: $0.high)) }
        }, uniquingKeysWith: { first, _ in first })
    }
}
