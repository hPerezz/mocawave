import AVFoundation

nonisolated enum StudioLoop {
    static func position(_ frame: Int64, in range: Range<Int64>) -> Int64 {
        guard !range.isEmpty, frame >= range.lowerBound else { return range.lowerBound }
        return range.lowerBound + (frame - range.lowerBound) % (range.upperBound - range.lowerBound)
    }
}

/// Plays the stems of the current track on the player's engine, sample-locked to the main node.
///
/// The main player node keeps running (muted) and stays the transport clock: position, seek, the end of
/// the track and the meters work unchanged. Each stem gets its own player node into the main mixer; all
/// nodes, main included, start on the same host time, so they never drift (same device clock).
@MainActor
final class StemPlayer {
    // No custom cleanup. Avoid the back-deployed isolated deinit trampoline
    // that aborts when a player is released on older macOS runtimes.
    nonisolated deinit {}

    private weak var engine: AVAudioEngine?
    private var nodes: [StemKind: AVAudioPlayerNode] = [:]
    private var files: [StemKind: AVAudioFile] = [:]
    /// Stem frames to skip so they line up with the source as Core Audio plays it (`StemStore.alignment`).
    private(set) var offsetFrames = 0

    var isAttached: Bool { !nodes.isEmpty }

    /// The stem's player node (pre-fader: the analyzer taps it, so a muted stem can still be read).
    func node(for kind: StemKind) -> AVAudioPlayerNode? { nodes[kind] }

    /// Attaches one node per stem. Returns false (and attaches nothing) if a file can't be opened.
    @discardableResult
    func attach(_ set: StemSet, to engine: AVAudioEngine, offsetFrames: Int = 0) -> Bool {
        detach()
        self.offsetFrames = offsetFrames
        var opened: [StemKind: AVAudioFile] = [:]
        for file in set.files {
            guard let f = try? AVAudioFile(forReading: file.url) else { return false }
            opened[file.kind] = f
        }
        for (kind, file) in opened {
            let node = AVAudioPlayerNode()
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: file.processingFormat)
            nodes[kind] = node
        }
        files = opened
        self.engine = engine
        return true
    }

    func detach() {
        for node in nodes.values {
            node.stop()
            engine?.detach(node)
        }
        nodes = [:]
        files = [:]
        engine = nil
    }

    /// Schedule and prime all decoders before issuing any play command.
    func prepare(from seconds: TimeInterval) {
        for (kind, node) in nodes {
            guard let file = files[kind] else { continue }
            let rate = file.processingFormat.sampleRate
            let start = min(max(AVAudioFramePosition(seconds * rate) + AVAudioFramePosition(offsetFrames), 0), file.length)
            let count = AVAudioFrameCount(max(file.length - start, 0))
            node.stop()
            guard count > 0 else { continue }
            node.scheduleSegment(file, startingFrame: start, frameCount: count, at: nil)
            node.prepare(withFrameCount: min(count, 4096))
        }
    }

    /// Schedule on the node's own timeline. Convert cumulative boundaries rather
    /// than rounding the period once, so mixed sample rates cannot accumulate drift.
    /// A clipped stem leaves silence, not a shorter loop, even with decoder priming.
    func scheduleLoopSegment(_ frames: Range<Int64>, at elapsed: Int64, sourceRate: Double) {
        for (kind, node) in nodes {
            guard let file = files[kind] else { continue }
            let rate = file.processingFormat.sampleRate
            func convert(_ frame: Int64) -> Int64 {
                Int64((Double(frame) * rate / sourceRate).rounded())
            }
            let time = convert(elapsed)
            let length = convert(elapsed + frames.upperBound - frames.lowerBound) - time
            let start = convert(frames.lowerBound) + Int64(offsetFrames)
            let lower = max(start, 0)
            let upper = min(start + length, file.length)
            guard upper > lower else { continue }
            let when = AVAudioTime(sampleTime: time + (lower - start), atRate: rate)
            node.scheduleSegment(file, startingFrame: lower, frameCount: AVAudioFrameCount(upper - lower), at: when)
        }
    }

    func start(at time: AVAudioTime) {
        for node in nodes.values {
            node.play(at: time)
        }
    }

    func stop() {
        nodes.values.forEach { $0.stop() }
    }

    func apply(_ lanes: [StemLane], audible: Bool) {
        let anySolo = lanes.contains { $0.isSoloed }
        for lane in lanes {
            nodes[lane.kind]?.volume = audible ? lane.gain(anySolo: anySolo) : 0
        }
    }

    /// A start time a little in the future so every node can be scheduled before it (~2 IO cycles).
    static func sharedStartTime(lead: TimeInterval = 0.05) -> AVAudioTime {
        AVAudioTime(hostTime: mach_absolute_time() + AVAudioTime.hostTime(forSeconds: lead))
    }
}
