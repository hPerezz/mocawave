#!/bin/zsh
# A plan from the AI becomes a valid set whatever it contains, and nothing is lost on the way.
set -euo pipefail
repo=${0:A:h:h:h}
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
cat > "$temp/Fixture.swift" <<'SWIFT'
import Foundation

@main struct Fixture {
    static func main() {
        let urls = (0..<10).map { URL(fileURLWithPath: "/fixture/\($0).wav") }
        let ids = Dictionary(uniqueKeysWithValues: urls.enumerated().map { ($1, "t\($0)") })
        let byID = Dictionary(uniqueKeysWithValues: ids.map { ($1, $0) })
        let empty = DJLiveSet.make(name: "New set", tracks: [], durations: [:])
        var plan = DJSetAgent.Plan(name: "Night", minutes: 9000, startsAt: 1500,
            moments: [.init(name: " Warm-up ", minutes: 0, energy: 9, tracks: ["t0", "t1", "t0", "nope"]),
                      .init(name: "", minutes: 20, energy: 0, tracks: ["t2", "t1"])],
            anchor: .init(track: "t2", atMinute: 60, impactSeconds: 95.5), spares: ["t3", "t2", "t3", "gone"])

        // Unknown and repeated ids go, numbers are kept in range, spares wait on the bench.
        let made = DJSetAgent.apply(plan, to: empty, tracks: byID)!
        precondition(made.order == [urls[0], urls[1], urls[2]] && made.bench == [urls[3]])
        precondition(made.minutes == 480 && made.startsAt == 60 && made.at == 60 && made.anchor == urls[2] && made.impact == 95.5)
        precondition(made.moments!.map(\.name) == ["Warm-up", "Moment"] && made.moments!.map(\.energy) == [5, 1] && made.moments![0].minutes == 1)

        // An anchor that is not in the set is no anchor, and a plan without tracks is no plan.
        plan.anchor = .init(track: "t9", atMinute: 60, impactSeconds: nil)
        precondition(DJSetAgent.apply(plan, to: empty, tracks: byID)!.anchor == nil)
        plan.moments = [.init(name: "Empty", minutes: 10, energy: 3, tracks: ["nope"])]
        precondition(DJSetAgent.apply(plan, to: empty, tracks: byID) == nil)

        // A round trip changes nothing; what a revision leaves out goes to the bench.
        let same = DJSetAgent.apply(DJSetAgent.plan(made, ids: ids)!, to: made, tracks: byID)!
        precondition(same == made)
        var revision = DJSetAgent.plan(made, ids: ids)!
        revision.minutes = 60
        revision.moments[0].tracks = ["t1", "t4"]
        revision.anchor?.impactSeconds = nil
        let next = DJSetAgent.apply(revision, to: made, tracks: byID)!
        precondition(next.bench == [urls[0], urls[3]] && next.moments![0].id == made.moments![0].id && next.impact == 95.5)
        precondition(DJSetAgent.plan(empty, ids: ids) == nil)

        // The summary names the fewest tracks that explain the new order.
        let change = DJSetAgent.change(from: Array(urls[0..<6]), to: [urls[1], urls[2], urls[0], urls[3], urls[7], urls[5]])
        precondition(change.added == [urls[7]] && change.removed == [urls[4]] && change.moved == [urls[0]])
        precondition(DJSetAgent.change(from: urls, to: urls).isEmpty)

        let lengths = Dictionary(uniqueKeysWithValues: urls.map { ($0, 300.0) })
        precondition(DJSetAgent.complaint(DJSetSchedule(next, durations: lengths))!.contains("early"))
        // Tags: every source votes, the artist's folder counts most, and names that say nothing do not count.
        precondition(DJTag.genre("Dance / Pop") == nil && DJTag.genre("Электронная музыка") == nil && DJTag.genre("Physical therapy") == nil)
        precondition(DJTag.genre("Melodic House & Techno") == "Melodic House" && DJTag.genre("5 Miami Bass e Funk") == "Baile Funk")
        precondition(DJTag.genre("Drum n Bass") == "Drum & Bass" && DJTag.genre("Garage House") == "House" && DJTag.genre("Synth Pop Nu Vocal") == "Synth-pop")
        let example = DJTagger.votes(heard: [("Deep House", 0.49), ("Tropical House", 0.33), ("House", 0.29)],
                                     stores: [("Beatport", "Melodic House & Techno"), ("Apple Music", "Dance")], file: nil)
        let filed = DJTagger.folderVote(URL(fileURLWithPath: "/fixture/1 Deep House/Example.mp3"))!
        precondition(DJTagger.genres(example + [filed]) == ["Deep House", "Melodic House"])
        precondition(DJTagger.genres([]) == [] && DJTagger.moments(energy: 7) == ["Peak"] && DJTagger.moments(energy: nil) == [])
        precondition(DJTagSet(genres: ["Deep House", "Nope", "Deep House"], moods: ["Dreamy"]).cleaned() == DJTagSet(genres: ["Deep House"], moods: ["Dreamy"]))
        let edited = DJTagger.apply(DJTagEdit(added: ["Vocal", "Afro House"], removed: ["Dreamy"]), to: DJTagSet(genres: ["Deep House"], moods: ["Dreamy"]))
        precondition(edited == DJTagSet(genres: ["Deep House", "Afro House"], sounds: ["Vocal"]))
        for group in DJTag.Group.allCases { precondition(Set(DJTag.all(group)).count == DJTag.all(group).count) }
        for genre in DJTag.genres { precondition(DJTag.genre(genre) == genre, genre) }
        let shape = DJTrackShape(marks: [.init(part: .drop, time: 30), .init(part: .breakdown, time: 90), .init(part: .build, time: 120), .init(part: .drop, time: 150)])
        precondition(shape.mainDrop == 150 && shape.intensity(at: 160) == 1 && shape.intensity(at: 100)! < shape.intensity(at: 140)!)
        print("PASS: AI plans, changes, tags and sections")
    }
}
SWIFT
swiftc -parse-as-library -module-cache-path "$temp/modules" -swift-version 5 -default-isolation MainActor \
    -target "$(uname -m)-apple-macosx12.0" \
    "$repo/macos/Mocawave"/{Camelot,DJLiveSet,DJSetSchedule,DJTimedSet,DJAnalysisQueue,DJTrackSignals,DJTags,DJSound,DJRekordboxLibrary,DJSetAgent,DJHeardSections,DJPlaylist,DJCueCode}.swift "$temp/Fixture.swift" -o "$temp/fixture"
"$temp/fixture"
