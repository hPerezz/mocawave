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

        // Asked for one moment, it finds the best gap there, also when another moment suits it more.
        for moment in set.moments! {
            let inside = DJSetPlace.best(new, in: set, durations: durations, metadata: metadata, energies: energies, within: moment.id, limit: 99)
            precondition(inside.count == 3 && inside.allSatisfy { $0.moment.id == moment.id })
            precondition(inside[0].cost == inside.map(\.cost).min()! && inside[0].cost >= all[0].cost)
        }

        // A slow track opens a night that starts slow, even with a key clash, before the floor drops eight beats for it and climbs back.
        var slow = DJLiveSet.make(name: "Slow", tracks: [], durations: [:], minutes: 30)
        slow.moments = [.init(name: "Start", minutes: 10, energy: 2, tracks: Array(urls[0..<2])), .init(name: "End", minutes: 10, energy: 2, tracks: Array(urls[2..<4]))]
        let read = Dictionary(uniqueKeysWithValues: zip(urls[0..<4] + [new], [info(113, "7A"), info(118, "7A"), info(120, "2A"), info(120, "2A"), info(112, "3A")]))
        let ranked = DJSetPlace.best(new, in: slow, durations: durations, metadata: read, limit: 99)
        precondition(ranked[0].next == urls[0] && ranked[0].fit.light == .no, "\(ranked[0])")
        precondition(ranked.firstIndex { $0.previous == urls[2] && $0.next == urls[3] }! > 1)

        // Files write keys in many ways; all of them mix as Camelot, also the ones read before.
        for (tag, code) in [("Am", "8A"), ("C", "8B"), ("C#m", "12A"), ("Db", "3B"), ("B♭ min", "3A"), ("F# minor", "11A"), ("Cb", "1B"), ("gM", "9B"),
                            ("b", "1B"), ("8a", "8A"), ("12B", "12B"), ("E major", "12B")] {
            precondition(CamelotKey(tag: tag)?.code == code && info(120, tag).key == code, "\(tag): \(CamelotKey(tag: tag)?.code ?? "-")")
        }
        precondition(KeyNotation.camelot.text("Am") == "8A" && KeyNotation.notes.text("8A") == "Am" && KeyNotation.notes.text("12b") == "E" && KeyNotation.notes.text("?") == "?")
        precondition(["", "H", "13A", "o", "Amx"].allSatisfy { CamelotKey(tag: $0) == nil })
        let stored = try! JSONDecoder().decode(DJTrackMetadata.self, from: Data(#"{"title":"Old","duration":300,"bpm":122,"key":"Am"}"#.utf8))
        precondition(stored == DJTrackMetadata(title: "Old", artist: nil, duration: 300, bpm: 122, key: "8A"))
        precondition(DJSetTransition(stored, info(122, "8A")).keySteps == 0)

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
        // Beside a track means the same moment, on the side asked for, also at its edges and for tracks already playing.
        for (after, index) in [(false, 2), (true, 3)] {
            var next = DJLiveSet.make(name: "Beside", tracks: [], durations: [:], minutes: 60)
            next.moments = [.init(name: "A", minutes: 10, energy: 2, tracks: Array(urls[0..<2])), .init(name: "B", minutes: 10, energy: 3, tracks: [urls[2]])]
            next.insert(new, beside: urls[2], after: after)
            precondition(next.order.firstIndex(of: new) == index && next.moments![1].tracks.count == 2 && next.order.count == 4)
            next.insert(urls[0], beside: urls[1], after: true)
            precondition(Array(next.order.prefix(2)) == [urls[1], urls[0]] && next.order.count == 4)
            let same = next
            next.insert(new, beside: new, after: after)
            precondition(next == same)
        }
        let empty = DJLiveSet.make(name: "Empty", tracks: [], durations: [:])
        precondition(DJSetPlace.best(new, in: empty, durations: [:], metadata: [:]).first?.fit.light == .unknown)
        print("PASS: best place for a new track")
    }
}
