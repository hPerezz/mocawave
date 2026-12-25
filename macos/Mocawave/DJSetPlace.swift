import Foundation

/// A place in a set for one more track, and how it would sit there. Every gap of the night is tried and
/// the cheapest wins: both mixes first (tempo above key), then the energy around it and of the moment, then the anchor's time.
nonisolated struct DJSetPlace: Equatable, Sendable {
    let moment: DJSetMoment
    let previous: URL?
    let next: URL?
    /// The track of the same moment it goes before (nil: at the moment's end).
    let before: URL?
    /// Seconds into the set when it would come in.
    let start: Double
    let fit: DJDropFit
    let cost: Double

    /// How far a player's standard pitch range goes. A key clash can hide behind drums; a tempo out of reach cannot be mixed.
    private static let pitch = 0.06

    /// The best places first, one per gap, in the whole set or in one moment. `energies` go from 1 to 10.
    static func best(_ track: URL, in set: DJLiveSet, durations: [URL: Double], metadata: [URL: DJTrackMetadata],
                     energies: [URL: Int] = [:], bars: [URL: DJBars] = [:], rubs: DJRub.Between = { _, _ in [] },
                     within only: UUID? = nil, limit: Int = 3) -> [DJSetPlace] {
        var set = set
        set.adoptMoments(durations: durations)
        guard !set.order.contains(track), let moments = set.moments else { return [] }
        let order = set.order
        let drift = abs(DJSetSchedule(set, durations: durations, bars: bars).anchorDrift)
        func side(_ url: URL) -> DJDropFit.Side { (metadata[url], energies[url]) }
        func level(_ url: URL) -> Double? { energies[url].map { Double($0) / 10 } ?? DJSetComposer.energy(metadata[url]) }

        var gaps: [Int: DJSetPlace] = [:]
        var first = 0
        for moment in moments {
            for position in 0...moment.tracks.count where only == nil || only == moment.id {
                let gap = first + position
                let previous = gap > 0 ? order[gap - 1] : nil, next = gap < order.count ? order[gap] : nil
                let before = position < moment.tracks.count ? moment.tracks[position] : nil
                var changed = set
                changed.insert(track, moment: moment.id, before: before)
                let schedule = DJSetSchedule(changed, durations: durations, bars: bars)
                let into = previous.map { rubs($0, track) } ?? [], out = next.map { rubs(track, $0) } ?? [], rubbing = into + out
                let fit = DJDropFit.between(side(track), after: previous.map(side), into, before: next.map(side), out)

                let mixes = [previous.map { DJSetTransition(metadata[$0], metadata[track]) },
                             next.map { DJSetTransition(metadata[track], metadata[$0]) }].compactMap { $0 }

                var cost: Double
                switch fit.light {
                case .yes: cost = 0
                case .maybe: cost = mixes.contains { abs($0.tempoChange ?? 0) > pitch } ? 1.6 : 0.6
                case .no: cost = 1.6
                case .unknown: cost = 0.5
                }
                cost += rubbing.reduce(0) { $0 + $1.cost } / Double(max(1, mixes.count))
                cost += mixes.isEmpty ? 1 : mixes.map(\.cost).reduce(0, +) / Double(mixes.count)
                // Slower than both neighbours, or faster, the floor leaves its tempo for one track and has to come back.
                if let into = mixes.first?.tempoChange, let out = mixes.last?.tempoChange, mixes.count == 2, into * out < 0 {
                    cost += min(1.5, min(abs(into), abs(out)) / pitch)
                }
                // Opening or closing the night is a choice of its own, so it has to be clearly better.
                if mixes.count == 1 { cost += 0.15 }
                if let mine = level(track) {
                    let near = [previous, next].compactMap { $0.flatMap(level) }
                    if !near.isEmpty { cost += abs(mine - near.reduce(0, +) / Double(near.count)) }
                    cost += 0.8 * abs(mine - Double(moment.energy) / 5)
                }
                cost += min(1, max(0, abs(schedule.anchorDrift) - drift) / 120)

                if gaps[gap].map({ cost < $0.cost }) ?? true {
                    gaps[gap] = DJSetPlace(moment: moment, previous: previous, next: next, before: before,
                                          start: schedule.slots.first { $0.url == track }?.start ?? 0, fit: fit, cost: cost)
                }
            }
            first += moment.tracks.count
        }
        return gaps.sorted { ($0.value.cost, $0.key) < ($1.value.cost, $1.key) }.prefix(limit).map(\.value)
    }
}

/// One place of one set, with the track that could go there.
nonisolated struct DJPlacePreview: Equatable, Sendable {
    let set: UUID
    let track: URL
    let place: DJSetPlace
}

nonisolated extension DJLiveSet {
    /// Puts a track that may be new to the set in one exact place.
    mutating func insert(_ track: URL, moment id: UUID, before target: URL?) {
        add([track], moment: nil)
        place(track, moment: id, before: target)
    }

    /// Puts a track right before or after another, in the same moment.
    mutating func insert(_ track: URL, beside target: URL, after: Bool) {
        guard track != target, let moment = moments?.first(where: { $0.tracks.contains(target) }) else { return }
        let rest = moment.tracks.filter { $0 != track }
        let next = rest.firstIndex(of: target).map { $0 + 1 }.flatMap { rest.indices.contains($0) ? rest[$0] : nil }
        insert(track, moment: moment.id, before: after ? next : target)
    }
}

nonisolated extension DJDropFit {
    /// Between two neighbours, each mix with what was said of it. The worse one decides.
    static func between(_ track: Side, after previous: Side?, _ before: [DJRub], before next: Side?, _ after: [DJRub]) -> DJDropFit {
        let sides = [previous.map { DJDropFit(track, after: $0, before: nil).rubbed(by: before) },
                     next.map { DJDropFit(track, after: nil, before: $0).rubbed(by: after) }].compactMap { $0 }
        let known = sides.filter { $0.light != .unknown }
        return known.max { $0.light.rawValue < $1.light.rawValue } ?? sides.first ?? DJDropFit(track, after: nil, before: nil)
    }
}
