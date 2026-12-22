import Foundation

@main
struct Fixture {
    @MainActor
    static func main() {
        let urls = (0..<6).map { URL(fileURLWithPath: "/fixture/\($0).wav") }
        let metadata = Dictionary(uniqueKeysWithValues: zip(urls, [
            track(10, " House "),
            track(30, "house"),
            track(20, "Techno"),
            track(40, "House"),
            track(12, nil),
            track(13, "   ")
        ]))
        let first = DJSetTimeline(urls: Array(urls.prefix(4)), metadata: metadata)
        precondition(first.totalDuration == 100 && first.missingDurationCount == 0)
        precondition(first.segments.map(\.start) == [0, 10, 40, 60])
        precondition(first.segments.map(\.lower) == [0, 0.1, 0.4, 0.6])
        precondition(first.segments.map(\.upper) == [0.1, 0.4, 0.6, 1])
        precondition(first.blocks.map(\.genre) == ["House", "Techno", "House"])
        precondition(first.blocks.map(\.range) == [0..<2, 2..<3, 3..<4])
        precondition(first.blocks[0].lower == 0 && first.blocks[0].upper == 0.4)

        var verified = metadata
        verified[urls[0]]?.profile = DJVerifiedProfile(genre: "Indie Dance", energy: 7,
                                                      tags: ["drums_low_bass_present"], explanation: "Verified fixture")
        let profiled = DJSetTimeline(urls: Array(urls.prefix(2)), metadata: verified)
        precondition(profiled.blocks.map(\.genre) == ["Indie Dance", "house"])
        precondition(DJGenre.resolve("House", urls[0], profile: verified[urls[0]]?.profile).source == "Verified fixture")
        let sonic = DJSetTimeline(urls: Array(urls.prefix(2)), metadata: verified, soundLabels: [urls[0]: "Warm"])
        precondition(sonic.blocks.map(\.genre) == ["Warm", "Unmeasured"])

        let folder = URL(fileURLWithPath: "/fixture", isDirectory: true)
        let suite = "DJSetTimeline.fixture.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let order = DJPlaylistOrder(defaults: defaults)
        let initial = order.restore(folder: folder, scanned: Array(urls.prefix(4)))
        precondition(initial == Array(urls.prefix(4)))
        let moved = order.move(folder: folder, tracks: initial, source: urls[2], target: urls[0], after: false)
        let reorder = order.move(folder: folder, tracks: moved, source: urls[3], target: urls[1], after: false)
        precondition(reorder == [urls[2], urls[0], urls[3], urls[1]])
        let reopened = DJPlaylistOrder(defaults: defaults)
        precondition(reopened.restore(folder: folder, scanned: Array(urls.prefix(4))) == reorder)
        let reordered = DJSetTimeline(urls: reorder, metadata: metadata)
        precondition(reordered.segments.map(\.url) == reorder)
        precondition(reordered.segments.map(\.start) == [0, 20, 30, 70])
        precondition(reordered.blocks.map(\.range) == [0..<1, 1..<4])
        precondition(reordered.blocks[1].lower == 0.2 && reordered.blocks[1].upper == 1)
        precondition(reordered.segments[3].lower == 0.7 && reordered.segments[3].upper == 1)

        let unknownGenres = DJSetTimeline(urls: urls, metadata: metadata)
        precondition(unknownGenres.blocks.suffix(2).map(\.range) == [4..<5, 5..<6])
        precondition(unknownGenres.blocks.suffix(2).allSatisfy { $0.genre == nil })

        var incomplete = metadata
        incomplete.removeValue(forKey: urls[1])
        incomplete[urls[2]] = track(.nan, "Techno")
        incomplete[urls[3]] = track(.infinity, "House")
        incomplete[urls[4]] = track(0, nil)
        let gaps = DJSetTimeline(urls: urls, metadata: incomplete)
        precondition(gaps.totalDuration == nil && gaps.missingDurationCount == 4)
        precondition(gaps.segments.map(\.start) == [0, 10, nil, nil, nil, nil])
        precondition(gaps.segments.map(\.duration) == [10, nil, nil, nil, nil, 13])
        precondition(gaps.segments.enumerated().allSatisfy {
            $0.element.lower == Double($0.offset) / 6 && $0.element.upper == Double($0.offset + 1) / 6
        })
        precondition(gaps.blocks.allSatisfy { block in
            block.lower == gaps.segments[block.range.lowerBound].lower
                && block.upper == gaps.segments[block.range.upperBound - 1].upper
        })
        let empty = DJSetTimeline(urls: [], metadata: [:])
        precondition(empty.totalDuration == 0 && empty.segments.isEmpty && empty.blocks.isEmpty)
        print("DJ set timeline fixture passed")
    }

    static func track(_ duration: Double?, _ genre: String?) -> DJTrackMetadata {
        DJTrackMetadata(title: nil, artist: nil, duration: duration, fileGenre: genre)
    }
}
