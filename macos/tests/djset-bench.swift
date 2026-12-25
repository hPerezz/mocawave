import Foundation

@main
struct Benchmark {
    @MainActor
    static func main() {
        let clock = ContinuousClock()
        let genres = [" House ", "house", "Techno", "Electro", " "]
        for count in [100, 1_000, 10_000] {
            let urls = (0..<count).map { URL(fileURLWithPath: "/synthetic/\($0).wav") }
            let complete = Dictionary(uniqueKeysWithValues: urls.enumerated().map { index, url in
                (url, DJTrackMetadata(title: nil, artist: nil, duration: Double(180 + index % 240),
                                      fileGenre: genres[(index / 5) % genres.count]))
            })
            let partial = Dictionary(uniqueKeysWithValues: urls.enumerated().compactMap { index, url in
                index % 3 != 0 ? (url, complete[url]!) : nil
            })
            for (label, metadata) in [("complete", complete), ("partial", partial)] {
                var samples: [Double] = []
                var checksum = 0
                for iteration in 0..<33 {
                    let start = clock.now
                    let timeline = DJSetTimeline(urls: urls, metadata: metadata)
                    let elapsed = start.duration(to: clock.now).components
                    checksum += timeline.segments.count + timeline.blocks.count + timeline.missingDurationCount
                    if iteration >= 2 {
                        samples.append(Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15)
                    }
                }
                samples.sort()
                print("\(count) \(label): median \(String(format: "%.3f", samples[samples.count / 2])) ms (checksum \(checksum))")
            }
        }
    }
}
