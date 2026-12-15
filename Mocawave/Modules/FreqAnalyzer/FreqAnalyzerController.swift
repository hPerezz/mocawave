import AVFoundation
import Combine
import SwiftUI

/// What the analyzer listens to: the whole mix (what goes to the speakers) or one stem (pre-fader, so a
/// muted stem can still be read).
enum AnalyzerTarget: Hashable, Sendable {
    case mix
    case stem(StemKind)

    var title: String {
        switch self {
        case .mix: return "MIX"
        case .stem(let kind): return kind.title
        }
    }

    var color: Color {
        switch self {
        case .mix: return MocaTheme.Cue.introOutro   // the app's waveform blue
        case .stem(let kind): return kind.color
        }
    }
}

/// One analyzed source and its latest frame.
struct AnalyzerLayer: Equatable, Sendable {
    let target: AnalyzerTarget
    var frame: AnalyzerFrame
}

/// The frames, published on the main queue. Only the analyzer views observe it, so 30 frames a second
/// never redraw the rest of the window.
final class AnalyzerFeed: ObservableObject {
    // See StemPlayer for the isolated deinit back-deployment workaround.
    nonisolated deinit {}

    /// One layer per analyzed source, in the order they were added (drawn back to front).
    @Published fileprivate(set) var layers: [AnalyzerLayer] = []
    /// Bumped on every change of sources, so frames still in flight from a removed source are dropped.
    fileprivate var generation = 0

    init(layers: [AnalyzerLayer] = []) { self.layers = layers }

    /// The layer for `target`, silent until its first frame.
    func frame(for target: AnalyzerTarget) -> AnalyzerFrame {
        layers.first { $0.target == target }?.frame ?? .silent
    }
}

/// The analyzer: a tap on each analyzed node (one stem, several stems to compare, or the mix), a ~30 fps
/// timer on a background queue that turns the tapped audio into frames, and the feed the views draw. Idle cost
/// is zero: no tap and no timer when off, and nothing published once the sources have decayed to silence.
@MainActor
final class FreqAnalyzerController {
    // See StemPlayer for the isolated deinit back-deployment workaround.
    nonisolated deinit {}

    static let framesPerSecond = 30.0

    let feed = AnalyzerFeed()
    /// What is analyzed, in the order it was added.
    private(set) var targets: [AnalyzerTarget] = []
    private var sources: [AnalyzerTarget: (node: AVAudioNode, engine: FreqAnalyzerEngine)] = [:]
    private var timer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "wave.mocawave.freq-analyzer", qos: .userInitiated)

    /// Analyzes exactly these sources: taps added for new ones, removed for the ones gone. Each node must be
    /// attached to a running graph (others are skipped).
    func set(_ wanted: [(target: AnalyzerTarget, node: AVAudioNode)]) {
        let keep = Set(wanted.map(\.target))
        for (target, source) in sources where !keep.contains(target) || wanted.first(where: { $0.target == target })?.node !== source.node {
            if source.node.engine != nil { source.node.removeTap(onBus: 0) }
            sources[target] = nil
        }
        for (target, node) in wanted where sources[target] == nil {
            guard node.engine != nil else { continue }
            let engine = FreqAnalyzerEngine()
            node.installTap(onBus: 0, bufferSize: 2048, format: nil) { buffer, _ in
                engine.ingest(buffer)
            }
            sources[target] = (node, engine)
        }
        targets = wanted.map(\.target).filter { sources[$0] != nil }
        restartTimer()
    }

    /// Removes every tap (call before nodes are detached) and clears the views.
    func stop() { set([]) }

    private func restartTimer() {
        timer?.cancel()
        timer = nil
        let feed = self.feed
        feed.generation += 1
        let generation = feed.generation
        feed.layers = feed.layers.filter { targets.contains($0.target) }
        guard !targets.isEmpty else { return }

        let engines = targets.compactMap { target in sources[target].map { (target, $0.engine) } }
        let dt = Float(1 / Self.framesPerSecond)
        var latest: [AnalyzerTarget: AnalyzerFrame] = [:]
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 1 / Self.framesPerSecond, leeway: .milliseconds(4))
        timer.setEventHandler {
            var changed = false
            for (target, engine) in engines {
                if let frame = engine.nextFrame(dt: dt) {
                    latest[target] = frame
                    changed = true
                }
            }
            guard changed else { return }
            let layers = engines.map { AnalyzerLayer(target: $0.0, frame: latest[$0.0] ?? .silent) }
            DispatchQueue.main.async {
                guard feed.generation == generation else { return }
                feed.layers = layers
            }
        }
        timer.resume()
        self.timer = timer
    }

    /// After a seek: drop the old audio so the views don't show it for a frame.
    func resetInput() { sources.values.forEach { $0.engine.reset() } }
}
