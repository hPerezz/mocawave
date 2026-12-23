import Foundation

/// A new track goes where both mixes and the energy fit, never costs the anchor its minute, and lands once.
@main struct Fixture {
    static func main() {
        let urls = (0..<7).map { URL(fileURLWithPath: "/fixture/\($0).wav") }
        let new = URL(fileURLWithPath: "/fixture/new.wav")
        func info(_ bpm: Int, _ key: String) -> DJTrackMetadata { .init(title: nil, artist: nil, duration: 300, bpm: bpm, key: key) }
        var metadata = Dictionary(uniqueKeysWithValues: zip(urls, [info(110, "4A"), info(111, "4A"), info(118, "8A"), info(119, "8A"), info(126, "11B"), info(127, "11B")]))
        var energies = Dictionary(uniqueKeysWithValues: zip(urls, [3, 3, 5, 6, 9, 9]))
        let durations = Dictionary(uniqueKeysWithValues: (urls + [new]).map { ($0, 300.0) })
        var set = DJLiveSet.make(name: "Night", tracks: [], durations: [:], minutes: 60)
        set.moments = [.init(name: "Warm-up", minutes: 10, energy: 2, tracks: Array(urls[0..<2])), .init(name: "Build", minutes: 10, energy: 3, tracks: Array(urls[2..<4])),
                       .init(name: "Peak", minutes: 10, energy: 5, tracks: Array(urls[4..<6]))]
        func best(_ limit: Int = 3) -> [DJSetPlace] { DJSetPlace.best(new, in: set, durations: durations, metadata: metadata, energies: energies, limit: limit) }

        // Each kind of track finds its own stretch of the night.
        for (bpm, key, energy, moment, previous) in [(110, "4A", 3, "Warm-up", 0), (118, "8A", 6, "Build", 2), (126, "11B", 9, "Peak", 4)] {
            metadata[new] = info(bpm, key); energies[new] = energy
            let spot = best()[0]
            precondition(spot.moment.name == moment && spot.previous == urls[previous] && spot.fit.light == .yes, "\(moment): \(spot)")
        }

        // One answer per gap, cheapest first, and the start is the one the set will really have.
        let all = best(99)
        precondition(all.count == 7 && zip(all, all.dropFirst()).allSatisfy { $0.cost <= $1.cost })
        for spot in all {
            var next = set
            next.insert(new, moment: spot.moment.id, before: spot.before)
            let index = next.order.firstIndex(of: new)!
            precondition(next.order.count == 7 && next.order.filter { $0 != new } == set.order)
            precondition((index > 0 ? next.order[index - 1] : nil) == spot.previous && (index < 6 ? next.order[index + 1] : nil) == spot.next)
            precondition(DJSetSchedule(next, durations: durations).slots[index].start == spot.start)
        }

        // With equal mixes everywhere, it stays out of the way of an anchor that lands on time.
        for url in urls + [new] { metadata[url] = info(120, "8A"); energies[url] = 6 }
        set.anchor = urls[3]
        set.at = 14
        precondition(DJSetSchedule(set, durations: durations).anchorDrift == 0)
        precondition(best()[0].start > 14 * 60, "\(best()[0].start)")

        // A track waiting on the bench moves up; one already playing has no other place; unread tracks still get one.
        set.bench = [new]
        let spot = best()[0]
        set.insert(new, moment: spot.moment.id, before: spot.before)
        precondition(set.order.count == 7 && set.bench == [] && best().isEmpty)
        let empty = DJLiveSet.make(name: "Empty", tracks: [], durations: [:])
        precondition(DJSetPlace.best(new, in: empty, durations: [:], metadata: [:]).first?.fit.light == .unknown)
        print("PASS: best place for a new track")
    }
}
