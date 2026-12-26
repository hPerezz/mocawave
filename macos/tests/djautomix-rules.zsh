#!/bin/zsh
# When the next track of a set comes in, how long the mix takes and what each side does, on the production rules.
set -euo pipefail
repo=${0:A:h:h:h}
temp=$(mktemp -d); trap 'rm -rf "$temp"' EXIT
sed '/^\/\/\/ Plays a set through/,$d' "$repo/macos/Mocawave/DJAutoMix.swift" > "$temp/Rules.swift"
cat > "$temp/Bars.swift" <<'SWIFT'
import Foundation
struct DJTimedSet { struct Entry {} }
SWIFT
# Only the bars, the mix and one slot of the schedule: the rest needs a whole set.
sed -n '/^nonisolated struct DJBars/,/^}/p; /^nonisolated struct DJMix:/,/^}/p; /^nonisolated struct DJCountdown/,/^}/p' "$repo/macos/Mocawave/DJSetSchedule.swift" >> "$temp/Bars.swift"
{ print 'nonisolated struct DJSetSchedule {'; print 'static func cap(_ a: Double, _ b: Double) -> Double { min(60, 0.35 * min(a, b)) }'
  sed -n '/^    struct Slot: /,/^    }/p' "$repo/macos/Mocawave/DJSetSchedule.swift"; print '}'; } >> "$temp/Bars.swift"
cat > "$temp/Fixture.swift" <<'SWIFT'
import Foundation
@main struct Fixture {
    static func main() {
        let a = URL(fileURLWithPath: "/a.wav"), b = URL(fileURLWithPath: "/b.wav")
        func plan(_ one: Double, _ two: Double, sure: Bool = true, known: Bool = true) -> DJHandover {
            let first = DJBars(lines: [0.5], period: 240 / one)!, second = DJBars(lines: [1.25], period: 240 / two, sure: sure)!
            let mix = DJMix.options(first, 300, second, 300).first { $0.bars == 16 }!
            return DJHandover(from: 0, in: [.init(url: a, moment: 0, start: 0, duration: 300, overlap: 0, estimated: false),
                                            .init(url: b, moment: 0, start: 0, duration: 300, overlap: mix.overlap, estimated: false, mix: known ? mix : nil)],
                              bars: [a: first, b: second])!
        }
        func near(_ x: Double, _ y: Double) -> Bool { abs(x - y) < 0.001 }
        // Close tempos run together for the whole mix, the next one at the tempo of the first.
        let blend = plan(120, 123)
        precondition(blend.style == .blend && near(blend.length, 32) && near(blend.into, 1.25) && near(blend.speed, 120.0 / 123))
        precondition(near((blend.start - 0.5).truncatingRemainder(dividingBy: 16), 0), "On a phrase of eight bars")
        // Half and double time count as the same tempo.
        precondition(plan(140, 70).style == .blend && near(plan(140, 70).speed, 1))
        // An uncertain "1" keeps the whole mix: the first is heard until the moment the player shows.
        precondition(plan(120, 122, sure: false) == plan(120, 122) && near(plan(120, 122).length, 32))
        // However far apart, the next one starts at the tempo of the first.
        precondition(plan(120, 135).style == .blend && near(plan(120, 135).speed, 120.0 / 135) && near(plan(120, 135).length, 32))
        precondition(near(plan(120, 135).start, blend.start), "It still comes in at the dashed line")
        precondition(plan(120, 122, known: false).style == .fade)
        // What the player shows for the first is when it is gone, in seconds of the next.
        for (one, two) in [(120.0, 123.0), (120, 135), (140, 70), (70, 140), (120, 112)] {
            let first = DJBars(lines: [0.5], period: 240 / one)!, second = DJBars(lines: [1.25], period: 240 / two)!, plan = plan(one, two)
            let mix = DJMix.options(first, 300, second, 300).first { $0.bars == 16 }!
            precondition(near(mix.leaves, plan.into + plan.length * plan.speed), "\(one) to \(two)")
        }
        // Still well there three quarters in, and faint by the end.
        precondition(blend.sides(at: 0.75).out.level > 0.6 && blend.sides(at: 0.9).out.level > 0.4 && blend.sides(at: 0.98).out.level < 0.2)
        // The countdown moves by the second, at the speed of the track, and ends at the point.
        precondition(DJCountdown(to: 276, from: 0).text == "4:36" && DJCountdown(to: 276, from: 216.5).text == "1:00")
        precondition(DJCountdown(to: 276, from: 266).text == "10s" && DJCountdown(to: 276, from: 266).isClose && !DJCountdown(to: 276, from: 265.9).isClose)
        precondition(DJCountdown(to: 276, from: 275.2).text == "1s" && DJCountdown(to: 276, from: 276).text == nil)
        precondition(DJCountdown(to: 20, from: 10, rate: 1.25).text == "8s")
        // The two sides never add up to more than one track, and only one of them has its low end.
        for style in [blend, plan(120, 135), plan(120, 122, known: false)] {
            var last = style.sides(at: 0)
            precondition(last.out.level > 0.99 && last.out.low == 0 && last.into.level < 0.01)
            for step in 1...1000 {
                let now = style.sides(at: Double(step) / 1000)
                precondition(now.out.level * now.out.level + now.into.level * now.into.level < 1.001)
                precondition(style.style == .fade || now.out.low + now.into.low <= DJHandover.lowOut + 0.01)
                precondition(now.out.level <= last.out.level + 0.001, "The first only leaves")
                last = now
            }
            precondition(last.out.level < 0.001 && last.into.level > 0.999 && last.into.low == 0)
        }
        print("Auto Mix rules passed")
    }
}
SWIFT
swiftc -swift-version 5 -parse-as-library "$temp"/{Rules,Bars,Fixture}.swift -o "$temp/rules" && "$temp/rules"
