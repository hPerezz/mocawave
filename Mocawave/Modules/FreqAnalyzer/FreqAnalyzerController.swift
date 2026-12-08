import AVFoundation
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

/// The frames, published on the main queue. Only the analyzer views observe it, so 30 frames a second
/// never redraw the rest of the window.
final class AnalyzerFeed: ObservableObject {
    @Published fileprivate(set) var frame = AnalyzerFrame.silent
    /// Bumped on every start/stop, so a frame still in flight from a stopped analyzer is dropped.
    fileprivate var generation = 0

    init(frame: AnalyzerFrame = .silent) { self.frame = frame }
}

/// One analyzer at a time: a tap on the target's node, a ~30 fps timer on a background queue that turns the
/// tapped audio into frames, and the feed the views draw. Idle cost is zero: no tap and no timer when off,
/// and no frames published once a stopped source has decayed to silence.
@MainActor
final class FreqAnalyzerController {
    static let framesPerSecond = 30.0

    let feed = AnalyzerFeed()
    private(set) var target: AnalyzerTarget?
    private var node: AVAudioNode?
    private var engine: FreqAnalyzerEngine?
    private var timer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "wave.mocawave.freq-analyzer", qos: .userInitiated)

    /// Taps `node` (bus 0, its own output format). The node must be attached to a running graph.
    func start(_ target: AnalyzerTarget, on node: AVAudioNode) {
        stop()
        guard node.engine != nil else { return }
        let engine = FreqAnalyzerEngine()
        node.installTap(onBus: 0, bufferSize: 2048, format: nil) { buffer, _ in
            engine.ingest(buffer)
        }
        self.node = node
        self.engine = engine
        self.target = target

        let feed = self.feed
        feed.generation += 1
        let generation = feed.generation
        let dt = Float(1 / Self.framesPerSecond)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 1 / Self.framesPerSecond, leeway: .milliseconds(4))
        timer.setEventHandler {
            guard let frame = engine.nextFrame(dt: dt) else { return }
            DispatchQueue.main.async {
                guard feed.generation == generation else { return }
                feed.frame = frame
            }
        }
        timer.resume()
        self.timer = timer
    }

    /// Removes the tap (call before the node is detached) and clears the views.
    func stop() {
        timer?.cancel()
        timer = nil
        if let node, node.engine != nil { node.removeTap(onBus: 0) }
        node = nil
        engine = nil
        target = nil
        feed.generation += 1
        feed.frame = .silent
    }

    /// After a seek: drop the old audio so the views don't show it for a frame.
    func resetInput() { engine?.reset() }
}
