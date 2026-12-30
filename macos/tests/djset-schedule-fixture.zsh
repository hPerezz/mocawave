#!/bin/zsh
# Moments, timing, suggestions, undo and file names, on the production set code.
set -euo pipefail
repo=${0:A:h:h:h}
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
cat > "$temp/Fixture.swift" <<'SWIFT'
import Foundation

@main struct Fixture {
    @MainActor static func main() throws {
        let suite = "DJSetSchedule.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let tracks = (0..<14).map { URL(fileURLWithPath: "/fixture/\($0).wav") }
        let durations = Dictionary(uniqueKeysWithValues: tracks.map { ($0, 330.0) })
        let metadata = Dictionary(uniqueKeysWithValues: tracks.enumerated().map {
            ($0.element, DJTrackMetadata(title: nil, artist: nil, duration: 330, bpm: 110 + $0.offset, key: "8A",
                traits: .init(bass: 0.5, brightness: 0.5, density: Double($0.offset) / 14, dynamics: 0.5)))
        })

        // A draft from an earlier build keeps its chosen order and benches what only other orders use.
        let playing = Array(tracks[0..<12])
        var set = DJLiveSet(name: "Night", sources: [], orders: [Array(tracks.reversed()), playing, playing],
                            selected: 1, minutes: 60, anchor: tracks[6], offset: "02:00", at: 30)
        set.adoptMoments(durations: durations)
        precondition(set.order == playing)
        precondition(Set(set.bench!) == [tracks[12], tracks[13]])
        precondition(set.moments!.map(\.name) == ["Warm-up", "Build", "Countdown", "Peak", "Closing"])
        precondition(set.moments![2].tracks.first == tracks[6])

        // The anchor's impact lands on its minute and the set ends on time, with every mix playable.
        let schedule = DJSetSchedule(set, durations: durations)
        precondition(schedule.slots.map(\.url) == playing)
        precondition(abs(schedule.landing! - 1800) < 1 && schedule.anchorDrift == 0)
        for (index, slot) in schedule.slots.enumerated().dropFirst() {
            let previous = schedule.slots[index - 1]
            precondition(abs(previous.end - slot.start - slot.overlap) < 0.01)
            precondition(slot.overlap >= DJSetSchedule.shortestMix - 0.01 && slot.overlap <= DJSetSchedule.longestMix + 0.01)
        }

        // Taking a track out is reported, never hidden, and a suggestion brings the anchor back.
        var short = set
        short.moveToBench(tracks[2])
        precondition(DJSetSchedule(short, durations: durations).anchorDrift < 0)
        let fixes = DJSetComposer.fixes(short, durations: durations, metadata: metadata)
        precondition(fixes.first?.anchorDrift == 0)
        precondition(DJSetSchedule(fixes[0].result, durations: durations).anchorDrift == 0)

        let composed = DJSetComposer.compose(set, durations: durations, metadata: metadata)
        precondition(Set(composed.order + composed.bench!) == Set(tracks) && composed.order.contains(tracks[6]))
        precondition(composed.order.count == Set(composed.order).count)

        // A missing length is marked as an estimate instead of dropping the track.
        var missing = durations
        missing[tracks[3]] = nil
        precondition(DJSetSchedule(set, durations: missing).slots[3].estimated)

        // Replacing keeps the place, benches what leaves, and moves the anchor's role to the new track.
        var swapped = set
        swapped.replace(tracks[6], with: tracks[12])
        precondition(swapped.order[6] == tracks[12] && swapped.bench!.contains(tracks[6]) && swapped.anchor == tracks[12])

        // The track that mixes with both neighbours wins, and says why; unknown data never wins by default.
        func track(_ name: String, _ bpm: Int?, _ key: String?, _ density: Double, _ pulse: Int) -> DJMatch.Track {
            let curve = (1...16).map { $0 % pulse == 0 ? 0.8 : 0.1 }
            return .init(url: URL(fileURLWithPath: "/fixture/" + name), metadata: .init(title: name, artist: nil, duration: 330, bpm: bpm, key: key,
                         traits: .init(bass: 0.5, brightness: 0.5, density: density, dynamics: 0.5)),
                         groove: .init(kick: curve, clap: curve, hats: curve, balance: [0.4, 0.3, 0.3]))
        }
        let place = DJMatch.Place(current: track("now", 120, "8A", 0.5, 4), previous: track("before", 120, "8A", 0.5, 4), next: track("after", 122, "9A", 0.5, 4))
        let ranked = DJMatch.rank([track("clash", 120, "2B", 0.5, 4), track("fast", 140, "8A", 0.5, 4), track("breaks", 121, "8A", 0.5, 6),
                                   track("best", 121, "9A", 0.52, 4), track("unknown", nil, nil, 0.5, 4)], for: place) { _ in 0 }
        precondition(ranked.first?.url.lastPathComponent == "best")
        precondition([.key, .tempo, .energy, .drums].allSatisfy { ranked[0].readings[$0]?.fits == true })
        func reading(_ name: String) -> [DJMatch.Signal: DJMatch.Reading] { ranked.first { $0.url.lastPathComponent == name }!.readings }
        precondition(reading("clash")[.key]?.fits == false && reading("fast")[.tempo]?.fits == false)
        precondition(reading("breaks")[.drums]?.fits == false && reading("unknown")[.key] == nil)
        precondition(place.current!.groove!.isFourOnFloor && !track("x", 120, nil, 0, 6).groove!.isFourOnFloor)

        // Between two tracks there is nothing to replace: the middle of both is the target, and either style will do.
        var low = track("low", 120, "8A", 0.5, 4), high = track("high", 122, "9A", 0.5, 4), mid = track("mid", 121, "8A", 0.5, 4), wild = track("wild", 121, "8A", 0.5, 4)
        (low.energy, high.energy, mid.energy, wild.energy) = (4, 8, 6, 10)
        (low.style, high.style, mid.style, wild.style) = ("Deep House", "Techno", "Techno", "Rock")
        let between = DJMatch.rank([wild, mid], for: .init(current: nil, previous: low, next: high)) { _ in 0 }
        precondition(between[0].url == mid.url && between[0].readings[.energy]!.score > 0.999 && between[0].readings[.genre]?.score == 1)
        precondition(between[1].readings[.energy]?.fits == false && between[1].readings[.genre]?.fits == false)

        // Stars decide between tracks that fit alike, and never rescue a bad mix.
        var loved = track("loved", 140, "2B", 0.5, 4), dull = track("dull", 121, "9A", 0.5, 4), dear = track("dear", 121, "9A", 0.5, 4)
        (loved.stars, dull.stars, dear.stars) = (5, 1, 5)
        let tasted = DJMatch.rank([loved, dull, track("plain", 121, "9A", 0.5, 4), dear], for: place) { _ in 0 }.map(\.url.lastPathComponent)
        precondition(tasted == ["dear", "plain", "dull", "loved"], "\(tasted)")

        // A mix the DJ approved goes first even against the numbers, one they turned down goes last.
        let judged = DJMixBook([place.previous!.url.path: [loved.url.path: .init(works: true), dear.url.path: .init(works: false)]])
        let known = DJMatch.Place(current: place.current, previous: place.previous, next: place.next, mixes: judged)
        let order = DJMatch.rank([dull, dear, track("plain", 121, "9A", 0.5, 4)], for: known) { _ in 0 }.map(\.url.lastPathComponent)
        precondition(order.last == "dear", "\(order)")
        let lifted = (DJMatch.rank([loved], for: known) { _ in 0 })[0].score, bare = (DJMatch.rank([loved], for: place) { _ in 0 })[0].score
        precondition(lifted > bare)

        // Edits save at once, undo restores them, and moving never loses or repeats a track.
        let store = DJLiveSetStore(defaults: defaults)
        try store.save(set)
        precondition(!store.canUndo(set.id))
        let closing = set.moments![4].id
        store.edit(set.id) { $0.place(tracks[0], moment: closing, before: nil) }
        precondition(store.sets[0].order.last == tracks[0] && store.sets[0].order.count == 12)
        store.edit(set.id) { $0.nudge(tracks[0], by: -1) }
        precondition(store.sets[0].order.suffix(2).first == tracks[0])
        store.edit(set.id) { $0.removeMoment(closing) }
        precondition(Set(store.sets[0].order + store.sets[0].bench!) == Set(tracks))
        for _ in 0..<3 { store.undo(set.id) }
        precondition(store.sets[0] == set && !store.canUndo(set.id))
        store.markExported(set.id)
        precondition(DJLiveSetStore(defaults: defaults).sets[0].exported == true)

        do {
            // Mixes start and end on phrase heads, at any tempo, wherever the first beat falls.
            let songs = playing
            var bars: [URL: DJBars] = [:]
            for (index, url) in tracks.enumerated() { bars[url] = DJBars(lines: [Double(index % 4) * 0.4 + 0.05], period: 240 / Double(115 + index)) }
            func onPhrase(_ time: Double, _ url: URL) -> Bool {
                let phrases = (time - bars[url]!.time(0)) / (bars[url]!.period * 8)
                return abs(phrases - phrases.rounded()) < 1e-6
            }
            func check(_ schedule: DJSetSchedule, impact: Double = 0) {
                for (index, slot) in schedule.slots.enumerated().dropFirst() {
                    let previous = schedule.slots[index - 1], mix = slot.mix!
                    precondition([4, 8, 16, 24, 32].contains(mix.bars))
                    precondition(onPhrase(mix.out, previous.url) && onPhrase(mix.into, slot.url))
                    precondition(mix.bars == 4 || onPhrase(mix.leaves, slot.url))
                    precondition(abs(previous.start + mix.out - slot.start - mix.into) < 0.001)   // one on one
                    precondition(mix.out + Double(mix.bars) * bars[previous.url]!.period <= previous.duration + 2)
                    precondition(previous.url != set.anchor || mix.out >= set.impact)
                }
            }
            // Whole phrases that cannot fill the hour say so; the impact stays exact either way.
            let tight = DJSetSchedule(set, durations: durations, bars: bars)
            check(tight)
            precondition(abs(tight.landing! - 1800) < 0.01 && tight.anchorDrift == 0 && tight.endDrift <= 0)
            var durations = durations
            for url in playing[7...] { durations[url] = 355 }
            let schedule = DJSetSchedule(set, durations: durations, bars: bars), order = schedule.slots.map(\.url)
            check(schedule)
            precondition(abs(schedule.landing! - 1800) < 0.01 && schedule.anchorDrift == 0 && schedule.endDrift == 0)
            precondition(schedule.slots[0].start >= 0 && schedule.slots[0].start < 18)
            precondition(abs(schedule.end - 3600) <= DJSetSchedule.phraseSlack)
            var free = set
            free.anchor = nil
            let open = DJSetSchedule(free, durations: durations, bars: bars)
            check(open)
            precondition(open.slots[0].start == 0 && abs(open.end - 3600) <= DJSetSchedule.phraseSlack && open.endDrift == 0)

            let first = DJMixPoints(order[0], schedule: schedule), middle = DJMixPoints(order[1], schedule: schedule)
            precondition(first.previous == nil && first.leaves == nil && first.next == order[1] && first.enters == schedule.slots[1].mix!.out)
            precondition(middle.leaves == schedule.slots[1].mix!.leaves && middle.previous == order[0] && middle.next == order[2])
            precondition(DJMixPoints(order.last!, schedule: schedule).enters == nil)
            precondition(schedule.entries[1].cueIn == schedule.slots[1].mix!.into && schedule.entries[0].cueOut == schedule.slots[1].mix!.out)
            // Without a beat the set still adds up, but nothing is marked.
            bars[order[2]] = nil
            let unread = DJSetSchedule(set, durations: durations, bars: bars)
            precondition(DJMixPoints(order[1], schedule: unread).leaves != nil && DJMixPoints(order[1], schedule: unread).enters == nil)
            precondition(DJMixPoints(order[1], schedule: DJSetSchedule(set, durations: durations)).leaves == nil)
            let list = DJMixPoints(songs[0], playlist: songs, durations: { _ in 330 }, bars: bars)
            precondition(onPhrase(list.enters!, songs[0]) && list.leaves == nil)
            let live = DJBars(lines: [0, 2, 4.1, 6], period: 2)!
            precondition(live.time(2) == 4.1 && live.time(5) == 10 && DJBars(lines: [], period: 2) == nil)
            precondition(DJMixPoints(URL(fileURLWithPath: "/other.wav"), order: songs) == DJMixPoints(songs[0], order: []))
        }

        // Dragging a track shows how it would sit there: the worse of its two mixes decides.
        do {
            func side(_ bpm: Int?, _ key: String?, _ energy: Int?) -> DJDropFit.Side {
                (DJTrackMetadata(title: nil, artist: nil, duration: 300, bpm: bpm, key: key), energy)
            }
            let here = side(122, "8A", 6)
            precondition(DJDropFit(here, after: side(121, "8A", 5), before: side(123, "9A", 7)).light == .yes)
            precondition(DJDropFit(here, after: side(121, "8A", 5), before: side(122, "11A", 6)) == DJDropFit(here, after: nil, before: side(122, "11A", 6)))
            precondition(DJDropFit(here, after: nil, before: side(122, "11A", 6)).light == .maybe)
            precondition(DJDropFit(here, after: side(121, "8A", 5), before: side(122, "3A", 6)).reason == "Clashes · 8A → 3A")
            precondition(DJDropFit(here, after: side(105, "8A", 6), before: nil).light == .no)
            precondition(DJDropFit(here, after: side(61, "8A", 6), before: nil).light == .yes)      // half time
            precondition(DJDropFit(here, after: nil, before: side(122, "8A", 1)).light == .no)
            precondition(DJDropFit(here, after: side(nil, nil, nil), before: nil).light == .unknown)
        }

        func name(_ file: String, _ title: String? = nil, _ artist: String? = nil) -> [String?] {
            let name = DJTrackName(URL(fileURLWithPath: "/fixture/" + file), title: title, artist: artist)
            return [name.title, name.artist]
        }
        precondition(name("Some Artist - Song.wav") == ["Song", "Some Artist"])
        precondition(name("01 - Artist - Song - Remix.wav") == ["Song - Remix", "Artist"])
        precondition(name("Loose.wav") == ["Loose", nil])
        precondition(name("A - B.wav", "Tagged", "Someone") == ["Tagged", "Someone"])
        precondition(name("x.wav", "Sun (Extended Mix) www.site.com") == ["Sun (Extended Mix)", nil])
        precondition(name("A - Sun [site.com].wav") == ["Sun", "A"])
        precondition(name("x.wav", "www.site.com") == ["www.site.com", nil])
        precondition(name("x.wav", "Dot.com (Remix)") == ["Dot.com (Remix)", nil])
        print("PASS: moments, timing, suggestions, compose, replace, matching, undo and names")
    }
}
SWIFT
swiftc -parse-as-library -module-cache-path "$temp/modules" -swift-version 5 -default-isolation MainActor \
    -target "$(uname -m)-apple-macosx12.0" \
    "$repo/macos/Mocawave"/{Camelot,DJLiveSet,DJSetSchedule,DJTimedSet,DJAnalysisQueue,DJGroove,DJMatch,DJTags,DJTrackName,DJPair,DJCueCode,DJSound}.swift "$temp/Fixture.swift" -o "$temp/fixture"
"$temp/fixture"
