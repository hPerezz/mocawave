import Foundation

/// The bar lines of a track, counted from the head of its first whole phrase: where a DJ would cue it.
nonisolated struct DJBars: Equatable, Sendable {
    static let phrase = 8
    /// Real bar lines, or just the first one when the tempo never moves. `period` carries on from the last.
    let lines: [Double]
    let period: Double
    /// The whole grid, including pickups before the first full phrase.
    var cueLines: [Double]? = nil
    /// The beat and the "1" are clear, or the artist marked them.
    var sure = true

    init?(lines: [Double], period: Double, sure: Bool = true) {
        guard let first = lines.first, first.isFinite, period.isFinite, period > 0.5 else { return nil }
        self.lines = lines
        self.period = period
        self.sure = sure
    }

    func time(_ bar: Int) -> Double {
        max(0, bar < lines.count ? lines[bar] : lines[lines.count - 1] + Double(bar - lines.count + 1) * period)
    }

    /// Seconds one bar takes from a point on, measured over the bars that follow it.
    func length(from time: Double, bars: Int) -> Double {
        let last = lines[lines.count - 1]
        let first = time >= last ? lines.count - 1 + Int(((time - last) / period).rounded())
            : lines.indices.min { abs(lines[$0] - time) < abs(lines[$1] - time) } ?? 0
        let count = max(1, bars)
        return (self.time(first + count) - self.time(first)) / Double(count)
    }
}

/// One mix a DJ can count: the next track comes in on a phrase head and whole phrases later the first is gone.
nonisolated struct DJMix: Equatable, Sendable {
    static let longest = 32
    let bars: Int
    /// Phrase head of the playing track where the next one comes in.
    let out: Double
    /// First phrase head of the next track, which lands on `out`.
    let into: Double
    /// Second of the next track where the first is gone.
    let leaves: Double
    /// Seconds the two files share, silent ends included.
    let overlap: Double
    /// Whether each side's "1" can be trusted. Without both, the kicks may not line up.
    var sureOut = true
    var sureIn = true
    var sure: Bool { sureOut && sureIn }
    /// Speed that puts the next track on the beat of the one playing.
    var speed = 1.0

    static func options(_ playing: DJBars, _ length: Double, _ next: DJBars, _ nextLength: Double, after earliest: Double = 0) -> [DJMix] {
        let limit = DJSetSchedule.cap(length, nextLength) * 1.15
        var found: [DJMix] = []
        var head = DJBars.phrase
        while playing.time(head) < length {
            defer { head += DJBars.phrase }
            let out = playing.time(head)
            guard out >= earliest else { continue }
            var bars = 0
            while bars <= longest, playing.time(head + bars + DJBars.phrase) <= length + playing.period / 2 { bars += DJBars.phrase }
            // A tail shorter than a phrase still holds a quick four-bar mix.
            if bars == 0, playing.time(head + 4) <= length + playing.period / 2 { bars = 4 }
            guard bars >= 4, bars <= longest, bars <= DJBars.phrase || Double(bars) * playing.period <= limit,
                  next.time(bars) < nextLength / 2 else { continue }
            let into = next.time(0), here = playing.length(from: out, bars: bars)
            // Half and double time run together too.
            var speed = next.length(from: into, bars: bars) / here
            while speed > 1.42 { speed /= 2 }
            while speed < 0.71 { speed *= 2 }
            found.append(.init(bars: bars, out: out, into: into, leaves: into + Double(bars) * here * speed, overlap: length - out + into,
                               sureOut: playing.sure, sureIn: next.sure, speed: speed))
        }
        return found
    }
}

/// When every track of a set starts. Unlike the generated plans, it never drops a track: if the music
/// does not fit, it says by how much and which single change would fix it.
nonisolated struct DJSetSchedule: Equatable, Sendable {
    /// Stands in for a track whose length is still being read.
    static let assumedDuration = 300.0
    /// Mixes shorter than this need rehearsal, longer than this need a loop.
    static let shortestMix = 10.0
    static let longestMix = 60.0
    static let preferredMix = 24.0
    /// How long the first track may wait so the anchor's impact stays exact.
    static let latestStart = 60.0
    /// Mixes move in whole phrases, so a set ends within this many seconds of its length.
    static let phraseSlack = 10.0

    struct Slot: Equatable, Sendable {
        let url: URL
        let moment: Int
        let start: Double
        let duration: Double
        /// Seconds shared with the preceding track.
        let overlap: Double
        let estimated: Bool
        /// The mix that brings this track in, once both beats are known.
        var mix: DJMix? = nil
        var end: Double { start + duration }
        /// "24 bars" once the beat is known, seconds until then.
        var mixText: String? { mix.map { "\($0.bars) bars" } ?? (overlap > 0 ? "\(Int(overlap.rounded()))s" : nil) }
    }

    let slots: [Slot]
    /// Where the anchor's impact really falls, in seconds from the start.
    let landing: Double?
    /// Seconds the impact is late (positive) or early (negative). Zero when it lands on time.
    let anchorDrift: Double
    /// Seconds the set runs over (positive) or under (negative) its length.
    let endDrift: Double
    let end: Double

    var entries: [DJTimedSet.Entry] {
        slots.enumerated().map { index, slot in
            .init(url: slot.url, start: slot.start, duration: slot.duration, overlap: slot.overlap,
                  cueIn: slot.mix?.into ?? 0, cueOut: index + 1 < slots.count ? slots[index + 1].mix?.out : nil,
                  bars: index + 1 < slots.count ? slots[index + 1].mix?.bars : nil,
                  sureIn: slot.mix?.sureIn ?? true, sureOut: index + 1 < slots.count ? slots[index + 1].mix?.sureOut ?? true : true)
        }
    }

    init(_ set: DJLiveSet, durations: [URL: Double], bars: [URL: DJBars] = [:]) {
        let tracks = (set.moments ?? []).enumerated().flatMap { index, moment in
            moment.tracks.map { url -> (url: URL, moment: Int, duration: Double, estimated: Bool) in
                let known = durations[url].flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
                return (url, index, known ?? Self.assumedDuration, known == nil)
            }
        }
        let target = Double(set.minutes * 60)
        let lengths = tracks.map(\.duration)
        var overlaps = [Double](repeating: 0, count: tracks.count)
        var mixes = [DJMix?](repeating: nil, count: tracks.count)
        var delay = 0.0           // the first track waits this long so the impact is exact

        /// Moves each mix of a stretch to a phrase head, passing on what one gains or loses to the next.
        func align(_ range: Range<Int>, _ fitted: [Double], need: Double, neverLate: Bool, after earliest: Double = 0) {
            var debt = 0.0
            var options: [Int: [DJMix]] = [:]
            for index in range {
                let wanted = fitted[index - range.lowerBound]
                overlaps[index] = wanted
                guard !tracks[index - 1].estimated, !tracks[index].estimated,
                      let playing = bars[tracks[index - 1].url], let next = bars[tracks[index].url] else { continue }
                let found = DJMix.options(playing, lengths[index - 1], next, lengths[index], after: index == range.lowerBound ? earliest : 0)
                guard let best = found.min(by: { abs($0.overlap - wanted - debt) < abs($1.overlap - wanted - debt) }) else { continue }
                options[index] = found
                mixes[index] = best
                overlaps[index] = best.overlap
                debt += wanted - best.overlap
            }
            func miss(_ late: Double) -> Double { neverLate && late > 0.25 ? 1000 + late : abs(late) }
            for _ in 0..<4 {
                let late = need - range.reduce(0) { $0 + overlaps[$1] }
                var best: (miss: Double, index: Int, mix: DJMix)?
                for (index, found) in options {
                    for mix in found {
                        let after = miss(late - (mix.overlap - overlaps[index]))
                        if after < (best.map { $0.miss } ?? (miss(late) - 1)) || (after == best?.miss && index < best!.index) { best = (after, index, mix) }
                    }
                }
                guard let best else { return }
                mixes[best.index] = best.mix
                overlaps[best.index] = best.mix.overlap
            }
        }
        var drift = 0.0
        var landing: Double?
        var endStart = 0          // first track of the stretch that ends the set
        var elapsed = 0.0         // where that stretch starts

        if let anchor = set.anchor, let position = tracks.firstIndex(where: { $0.url == anchor }) {
            let impact = min(set.impact, lengths[position])
            let wanted = Double(set.at * 60) - impact
            // Every mix up to the anchor stretches or tightens so the impact lands on time.
            let excess = lengths[..<position].reduce(0, +) - wanted
            let fitted = Self.fit(excess, caps: Self.caps(lengths, 1..<(position + 1)))
            align(1..<(position + 1), fitted, need: excess, neverLate: true)
            var start = lengths[..<position].reduce(0, +) - overlaps[...position].reduce(0, +)
            // Whole phrases rarely add up to the minute: the night starts a few seconds late instead.
            let early = wanted - start
            if mixes[...position].contains(where: { $0 != nil }), early > 0, early <= Self.latestStart {
                delay = early
                start = wanted
            }
            landing = start + impact
            drift = start - wanted
            endStart = position
            elapsed = start
        }
        if !tracks.isEmpty {
            let remaining = lengths[endStart...].reduce(0, +)
            var caps = Self.caps(lengths, (endStart + 1)..<max(endStart + 1, tracks.count))
            if landing != nil, !caps.isEmpty {
                // The next track waits until the impact has played.
                caps[0] = min(caps[0], max(0, lengths[endStart] - set.impact))
            }
            let fitted = Self.fit(remaining - (target - elapsed), caps: caps)
            align((endStart + 1)..<max(endStart + 1, tracks.count), fitted, need: remaining - (target - elapsed), neverLate: false,
                  after: landing == nil ? 0 : set.impact)
        }

        var time = delay
        slots = tracks.enumerated().map { index, track in
            time -= overlaps[index]
            defer { time += track.duration }
            return Slot(url: track.url, moment: track.moment, start: max(0, time), duration: track.duration,
                        overlap: overlaps[index], estimated: track.estimated, mix: mixes[index])
        }
        end = slots.last?.end ?? 0
        self.landing = landing
        anchorDrift = abs(drift) < 0.5 ? 0 : drift
        let over = (slots.last?.end ?? 0) - target
        endDrift = abs(over) < (mixes.contains { $0 != nil } ? Self.phraseSlack : 0.5) ? 0 : over
    }

    private static func caps(_ lengths: [Double], _ range: Range<Int>) -> [Double] {
        range.map { cap(lengths[$0 - 1], lengths[$0]) }
    }

    /// The longest comfortable mix between two lengths.
    static func cap(_ a: Double, _ b: Double) -> Double { min(longestMix, 0.35 * min(a, b)) }

    /// Mix lengths that absorb `excess` seconds as evenly as each pair allows. Out of reach, it returns
    /// the closest playable mixes and the caller reports the difference.
    private static func fit(_ excess: Double, caps: [Double]) -> [Double] {
        let floors = caps.map { min(shortestMix, $0) }
        guard excess > floors.reduce(0, +) else { return floors }
        guard excess < caps.reduce(0, +) else { return caps }
        var low = 0.0
        var high = longestMix
        for _ in 0..<48 {
            let middle = (low + high) / 2
            let sum = zip(floors, caps).reduce(0) { $0 + max($1.0, min(middle, $1.1)) }
            if sum < excess { low = middle } else { high = middle }
        }
        return zip(floors, caps).map { max($0, min(high, $1)) }
    }
}

/// Where a track meets its neighbours, in seconds of that track. Always on a phrase head: without a beat
/// there is nothing to point at.
nonisolated struct DJMixPoints: Equatable, Sendable {
    private(set) var previous: URL?
    private(set) var next: URL?
    /// The track before has faded out by here.
    private(set) var leaves: Double?
    /// The track after starts here.
    private(set) var enters: Double?

    /// Only who comes before and after.
    init(_ url: URL, order: [URL]) {
        guard let index = order.firstIndex(of: url) else { return }
        previous = index > 0 ? order[index - 1] : nil
        next = index + 1 < order.count ? order[index + 1] : nil
    }

    /// The mixes a set really plays.
    init(_ url: URL, schedule: DJSetSchedule) {
        self.init(url, order: schedule.slots.map(\.url))
        guard let index = schedule.slots.firstIndex(where: { $0.url == url }) else { return }
        leaves = schedule.slots[index].mix?.leaves
        if index + 1 < schedule.slots.count { enters = schedule.slots[index + 1].mix?.out }
    }

    /// A playlist has no timing of its own, so every mix gets about 16 bars.
    init(_ url: URL, playlist: [URL], durations: (URL) -> Double?, bars: [URL: DJBars]) {
        self.init(url, order: playlist)
        func mix(_ from: URL?, _ to: URL?) -> DJMix? {
            guard let from, let to, let playing = bars[from], let next = bars[to],
                  let length = durations(from), let nextLength = durations(to) else { return nil }
            return DJMix.options(playing, length, next, nextLength).min { (abs($0.bars - 16), $1.out) < (abs($1.bars - 16), $0.out) }
        }
        leaves = mix(previous, url)?.leaves
        enters = mix(url, next)?.out
    }
}

/// "4:36", then "10s", "9s"… until a point of the track, at the speed it is playing.
nonisolated struct DJCountdown: Equatable, Sendable {
    static let close = 10
    /// Whole seconds left. Nothing once the point has passed.
    let seconds: Int?

    init(to point: Double, from now: Double, rate: Double = 1) {
        let left = (point - now) / max(0.1, rate)
        seconds = left.isFinite && left > 0 ? Int(left.rounded(.up)) : nil
    }

    var isClose: Bool { seconds.map { $0 <= Self.close } ?? false }
    var text: String? { seconds.map { $0 < 60 ? "\($0)s" : String(format: "%d:%02d", $0 / 60, $0 % 60) } }
}

/// How two neighbours meet: tempo and key, in the words a DJ would use.
nonisolated struct DJSetTransition: Equatable, Sendable {
    enum Fit: Int, Sendable { case smooth, stretch, jump, unknown }
    let fit: Fit
    let text: String
    let cost: Double
    /// How far the incoming track is from the playing one, e.g. +0.017. Half and double time count as equal.
    private(set) var tempoChange: Double?
    /// Steps on the Camelot wheel. Up to one blends.
    private(set) var keySteps: Int?
    /// About 3 BPM in a house set: more than this is felt on the floor.
    static let steady = 0.025

    init(_ from: DJTrackMetadata?, _ to: DJTrackMetadata?) {
        var parts: [String] = []
        var level = 0
        var cost = 0.0
        if let a = from?.bpm, let b = to?.bpm, a > 0, b > 0 {
            // Half and double time mix like the same tempo.
            let signed = [0.5, 1, 2].map { Double(b) * $0 / Double(a) - 1 }.min { abs($0) < abs($1) }!
            let change = abs(signed)
            tempoChange = signed
            parts.append(a == b ? "\(a) BPM" : "\(a) → \(b) BPM")
            if change > 0.08 { level = 2 } else if change > 0.04 { level = 1 }
            cost += min(1, change / 0.12)
        } else { cost += 0.4 }
        if let a = from?.key.flatMap({ CamelotKey($0) }), let b = to?.key.flatMap({ CamelotKey($0) }) {
            let gap = abs(a.number - b.number)
            let distance = min(gap, 12 - gap) + (a.isMajor == b.isMajor ? 0 : 1)
            keySteps = distance
            parts.append(a == b ? "same key \(a.shown)" : "\(a.shown) → \(b.shown)")
            if distance > 2 { level = max(level, 1) }
            cost += 0.6 * min(1, Double(distance) / 4)
            // Moving the tempo can hide behind a matching key, and a new key behind a steady beat. Both at once stand out.
            if distance > 1, let change = tempoChange.map(abs), change > Self.steady {
                level = max(level, distance > 2 ? 2 : 1)
                cost += 0.4
            }
        } else { cost += 0.25 }
        self.cost = cost
        text = parts.joined(separator: " · ")
        fit = parts.isEmpty ? .unknown : Fit(rawValue: level)!
    }
}

/// How a track would sit between two others, as a traffic light: green blends, amber is worth a listen,
/// red fights the mix. The worse of its two mixes decides.
nonisolated struct DJDropFit: Equatable, Sendable {
    enum Light: Int, Sendable {
        case yes, maybe, no, unknown
        var word: String { ["Fits", "Maybe", "Clashes", "Not read yet"][rawValue] }
    }
    let light: Light
    /// What decided it, e.g. "3A → 8A key clash".
    let reason: String

    typealias Side = (metadata: DJTrackMetadata?, energy: Int?)

    init(_ track: Side, after previous: Side?, before next: Side?) {
        var worst: (light: Int, reason: String)?
        var known = false
        func note(_ level: Int, _ text: String) {
            known = true
            if level > (worst?.light ?? 0) { worst = (level, text) }
        }
        for pair in [previous.map { ($0, track) }, next.map { (track, $0) }].compactMap({ $0 }) {
            let mix = DJSetTransition(pair.0.metadata, pair.1.metadata)
            if let change = mix.tempoChange.map(abs), let a = pair.0.metadata?.bpm, let b = pair.1.metadata?.bpm {
                note(change > 0.08 ? 2 : change > 0.04 ? 1 : 0, "\(a) → \(b) BPM")
            }
            if let steps = mix.keySteps, let a = pair.0.metadata?.key, let b = pair.1.metadata?.key {
                note(steps > 3 ? 2 : steps > 2 ? 1 : 0, "\(KeyNotation.current.text(a)) → \(KeyNotation.current.text(b))")
            }
            if mix.fit != .smooth, let change = mix.tempoChange.map(abs), change > DJSetTransition.steady, let steps = mix.keySteps, steps > 1 {
                note(steps > 2 ? 2 : 1, mix.text)
            }
            if let a = pair.0.energy, let b = pair.1.energy {
                note(abs(a - b) > 4 ? 2 : abs(a - b) > 2 ? 1 : 0, "energy \(a) → \(b)")
            }
        }
        let light = !known ? .unknown : Light(rawValue: worst?.light ?? 0)!
        self.light = light
        reason = worst.map { "\(light.word) · \($0.reason)" } ?? light.word
    }

    private init(light: Light, reason: String) {
        self.light = light
        self.reason = reason
    }

    /// The same place once the ears had a say: what rubs lowers the light and is the reason shown.
    func rubbed(by rubs: [DJRub]) -> DJDropFit {
        if let mine = rubs.first(where: { $0.said != nil }) {
            let light: Light = mine.said == true ? .yes : .no
            return .init(light: light, reason: "\(light.word) · \(mine.text)")
        }
        let rubs = rubs.filter { !$0.liked }
        guard let worst = rubs.first(where: \.hard) ?? rubs.first else { return self }
        let level: Light = worst.hard ? .no : .maybe
        guard light == .yes || light == .unknown || light == .maybe && worst.hard else { return self }
        return .init(light: level, reason: "\(level.word) · \(worst.text)")
    }
}

/// Something two neighbours would fight over. `hard` is worth moving a track for.
nonisolated struct DJRub: Equatable, Sendable {
    let hard: Bool
    let text: String
    /// The DJ heard this mix and said whether it works.
    var said: Bool? = nil
    /// The DJ connected the two songs. It draws them closer and never lowers a light.
    var liked = false
    var cost: Double { liked ? -0.8 : said.map { $0 ? -1.2 : 2 } ?? (hard ? 1 : 0.45) }

    typealias Between = @Sendable (URL, URL) -> [DJRub]
}

/// Suggestions the artist applies with one click, and can always undo.
nonisolated enum DJSetComposer {
    struct Fix: Identifiable, Equatable, Sendable {
        enum Kind: Equatable, Sendable { case bench, add, swap(with: URL) }
        let track: URL
        let kind: Kind
        let result: DJLiveSet
        let anchorDrift: Double
        let endDrift: Double
        var id: String { "\(track.path)|\(kind)" }
    }

    /// Single changes that put the impact (then the ending) on time, best first.
    static func fixes(_ set: DJLiveSet, durations: [URL: Double], metadata: [URL: DJTrackMetadata], bars: [URL: DJBars] = [:],
                      limit: Int = 3) -> [Fix] {
        let now = DJSetSchedule(set, durations: durations, bars: bars)
        guard now.anchorDrift != 0 || now.endDrift != 0, let moments = set.moments else { return [] }
        let order = set.order
        let anchorPosition = set.anchor.flatMap { order.firstIndex(of: $0) }
        let beforeAnchor = now.anchorDrift != 0
        // Only touch the stretch that is off, so a midnight that already works stays put.
        let stretch: [URL]
        if let position = anchorPosition {
            stretch = beforeAnchor ? Array(order[..<position]) : Array(order[(position + 1)...])
        } else { stretch = order }
        let late = beforeAnchor ? now.anchorDrift > 0 : now.endDrift > 0
        let playing = Set(order.map(song))
        let bench = (set.bench ?? []).filter { durations[$0] != nil && !playing.contains(song($0)) }
        var found: [(fix: Fix, score: Double)] = []

        func consider(_ track: URL, _ kind: Fix.Kind, _ change: (inout DJLiveSet) -> Void) {
            var next = set
            change(&next)
            let after = DJSetSchedule(next, durations: durations, bars: bars)
            let before = beforeAnchor ? abs(now.anchorDrift) : abs(now.endDrift)
            let left = beforeAnchor ? abs(after.anchorDrift) : abs(after.endDrift)
            guard left < before * 0.5, beforeAnchor || after.anchorDrift == 0 else { return }
            let mixes = after.slots.dropFirst().map { pow(($0.overlap - DJSetSchedule.preferredMix) / 60, 2) }
            let comfort = mixes.reduce(0, +) / Double(max(1, mixes.count))
            let order = next.order
            let flow = zip(order, order.dropFirst()).reduce(0) { $0 + DJSetTransition(metadata[$1.0], metadata[$1.1]).cost }
            let size: Double
            if case .swap = kind { size = 0.35 } else { size = 0 }
            found.append((Fix(track: track, kind: kind, result: next, anchorDrift: after.anchorDrift, endDrift: after.endDrift),
                          left / 30 + comfort + flow / Double(max(1, order.count)) + size))
        }

        if late {
            for track in stretch { consider(track, .bench) { $0.moveToBench(track) } }
        } else {
            for track in bench {
                guard let spot = bestSpot(track, in: set, within: stretch, before: beforeAnchor ? set.anchor : nil,
                                          metadata: metadata, moments: moments) else { continue }
                consider(track, .add) { $0.place(track, moment: spot.moment, before: spot.before) }
            }
        }
        if !found.contains(where: { beforeAnchor ? $0.fix.anchorDrift == 0 : $0.fix.endDrift == 0 }) {
            for out in stretch {
                guard let moment = moments.first(where: { $0.tracks.contains(out) }) else { continue }
                for track in bench.prefix(80) {
                    consider(track, .swap(with: out)) {
                        $0.place(track, moment: moment.id, before: out)
                        $0.moveToBench(out)
                    }
                }
            }
        }
        var used = Set<URL>()
        return found.sorted { $0.score < $1.score }.map(\.fix).filter { used.insert($0.track).inserted }.prefix(limit).map { $0 }
    }

    private static func bestSpot(_ track: URL, in set: DJLiveSet, within stretch: [URL], before anchor: URL?,
                                 metadata: [URL: DJTrackMetadata], moments: [DJSetMoment])
        -> (moment: UUID, before: URL?)? {
        var best: (cost: Double, moment: UUID, before: URL?)?
        for (index, next) in stretch.enumerated() {
            guard let moment = moments.first(where: { $0.tracks.contains(next) }) else { continue }
            let previous = index > 0 ? stretch[index - 1] : nil
            var cost = DJSetTransition(metadata[track], metadata[next]).cost
            if let previous {
                cost += DJSetTransition(metadata[previous], metadata[track]).cost
                    - DJSetTransition(metadata[previous], metadata[next]).cost
            } else { cost += 0.3 }
            if best == nil || cost < best!.cost { best = (cost, moment.id, next) }
        }
        if best == nil {
            if let anchor, let index = moments.firstIndex(where: { $0.tracks.contains(anchor) }) {
                return index > 0 ? (moments[index - 1].id, nil) : (moments[index].id, anchor)
            }
            return moments.last.map { ($0.id, nil) }
        }
        return best.map { ($0.moment, $0.before) }
    }

    private static func song(_ url: URL) -> String {
        url.deletingPathExtension().lastPathComponent.lowercased()
    }

    /// 0 calm … 1 peak, from the verified profile or local audio traits.
    static func energy(_ track: DJTrackMetadata?) -> Double? {
        if let energy = track?.profile?.energy { return min(1, max(0, Double(energy) / 10)) }
        guard let traits = track?.traits else { return nil }
        let tempo = track?.bpm.map { min(1, max(0, (Double($0) - 95) / 40)) } ?? 0.5
        return 0.4 * traits.density + 0.2 * traits.bass + 0.3 * tempo + 0.1 * (1 - traits.dynamics)
    }

    /// Fills every moment from the set and its bench: each track goes where its energy belongs, then
    /// neighbours are ordered by tempo and key. The anchor stays where the artist put it.
    static func compose(_ set: DJLiveSet, durations: [URL: Double], metadata: [URL: DJTrackMetadata],
                        energies: [URL: Double] = [:], bars: [URL: DJBars] = [:], rubs: DJRub.Between = { _, _ in [] }) -> DJLiveSet {
        func energy(_ url: URL) -> Double? { energies[url] ?? Self.energy(metadata[url]) }
        guard var moments = set.moments, !moments.isEmpty else { return set }
        let inSet = Set(set.order)
        var songs = Set(set.anchor.map { [song($0)] } ?? [])
        let candidates = (set.order + (set.bench ?? [])).filter { $0 != set.anchor }
        // The same song kept in two folders plays once.
        let pool = candidates.filter { durations[$0] != nil && songs.insert(song($0)).inserted }
        let pooled = Set(pool)
        let unread = candidates.filter { !pooled.contains($0) }
        let ranked = pool.sorted { (energy($0) ?? 0.5, $0.path) < (energy($1) ?? 0.5, $1.path) }
        var level: [URL: Double] = [:]
        for (index, url) in ranked.enumerated() { level[url] = Double(index) / Double(max(1, ranked.count - 1)) }

        let anchorMoment = set.anchor.flatMap { anchor in moments.firstIndex { $0.tracks.contains(anchor) } }
        // Seconds each moment can hold, scaled so the stretches before and after the anchor add up.
        var room = moments.map { Double($0.minutes * 60) }
        func scale(_ range: Range<Int>, to seconds: Double) {
            let sum = range.reduce(0) { $0 + room[$1] }
            guard sum > 0 else { return }
            for index in range { room[index] *= max(0, seconds) / sum }
        }
        let anchorLength = set.anchor.flatMap { durations[$0] } ?? 0
        if let index = anchorMoment {
            let start = Double(set.at * 60) - set.impact
            scale(0..<index, to: start)
            room[index] = 0
            scale((index + 1)..<moments.count, to: Double(set.minutes * 60) - start - anchorLength)
        } else { scale(0..<moments.count, to: Double(set.minutes * 60)) }

        for index in moments.indices { moments[index].tracks = [] }
        if let anchor = set.anchor, let index = anchorMoment { moments[index].tracks = [anchor] }
        // The calmest moment takes the calmest music at hand and the strongest one the strongest.
        let open = moments.indices.filter { room[$0] > 0 }.map { moments[$0].energy }
        let calm = open.min() ?? 1, spread = max(1, (open.max() ?? 5) - calm)
        var pairs: [(cost: Double, track: URL, moment: Int)] = []
        for track in pool {
            for index in moments.indices where room[index] > 0 {
                let wanted = Double(moments[index].energy - calm) / Double(spread)
                // Tracks the artist already chose come before the bench.
                pairs.append((abs((level[track] ?? 0.5) - wanted) + (inSet.contains(track) ? 0 : 0.3), track, index))
            }
        }
        pairs.sort { ($0.cost, $0.track.path, $0.moment) < ($1.cost, $1.track.path, $1.moment) }
        var placed = Set<URL>()
        for pair in pairs where !placed.contains(pair.track) {
            let length = max(30, durations[pair.track]! - DJSetSchedule.preferredMix)
            guard room[pair.moment] > length / 2 else { continue }
            room[pair.moment] -= length
            moments[pair.moment].tracks.append(pair.track)
            placed.insert(pair.track)
        }
        var next = set
        next.moments = moments
        next.bench = pool.filter { !placed.contains($0) } + unread
        var previous: URL?
        for index in moments.indices {
            smooth(&next, moment: index, after: previous, metadata: metadata, energies: energies, rubs: rubs)
            previous = next.moments?[index].tracks.last ?? previous
        }
        for _ in 0..<8 {
            guard let fix = fixes(next, durations: durations, metadata: metadata, bars: bars, limit: 1).first else { break }
            next = fix.result
        }
        return next
    }

    /// The tracks whose tempo is close enough for one night, when there is more music than it needs. Half and double time are the
    /// same tempo. A track without a tempo cannot be judged, so it stays out.
    static func steady(_ tracks: [URL], seconds: Double, durations: [URL: Double], metadata: [URL: DJTrackMetadata]) -> [URL] {
        let known = tracks.compactMap { url in metadata[url]?.bpm.flatMap { $0 > 0 ? (url: url, tempo: log2(Double($0)), length: durations[url] ?? 0) : nil } }
        // Twice the music leaves room to choose by energy and key.
        let wanted = seconds * 2
        guard known.reduce(0, { $0 + $1.length }) > wanted else { return tracks }
        func distance(_ a: Double, _ b: Double) -> Double { let gap = abs(a - b).truncatingRemainder(dividingBy: 1); return min(gap, 1 - gap) }
        var best: (reach: Double, centre: Double)?
        for centre in Set(known.map(\.tempo)).sorted() {
            var held = 0.0
            for item in known.map({ (distance($0.tempo, centre), $0.length) }).sorted(by: { $0.0 < $1.0 }) {
                held += item.1
                if held >= wanted { if best.map({ item.0 < $0.reach }) ?? true { best = (item.0, centre) }; break }
            }
        }
        guard let best else { return tracks }
        let near = Set(known.filter { distance($0.tempo, best.centre) <= max(best.reach, log2(1.04)) + 1e-9 }.map(\.url))
        return tracks.filter(near.contains)
    }

    /// Swaps tracks that fight their neighbours for others from the bench with much the same energy and length.
    static func polish(_ set: DJLiveSet, loved: Set<URL>, durations: [URL: Double], metadata: [URL: DJTrackMetadata],
                       energies: [URL: Double] = [:], rubs: DJRub.Between = { _, _ in [] }) -> DJLiveSet {
        struct Pair: Hashable { let from, to: URL }
        var known: [Pair: Double] = [:]
        func cost(_ from: URL?, _ to: URL?) -> Double {
            guard let from, let to else { return 0 }
            if let cost = known[Pair(from: from, to: to)] { return cost }
            let mix = DJSetTransition(metadata[from], metadata[to])
            let cost = mix.cost + (mix.fit == .jump ? 0.6 : 0) + rubs(from, to).reduce(0) { $0 + $1.cost }
            known[Pair(from: from, to: to)] = cost
            return cost
        }
        func energy(_ url: URL) -> Double { energies[url] ?? Self.energy(metadata[url]) ?? 0.5 }
        var next = set
        for _ in 0..<40 {
            let order = next.order, songs = Set(order.map(song))
            var best: (gain: Double, out: URL, into: URL)?
            for (index, out) in order.enumerated() where out != next.anchor {
                let before = index > 0 ? order[index - 1] : nil, after = index + 1 < order.count ? order[index + 1] : nil
                let now = cost(before, out) + cost(out, after)
                for into in next.bench ?? [] {
                    guard let length = durations[into], abs(length - (durations[out] ?? 0)) < 90, metadata[into]?.bpm != nil,
                          !songs.contains(song(into)) || song(into) == song(out) else { continue }
                    let gain = now - cost(before, into) - cost(into, after) - 1.5 * abs(energy(into) - energy(out))
                        + (loved.contains(into) ? 0.3 : 0) - (loved.contains(out) ? 0.3 : 0)
                    if gain > 0.15, best.map({ gain > $0.gain }) ?? true { best = (gain, out, into) }
                }
            }
            guard let best else { break }
            next.replace(best.out, with: best.into)
        }
        return next
    }

    /// Reorders one moment so each track leads into the next. The anchor keeps its position.
    static func smooth(_ set: inout DJLiveSet, moment index: Int, after previous: URL?, metadata: [URL: DJTrackMetadata],
                       energies: [URL: Double] = [:], rubs: DJRub.Between = { _, _ in [] }) {
        func energy(_ url: URL) -> Double? { energies[url] ?? Self.energy(metadata[url]) }
        guard let moments = set.moments, moments.indices.contains(index) else { return }
        var left = moments[index].tracks
        let pinned = set.anchor.flatMap { left.firstIndex(of: $0) }
        if let pinned { left.remove(at: pinned) }
        var current = previous
        var result: [URL] = []
        let rising = moments[index].energy >= 3
        while !left.isEmpty {
            let scores = left.map { url -> Double in
                let level = energy(url) ?? 0.5
                let tempo = Double(metadata[url]?.bpm ?? 120) / 200
                // With nothing playing yet, open calm and slow; later prefer a gentle climb.
                guard let current else { return level + tempo }
                let climb = level - (energy(current) ?? 0.5)
                return DJSetTransition(metadata[current], metadata[url]).cost + 0.5 * abs(climb - (rising ? 0.03 : 0))
                    + rubs(current, url).reduce(0) { $0 + $1.cost }
            }
            let pick = scores.indices.min { scores[$0] < scores[$1] }!
            current = left.remove(at: pick)
            result.append(current!)
        }
        if let pinned, let anchor = set.anchor { result.insert(anchor, at: min(pinned, result.count)) }
        set.moments?[index].tracks = result
    }
}
