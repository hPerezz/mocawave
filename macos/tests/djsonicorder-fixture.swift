import Foundation

struct DJAudioTraits {
    let bass, brightness, density, dynamics: Double
}

struct DJTrackMetadata {
    let traits: DJAudioTraits?
    let bpm: Int?
    let key: String?
}

@main struct Fixture {
    static func main() {
        let urls = (0..<6).map { URL(fileURLWithPath: "/fixture/\($0)") }
        func track(_ bass: Double, _ brightness: Double, _ density: Double, _ dynamics: Double,
                   bpm: Int, key: String) -> DJTrackMetadata {
            .init(traits: .init(bass: bass, brightness: brightness, density: density, dynamics: dynamics),
                  bpm: bpm, key: key)
        }
        let first = track(0.9, 0.2, 0.4, 0.3, bpm: 120, key: "12A")
        let close = track(0.88, 0.25, 0.42, 0.3, bpm: 121, key: "1A")
        let distant = track(0.2, 0.9, 0.9, 0.8, bpm: 142, key: "7B")
        let similarButWrongTempo = track(0.9, 0.2, 0.4, 0.3, bpm: 147, key: "8B")
        let metadata = [urls[0]: first, urls[1]: distant, urls[2]: close,
                        urls[4]: similarButWrongTempo]
        let order = DJSonicOrder.arrange(urls, metadata: metadata, seed: urls[0])
        precondition(order.prefix(2) == ArraySlice([urls[0], urls[2]]))
        precondition(order.suffix(2) == ArraySlice([urls[3], urls[5]]))
        precondition(Set(order) == Set(urls))
        precondition(DJSonicOrder.arrange(urls, metadata: [:], seed: nil) == urls)
        precondition(DJSonicOrder.reason(first, close).contains("120 → 121 BPM"))
        precondition(DJSonicOrder.reason(first, close).contains("12A → 1A"))
        precondition(DJSonicOrder.label(first, among: [first, distant]) == "Bass-led")
        print("DJ sonic order fixture passed")
    }
}
