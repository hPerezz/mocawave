import Combine
import Foundation

/// How one track of a set gives way to the next: when it starts, how long it takes and what each side does.
nonisolated struct DJHandover: Equatable, Sendable {
    enum Style: Sendable {
        /// Beats together for the whole mix, one low end at a time.
        case blend
        /// The "1" of one side is not certain: the first leaves within two bars, so loose kicks do not pile up.
        case quick
        /// The tempos are too far apart to run together: the first leaves within a bar.
        case cut
        /// No beat is known: a plain fade.
        case fade
    }

    /// Furthest a track may be sped up or slowed down to meet the one playing.
    static let reach = 0.06

    let style: Style
    /// Second of the playing track where the next one comes in.
    let start: Double
    /// Seconds of the playing track until it is gone.
    let length: Double
    /// Second of the next track that lands on `start`.
    let into: Double
    /// Speed that puts the next track on the beat of the one playing.
    let speed: Double
    /// Bar of the next track, in seconds.
    let bar: Double

    /// Whether both beats run together.
    var matched: Bool { style == .blend || style == .quick }

    init?(from index: Int, in slots: [DJSetSchedule.Slot], bars: [URL: DJBars]) {
        guard slots.indices.contains(index), slots.indices.contains(index + 1) else { return nil }
        let playing = slots[index], next = slots[index + 1]
        guard !playing.estimated, playing.duration > 1 else { return nil }
        guard let mix = next.mix, let ours = bars[playing.url], let theirs = bars[next.url] else {
            let length = min(playing.duration / 2, 12, max(0.5, next.overlap))
            style = .fade; start = playing.duration - max(length, next.overlap); self.length = length
            into = 0; speed = 1; bar = 2
            return
        }
        let here = ours.length(from: mix.out, bars: mix.bars), there = theirs.length(from: mix.into, bars: mix.bars)
        var ratio = there / here
        while ratio > 1.42 { ratio /= 2 }
        while ratio < 0.71 { ratio *= 2 }
        let together = abs(ratio - 1) <= Self.reach
        style = !together ? .cut : mix.sure ? .blend : .quick
        start = mix.out
        let count: Double
        switch style {
        case .blend: count = Double(mix.bars)
        case .quick: count = 2
        default: count = 1
        }
        length = max(0.1, min(count * here, playing.duration - mix.out))
        into = mix.into
        speed = together ? ratio : 1
        bar = there
    }

    struct Side: Equatable, Sendable {
        /// 0 to 1.
        var level: Float = 1
        /// Decibels on the low end. 0 leaves it alone.
        var low: Float = 0
    }

    static let lowOut: Float = -26

    /// What each side does at a point of the mix, from 0 to 1. Together they never add up to more than one track.
    func sides(at progress: Double) -> (out: Side, into: Side) {
        let p = min(1, max(0, progress))
        var out: Double, into: Double
        // The low end changes hands in the middle of a blend, and at once anywhere else.
        var swap = 1.0
        switch style {
        case .blend:
            into = sin(min(1, p * 2) * .pi / 2)
            out = cos(max(0, p * 2 - 1) * .pi / 2)
            swap = min(1, max(0, (p - 0.48) / 0.04))
        case .quick, .cut:
            into = min(1, p * 20)
            out = cos(p * .pi / 2)
            swap = min(1, p * 20)
        case .fade:
            into = sin(p * .pi / 2)
            out = cos(p * .pi / 2)
            return (.init(level: Float(out)), .init(level: Float(into)))
        }
        let sum = (into * into + out * out).squareRoot()
        if sum > 1 { into /= sum; out /= sum }
        return (.init(level: Float(out), low: Self.lowOut * Float(swap)), .init(level: Float(into), low: Self.lowOut * Float(1 - swap)))
    }
}

nonisolated extension DJBars {
    /// Seconds one bar takes from a point on, measured over the bars that follow it.
    func length(from time: Double, bars: Int) -> Double {
        let last = lines[lines.count - 1]
        let first = time >= last ? lines.count - 1 + Int(((time - last) / period).rounded())
            : lines.indices.min { abs(lines[$0] - time) < abs(lines[$1] - time) } ?? 0
        let count = max(1, bars)
        return (self.time(first + count) - self.time(first)) / Double(count)
    }
}

/// Plays a set through: when a track reaches its mix, the next one comes in on the beat and takes its place in the player.
/// Each track keeps its own engine, and both start from the clock of the sound card, so the beats hold.
@MainActor
final class DJAutoMixer: ObservableObject {
    static let shared = DJAutoMixer()
    static let key = "DJAutoMix.on"
    /// How long before the mix the next track is opened, and how long before it is given its start.
    private static let opens = 10.0, starts = 2.0
    /// Bars the next track takes to go back to its own tempo.
    private static let glideBars = 8.0

    struct Change: Equatable { let from: URL; let to: URL }

    @Published var isOn: Bool { didSet { defaults.set(isOn, forKey: Self.key); run() } }
    /// The last mix that began.
    @Published private(set) var change: Change?
    @Published private(set) var isMixing = false

    private struct Pair {
        let plan: DJHandover
        let change: Change
        let from: AudioPlayerViewModel
        let tab: PlayerTab
        let fromPlay: UInt64
        var settling: Double?
        var toPlay: UInt64 = 0
        /// Clock second where the next track sounds, and seconds the mix takes.
        var host = 0.0, seconds = 0.0
        /// Where the mix is picked up when playback jumped into the middle of it.
        var offset = 0.0
        var speed = 1.0
        var player: AudioPlayerViewModel { tab.viewModel }
    }

    private enum Stage { case idle, opening(Pair), armed(Pair), mixing(Pair, PlayerTab) }

    private struct Glide { let player: AudioPlayerViewModel; let url: URL; let play: UInt64; let from: Double; let start: Double; let seconds: Double }

    private let defaults: UserDefaults
    private weak var store: TabStore?
    private var slots: [DJSetSchedule.Slot] = []
    private var bars: [URL: DJBars] = [:]
    private var stage = Stage.idle
    private var glide: Glide?
    private var unreadable: Set<URL> = []
    private var loop: Task<Void, Never>?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        isOn = defaults.bool(forKey: Self.key)
    }

    /// The set on screen. It keeps playing through after the artist looks at something else.
    func follow(_ slots: [DJSetSchedule.Slot], bars: [URL: DJBars], in store: TabStore) {
        if self.slots.map(\.url) != slots.map(\.url) { unreadable = [] }
        self.slots = slots
        self.bars = bars
        self.store = store
        run()
    }

    private var isBusy: Bool { if case .idle = stage { return glide != nil }; return true }

    private func run() {
        guard loop == nil, isOn || isBusy else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.isOn || self.isBusy else { break }
                self.tick(at: DJDeckClock.now)
                try? await Task.sleep(nanoseconds: self.isBusy ? 20_000_000 : 100_000_000)
            }
            self?.loop = nil
        }
    }

    private func tick(at now: Double) {
        slide(at: now)
        switch stage {
        case .idle: look(at: now)
        case .opening(let pair): arm(pair, at: now)
        case .armed(let pair): begin(pair, at: now)
        case .mixing(let pair, let old): mix(pair, old: old, at: now)
        }
    }

    /// The mix the playing track is heading for.
    private func plan(for player: AudioPlayerViewModel) -> (DJHandover, Change)? {
        guard let url = player.loadedURL?.standardizedFileURL, let index = slots.firstIndex(where: { $0.url.standardizedFileURL == url }),
              let plan = DJHandover(from: index, in: slots, bars: bars) else { return nil }
        return (plan, .init(from: slots[index].url, to: slots[index + 1].url))
    }

    private func look(at now: Double) {
        guard isOn, glide == nil, let player = store?.selected.viewModel, player.isPlaying,
              let (plan, change) = plan(for: player), !unreadable.contains(change.to),
              let time = player.deckTime(at: now), time >= plan.start - Self.opens * player.deckRate, time < player.duration - 0.5 else { return }
        let tab = PlayerTab()
        tab.viewModel.opensAsDeck = true
        guard tab.viewModel.open(url: change.to, autoplay: false) else { unreadable.insert(change.to); return }
        var pair = Pair(plan: plan, change: change, from: player, tab: tab, fromPlay: player.playCount)
        pair.speed = plan.matched ? plan.speed * player.deckRate : 1
        stage = .opening(pair)
        tab.viewModel.setDeckSpeed(pair.speed)
    }

    /// Whether the playing track still heads for this mix: nobody paused it, moved it, changed the set or turned this off.
    private func holds(_ pair: Pair) -> Bool {
        guard isOn, store?.selected.viewModel === pair.from, pair.from.isPlaying, pair.from.playCount == pair.fromPlay,
              let (plan, change) = plan(for: pair.from) else { return false }
        return plan == pair.plan && change == pair.change
    }

    private func drop(_ pair: Pair) {
        pair.player.stopAndReset()
        stage = .idle
    }

    private func arm(_ opened: Pair, at now: Double) {
        var pair = opened
        guard holds(pair) else { return drop(pair) }
        let next = pair.player, plan = pair.plan
        if next.isPreparingAudio { return }
        guard next.duration > plan.into else { unreadable.insert(pair.change.to); return drop(pair) }
        // A track decoded first has only now an engine. Its clock needs a few readings before it can be trusted.
        if pair.settling == nil { next.setDeckSpeed(pair.speed); pair.settling = now; stage = .opening(pair) }
        next.readDeckClock()
        pair.from.readDeckClock()
        guard now - pair.settling! > 0.6 else { return }
        guard let time = pair.from.deckTime(at: now) else { return drop(pair) }
        let rate = pair.from.deckRate
        guard plan.start - time <= Self.starts * rate else { return }
        // Playback may have been moved into the mix: the next track joins where it would be by now.
        let begin = max(plan.start, time + 0.3 * rate), late = begin - plan.start
        let left = pair.from.duration - begin
        guard left > 0.1 else { return drop(pair) }
        pair.offset = late > 0 && plan.style == .blend ? min(1, late / plan.length) : 0
        let whole = pair.offset > 0 ? plan.length - late : plan.length
        pair.seconds = max(min(whole, left), min(1, left)) / rate
        let into = plan.into + (plan.matched ? late * plan.speed : 0)
        guard into < next.duration - 1 else { unreadable.insert(pair.change.to); return drop(pair) }
        pair.host = now + (begin - time) / rate
        next.setDeck(plan.sides(at: 0).into)
        next.seek(to: into)
        next.play(atClock: pair.host)
        guard next.isPlaying else { unreadable.insert(pair.change.to); return drop(pair) }
        pair.toPlay = next.playCount
        stage = .armed(pair)
    }

    private func begin(_ pair: Pair, at now: Double) {
        guard holds(pair) else { return drop(pair) }
        guard now >= pair.host, let store else { return }
        let old = store.handOver(to: pair.tab)
        stage = .mixing(pair, old)
        isMixing = true
        change = pair.change
    }

    private func mix(_ pair: Pair, old: PlayerTab, at now: Double) {
        let next = pair.player
        let same = next.loadedURL?.standardizedFileURL == pair.change.to.standardizedFileURL
        // Pausing, moving or opening something else ends the mix: only the track in the player stays.
        guard same, next.isPlaying, next.playCount == pair.toPlay, store?.selected === pair.tab else {
            finish(pair, old: old, at: now, neutral: same)
            return
        }
        let progress = pair.seconds > 0 ? (now - pair.host) / pair.seconds : 1
        guard progress < 1, pair.from.isPlaying else { return finish(pair, old: old, at: now, neutral: true) }
        let sides = pair.plan.sides(at: pair.offset + (1 - pair.offset) * progress)
        pair.from.setDeck(sides.out)
        next.setDeck(sides.into)
    }

    private func finish(_ pair: Pair, old: PlayerTab, at now: Double, neutral: Bool) {
        if old.isWorking {
            // Stems or MIDI still being made: the track finishes out of sight.
            old.viewModel.pause()
            old.viewModel.setDeck(.init())
            store?.keep(old)
        } else { old.viewModel.stopAndReset() }
        if neutral {
            pair.player.setDeck(.init())
            if pair.speed != 1 {
                glide = .init(player: pair.player, url: pair.change.to.standardizedFileURL, play: pair.player.playCount, from: pair.speed, start: now,
                              seconds: Self.glideBars * pair.plan.bar)
            }
        }
        isMixing = false
        stage = .idle
    }

    /// Takes a track back to its own tempo, too slowly to notice.
    private func slide(at now: Double) {
        guard let glide else { return }
        guard glide.player.loadedURL?.standardizedFileURL == glide.url else { self.glide = nil; return }
        let done = min(1, (now - glide.start) / glide.seconds)
        // Moving to another point is a break in the sound anyway, and the next mix may be close: no need to go slowly.
        if done >= 1 || !glide.player.isPlaying || glide.player.playCount != glide.play {
            glide.player.setDeckSpeed(1)
            self.glide = nil
        } else { glide.player.setDeckSpeed(glide.from + (1 - glide.from) * done) }
    }
}
