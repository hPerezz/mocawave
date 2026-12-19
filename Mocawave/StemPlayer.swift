import AVFoundation

enum StudioAudition: Equatable {
    case stem(StemKind), midi(StemKind)
}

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

    private var preview: (kind: StemKind, node: AVAudioPlayerNode, file: AVAudioFile)?
    var previewVolume: Float { preview?.node.volume ?? 0 }

    // A single extra decoder follows exactly the same seek and loop boundaries as the stems.
    private var sources: [(AVAudioPlayerNode, AVAudioFile)] {
        var result = nodes.compactMap { kind, node in files[kind].map { (node, $0) } }
        if let preview { result.append((preview.node, preview.file)) }
        return result
    }

    func installPreview(_ kind: StemKind, url: URL) -> Bool {
        guard let engine, let original = files[kind], let f = try? AVAudioFile(forReading: url),
              f.processingFormat.sampleRate == original.processingFormat.sampleRate,
              abs(f.length - original.length) <= 64 else { return false }
        if let preview { preview.node.stop(); engine.detach(preview.node) }
        let node = AVAudioPlayerNode()
        node.volume = 0
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: f.processingFormat)
        preview = (kind, node, f)
        return true
    }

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
        if let preview {
            preview.node.stop()
            engine?.detach(preview.node)
            self.preview = nil
        }
        nodes = [:]
        files = [:]
        engine = nil
    }

    /// Schedule and prime all decoders before issuing any play command.
    func prepare(from seconds: TimeInterval) {
        for (node, file) in sources {
            let rate = file.processingFormat.sampleRate
            // A negative offset places stem frame zero *after* the requested
            // transport position. Keep that delay on the node timeline, just
            // as scheduleLoopSegment and WAV export do for the same offset.
            let requested = AVAudioFramePosition((seconds * rate).rounded()) + AVAudioFramePosition(offsetFrames)
            let start = max(requested, 0)
            node.stop()
            guard start < file.length else { continue }
            let count = AVAudioFrameCount(file.length - start)
            let when = requested < 0 ? AVAudioTime(sampleTime: -requested, atRate: rate) : nil
            node.scheduleSegment(file, startingFrame: start, frameCount: count, at: when)
            node.prepare(withFrameCount: min(count, 4096))
        }
    }

    /// Schedule on the node's own timeline. Convert cumulative boundaries rather
    /// than rounding the period once, so mixed sample rates cannot accumulate drift.
    /// A clipped stem leaves silence, not a shorter loop, even with decoder priming.
    func scheduleLoopSegment(_ frames: Range<Int64>, at elapsed: Int64, sourceRate: Double) {
        for (node, file) in sources {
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
        for (node, _) in sources {
            node.play(at: time)
        }
    }

    func stop() {
        nodes.values.forEach { $0.stop() }
        preview?.node.stop()
    }

    func apply(_ lanes: [StemLane], audible: Bool, audition: StudioAudition? = nil) {
        if let preview {
            preview.node.volume = audible && audition == .midi(preview.kind) ? 1 : 0
        }
        if let audition {
            for (kind, node) in nodes { node.volume = audible && audition == .stem(kind) ? 1 : 0 }
            return
        }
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
