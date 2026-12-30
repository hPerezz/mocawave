import Foundation

struct DJAudioTraits {
    let bass, brightness, density, dynamics: Double
}

struct DJTrackMetadata {
    let duration: Double?
    let traits: DJAudioTraits?
    let bpm: Int?
    let key: String?
}

@main struct Fixture {
    static func main() throws {
        let urls = (0..<24).map { URL(fileURLWithPath: "/fixture/\($0)") }
        let metadata = Dictionary(uniqueKeysWithValues: urls.enumerated().map { i, url in
            (url, DJTrackMetadata(duration: 240, traits: DJAudioTraits(bass: Double(i) / 24,
                brightness: 0.4, density: Double(i) / 24, dynamics: 0.3), bpm: 110+i, key: "1A"))
        })
        let durations = Dictionary(uniqueKeysWithValues: urls.map { ($0, 240.0) })
        let input = [Array(urls[..<12]), Array(urls[8...])]
        let options = DJSetOptions.generate(sources: input, metadata: metadata, target: 4400,
                                            anchor: urls[22], impact: 140, at: 2340)
        precondition(options.count == 3)
        for option in options {
            precondition(Set(option).count == option.count)
            let plan = try DJTimedSet.plan(urls: option, durations: durations, target: 4400,
                                           anchor: urls[22], impact: 140, at: 2340)
            precondition(abs(plan.first { $0.url == urls[22] }!.start - 2200) < 1e-6)
            precondition(abs(plan.last!.start + 240 - 4400) < 1e-6)
        }
        let insufficient = DJSetOptions.generate(sources: input, metadata: metadata, target: 9000,
                                                  anchor: nil, impact: 0, at: 0)
        precondition(insufficient.allSatisfy { Set($0) == Set(urls) })
        print("DJ set options fixture passed")
    }
}
