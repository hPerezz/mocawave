import AppKit
import AVFoundation
import Combine
import CoreGraphics
import Foundation
import UniformTypeIdentifiers

/// The clock every engine shares with the sound card, in seconds.
nonisolated enum DJDeckClock {
    static var now: Double { AVAudioTime.seconds(forHostTime: mach_absolute_time()) }
}

nonisolated enum PlayerLevel {
    enum Band { case quiet, normal, nearLimit, clip }

    static func band(_ peak: Float) -> Band {
        if peak >= 0 { return .clip }
        if peak >= -3 { return .nearLimit }
        return peak >= -24 ? .normal : .quiet
    }

    static func gain(at position: Double) -> Float {
        let p = Float(min(1, max(0, position)))
        return p * p
    }
}

@MainActor
final class PlayerVolume: ObservableObject {
    static let shared = PlayerVolume()
    @Published var position: Double = UserDefaults.standard.object(forKey: "playerVolumePosition") as? Double ?? 1 {
        didSet { UserDefaults.standard.set(position, forKey: "playerVolumePosition") }
    }
}

@MainActor
final class AudioPlayerViewModel: ObservableObject {

    private typealias PlaybackTelemetry = PlaybackClock.Reading

    @Published private(set) var studioLoop: Range<Double>? = nil
    private var loopFrames: Range<Int64>?
    private var queuedLoopFrames: Int64 = 0
    @Published var isPlaying: Bool = false
    @Published var duration: TimeInterval = 0
    @Published private(set) var waveformPreviewSamples: [Float] = []
    @Published var waveformSamples: [Float] = [] { didSet { scheduleCueDetectionIfReady() } }
    @Published var coloredWaveformData: WaveformAnalyzer.ColoredWaveformData? = nil
    @Published var fileName: String = "No file loaded"
    @Published var errorMessage: String?
    @Published var bpm: Int? { didSet { scheduleCueDetectionIfReady() } }
    @Published var analyzedBPM: Int? { didSet { scheduleCueDetectionIfReady() } }
    @Published var isAnalyzingBPM: Bool = false
    @Published var keyAnalysisResult: KeyAnalyzer.KeyAnalysisResult?
    /// Grid + cues for the open file (nil until detected or loaded from CueStore).
    @Published private(set) var cueAnalysis: CueAnalysis?
    /// True when the cues were just detected (flags animate in); false when they came from the store.
    @Published private(set) var cuesJustDetected = false
    @Published var selectedCueID: UUID?
    /// Style / energy / store labels from the local track-info agent; asked for once the track is playing.
    @Published private(set) var trackInfo: TrackInfoState = .idle
    @Published private(set) var embeddedTitle: String?
    @Published private(set) var embeddedArtist: String?
    private var trackInfoTask: Task<Void, Never>?
    private var trackInfoRequestedURL: URL?
    /// Stems of the open track: cached (instant, offline) or separated on demand by the local agent.
    @Published private(set) var stemsState: StemsState = StemsState.initial
    /// Mixer lanes, in StemKind order. Edits apply to the players immediately.
    @Published var stemLanes: [StemLane] = [] { didSet { if audition != nil || auditioningProposal != nil { endAudition() } else { updateMonitoring() } } }
    var visibleStemLanes: [StemLane] { stemLanes.filter { !$0.isNearlySilent } }
    @Published private(set) var stemsModelName: String?
    /// The drawer can inspect stems while the untouched master continues to play.
    @Published private(set) var isStemMixActive = false
    private let stemPlayer = StemPlayer()
    @Published private(set) var audition: StudioAudition?
    /// nil outside a verified pair, false for the base render (A), true for the proposal (B).
    @Published private(set) var auditioningProposal: Bool?
    @Published private(set) var previewUnavailable = false
    private var previewURL: URL?
    #if MOCA_LIVE_DEV
    @Published private(set) var auditionRouteGeneration: UInt64 = 0

    func invalidateAuditionRoute() {
        auditionRouteGeneration &+= 1
        endAudition()
    }
    #endif

    func auditionPart(_ kind: StemKind, set: MidiSet, midi: Bool) {
        guard isStemMixActive, stemPlayer.node(for: kind) != nil,
              set.manifest.source.path == loadedURL?.path else { return }
        let next: StudioAudition = midi ? .midi(kind) : .stem(kind)
        if audition == next { endAudition(); return }
        var resumeFrame: Int64?
        if midi {
            guard let url = set.previewURL(for: kind) else { previewUnavailable = true; return }
            if url != previewURL {
                // Graph changes can invalidate the main node clock. Read it before attaching.
                if isPlaying { resumeFrame = currentFramePosition() }
                guard stemPlayer.installPreview(kind, url: url) else { previewUnavailable = true; return }
                previewURL = url
            }
        }
        previewUnavailable = false
        auditioningProposal = nil
        audition = next
        if let resumeFrame, let audioFile {
            seek(to: Double(resumeFrame) / audioFile.processingFormat.sampleRate)
        } else {
            updateMonitoring()
        }
    }

    func auditionPair(_ kind: StemKind, set: MidiSet, pair: MidiPreviewPair, proposed: Bool) {
        guard isStemMixActive, stemPlayer.node(for: kind) != nil,
              set.manifest.source.path == loadedURL?.path else { return }
        var resumeFrame: Int64?
        if !stemPlayer.hasPreviewPair(kind, pair: pair) {
            if isPlaying { resumeFrame = currentFramePosition() }
            guard stemPlayer.installPreviewPair(kind, pair: pair) else {
                endAudition()
                previewUnavailable = true
                return
            }
        }
        previewUnavailable = false
        audition = nil
        auditioningProposal = proposed
        if let resumeFrame, let audioFile {
            seek(to: Double(resumeFrame) / audioFile.processingFormat.sampleRate)
        } else {
            updateMonitoring()
        }
    }

    func endAudition() {
        previewUnavailable = false
        audition = nil
        auditioningProposal = nil
        updateMonitoring()
    }
    private var currentStemSet: StemSet?
    /// "Start engine" (labels + stems agent), shared by the stems drawer and the labels footer.
    @Published private(set) var engineStart: EngineStartState = .idle
    private var engineTask: Task<Void, Never>?
    private var engineAutoStartURL: URL?
    @Published private(set) var studioStemsPhase: String?
    private var stemsTask: Task<Void, Never>?
    /// MIDI from the stems (drums + bass), made by the local midi agent (dev builds).
    @Published private(set) var studioGuide: MidiSet?
    @Published private(set) var midiRoute: String?
    @Published private(set) var studioFallback = false
    @Published private(set) var midiState: MidiState = FeatureFlags.trackInfo ? .idle : .unavailable
    @Published private(set) var studioMidiPhase: String?
    private var midiTask: Task<Void, Never>?
    private var midiStateBeforePreparation: MidiState?
    private var midiRouteBeforePreparation: String?
    /// Live spectrum + stereo field (Modules/FreqAnalyzer): what is analyzed (several stems overlay), empty = off.
    @Published private(set) var analyzerTargets: [AnalyzerTarget] = []
    private let freqAnalyzer = FreqAnalyzerController()
    /// The analyzer's frames (observed by the analyzer views only, never by the whole window).
    var analyzerFeed: AnalyzerFeed { freqAnalyzer.feed }
    /// True for `dropMomentDuration` after the playhead crosses a confident drop: the mascot's "CO2" moment.
    @Published private(set) var isDropMoment = false
    static let dropMomentDuration: TimeInterval = 2.5   // about one CO2 burst
    /// Fires on every drop crossing. Hook for driving a real CO2 rig later (OSC/MIDI); nothing listens yet.
    let dropEvents = PassthroughSubject<Cue, Never>()
    private var dropMomentTask: Task<Void, Never>?
    @Published var isAnalyzingKey: Bool = false
    @Published var spectrogramImage: CGImage? = nil
    @Published var isAnalyzingSpectrogram: Bool = false
    @Published var showSpectrogram: Bool = false
    @Published var isAnalyzingColoredWaveform: Bool = false
    @Published var audioQuality: WaveformAnalyzer.AudioQualityResult? = nil
    @Published var isAnalyzingQuality: Bool = false
    @Published var debugLog: [String] = []
    /// The time and the levels. Views that show them follow it inside `Ticking`: this model does not announce them.
    let clock = PlaybackClock()
    private var playbackTelemetry: PlaybackTelemetry { clock.reading }

    private let supportedExtensions: Set<String> = ["mp3", "wav", "aac", "m4a", "flac", "aif", "aiff"]
    private let faceAttackAlpha: Double = 0.30
    private let faceReleaseAlpha: Double = 0.12
    private let playbackLoopIntervalNanoseconds: UInt64 = 50_000_000
    private let debugLogFlushDelayNanoseconds: UInt64 = 250_000_000
    private var volumeSubscription: AnyCancellable?
    private var heardCues: AnyCancellable?
    private var audioEngine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    /// Key shift for the whole mix (track and stems): mixer → time-pitch → output. Bypassed at unity speed and zero transposition.
    private var pitchUnit: AVAudioUnitTimePitch?
    /// Playback transposition in semitones (−12…+12); tempo is unchanged. Back to 0 when another file opens.
    @Published private(set) var pitchSemitones = 0
    static let pitchRange = -12...12
    @Published private(set) var playbackRate: Float = 1

    func setPlaybackRate(_ rate: Float) {
        guard rate.isFinite else { return }
        playbackRate = min(2, max(0.5, rate))
        deckLead = nil
        applyPitch()
    }

    private func applyPitch() {
        pitchUnit?.rate = playbackRate
        pitchUnit?.pitch = Float(pitchSemitones * 100) + deckCents          // cents
        pitchUnit?.bypass = playbackRate == 1 && pitchSemitones == 0 && !deckHoldsKey
    }

    // MARK: Auto Mix

    /// Set before opening a track that a mix will bring in: only that one can change speed with its beat.
    var opensAsDeck = false
    /// Low end and speed of this track in a mix. Neutral, and out of the way, everywhere else.
    private var deckLow: AVAudioUnitEQ?
    private var deckSpeed: AVAudioUnitVarispeed?
    private var deckLevel: Float = 1
    /// Undoes what the change of speed does to the key.
    private var deckCents: Float = 0
    private var deckHoldsKey = false
    /// The speed unit holds the sound back by 47 samples.
    private static let deckDelay = 47.0 / 44_100

    /// Changes every time playback starts, stops or moves.
    var playCount: UInt64 { playGeneration }
    /// Seconds of the file per second of the room.
    var deckRate: Double { Double(playbackRate) * Double(deckSpeed?.rate ?? 1) }

    func setDeck(_ side: DJHandover.Side) {
        deckLevel = side.level
        applyVolume()
        guard let deckLow, side.low != 0 || !deckLow.bypass else { return }
        deckLow.bands[0].gain = side.low
        deckLow.bypass = false
    }

    func setDeckSpeed(_ speed: Double) {
        guard let deckSpeed, speed.isFinite, speed > 0.5, speed < 2, Float(speed) != deckSpeed.rate else { return }
        deckLead = nil
        deckSpeed.rate = Float(speed)
        // Once on, the key unit stays on: switching it off in the middle of a song would be heard.
        if abs(speed - 1) > 0.003 { deckHoldsKey = true }
        deckCents = deckHoldsKey ? Float(-1200 * log2(speed)) : 0
        applyPitch()
    }

    /// How far the player's own clock runs ahead of the sound card's, at the speed it has now. The key unit takes its
    /// sound in blocks, so one reading can be ten milliseconds behind: the furthest of several is the true one.
    private var deckLead: Double?

    @discardableResult
    func readDeckClock() -> Double? {
        guard let render = playerNode?.lastRenderTime, render.isHostTimeValid, render.isSampleTimeValid else { return nil }
        let lead = Double(render.sampleTime) / render.sampleRate - AVAudioTime.seconds(forHostTime: render.hostTime) * deckRate
        deckLead = deckHoldsKey ? max(lead, deckLead ?? lead) : lead
        return deckLead
    }

    /// The second of the file that sounds at a moment of the sound card's clock. Nothing while stopped or looping.
    func deckTime(at clock: Double) -> Double? {
        guard isPlaying, loopFrames == nil, let audioFile, let playerNode, let lead = readDeckClock(), let render = playerNode.lastRenderTime,
              let time = playerNode.playerTime(forNodeTime: render) else { return nil }
        let began = Double(render.sampleTime - time.sampleTime) / time.sampleRate
        let heard = clock - (deckSpeed == nil ? 0 : Self.deckDelay)
        return Double(startingFramePosition) / audioFile.processingFormat.sampleRate + lead + heard * deckRate - began
    }

    /// Starts at an exact moment of the sound card's clock.
    func play(atClock clock: Double) {
        guard let playerNode, let lead = readDeckClock(), let rate = playerNode.lastRenderTime?.sampleRate else { return }
        // Counted in the player's own samples, which pass faster or slower by the speed. A host time would ignore that.
        play(at: AVAudioTime(sampleTime: AVAudioFramePosition(((lead + (clock - Self.deckDelay) * deckRate) * rate).rounded()), atRate: rate))
    }

    private func applyVolume() {
        audioEngine?.mainMixerNode.outputVolume = PlayerLevel.gain(at: PlayerVolume.shared.position) * deckLevel
    }

    /// The analyzed key, transposed for the top bar and Key popover.
    var trackCamelot: TrackCamelot { TrackCamelot(keyAnalysisResult).transposed(semitones: pitchSemitones) }

    @Published private var manualRoot: CamelotKey?
    @Published private var manualMajor: Bool?
    private var rootKey: CamelotKey? {
        if let manualRoot { return manualRoot }
        let result = TrackCamelot(keyAnalysisResult)
        return result.isUncertain ? nil : result.primary
    }
    var selectedMajor: Bool { manualMajor ?? rootKey?.isMajor ?? false }
    var keyAdjusted: Bool { manualRoot != nil || manualMajor != nil || pitchSemitones != 0 }
    var selectedKey: CamelotKey? {
        guard let base = rootKey else { return nil }
        let note = base.transposed(semitones: pitchSemitones)
        return CamelotKey(CamelotKey.camelotByPitchClass[note.pitchIndex][selectedMajor ? 1 : 0])
    }

    func selectMode(major: Bool) {
        manualMajor = major == rootKey?.isMajor ? nil : major
    }

    func selectTonic(_ index: Int) {
        guard CamelotKey.pitchClasses.indices.contains(index) else { return }
        guard let base = rootKey else {
            // Without a reliable detection the first selection anchors the current pitch.
            manualRoot = CamelotKey(CamelotKey.camelotByPitchClass[index][selectedMajor ? 1 : 0])?
                .transposed(semitones: -pitchSemitones)
            return
        }
        let candidates = Self.pitchRange.filter { base.transposed(semitones: $0).pitchIndex == index }
        if let nearest = candidates.min(by: { abs($0 - pitchSemitones) < abs($1 - pitchSemitones) }) {
            setPitch(nearest)
        }
    }

    #if MOCA_LIVE_DEV
    func restorePreviewKey(_ key: CamelotKey, pitch: Int) {
        manualRoot = key.transposed(semitones: -pitch)
        manualMajor = nil
    }
    #endif

    func resetKey() {
        manualRoot = nil
        manualMajor = nil
        setPitch(0)
    }

    func transpose(by delta: Int) { setPitch(pitchSemitones + delta) }

    func setPitch(_ semitones: Int) {
        let clamped = min(max(semitones, Self.pitchRange.lowerBound), Self.pitchRange.upperBound)
        pitchSemitones = clamped
        applyPitch()
    }

    /// Extra delay the key shift adds before the speakers (0 when bypassed).
    private var pitchLatency: TimeInterval {
        guard let unit = pitchUnit, !unit.bypass else { return 0 }
        return unit.auAudioUnit.latency
    }
    private var audioFile: AVAudioFile?
    private var startingFramePosition: AVAudioFramePosition = 0
    private var lufsMeter: LUFSMeter?
    private var lowEndListener: LowEndListener?
    /// Drops already celebrated in this pass (cleared for drops after a backward seek).
    private var firedDrops: Set<UUID> = []
    private var waveformGeneration: UInt64 = 0
    private var analysisTask: Task<Void, Never>?
    private var bpmAnalysisTask: Task<Void, Never>?
    private var keyAnalysisTask: Task<Void, Never>?
    private var spectrogramTask: Task<Void, Never>?
    private var coloredWaveformTask: Task<Void, Never>?
    private var qualityAnalysisTask: Task<Void, Never>?
    private var cueTask: Task<Void, Never>?
    private var cueRequestedURL: URL?
    private var playbackTask: Task<Void, Never>?
    private var isScrubbing: Bool = false
    private var currentURL: URL?
    /// The open file as the user knows it (nil for an empty tab). For files played from a decoded copy
    /// (Opus .m4a), this is the original, while `currentURL` is the copy.
    var loadedURL: URL? { sourceURL ?? currentURL }
    /// Original file when `currentURL` is a decoded copy (see AudioDecoding).
    private var sourceURL: URL?
    /// One-time decode of a file AVAudioFile can't read (shown instead of the waveform).
    @Published private(set) var isPreparingAudio = false
    private var prepareTask: Task<Void, Never>?

    /// What the local agents should read: the original file, never the decoded copy in our container.
    private func agentURL(_ url: URL) -> URL { url == currentURL ? (sourceURL ?? url) : url }

    #if MOCA_SNAPSHOT
    /// Headless renders only: pretend a file is open/playing without touching audio.
    func snapshotPretend(url: URL, playing: Bool = false, stems: StemsState? = nil) {
        currentURL = url
        fileName = url.lastPathComponent
        duration = 300
        isPlaying = playing
        if let stems { stemsState = stems }
    }
    #endif
    // Keep App Sandbox access alive for the currently loaded file.
    private var securityScopedURL: URL?
    private var isAccessingSecurityScopedURL = false
    private var pendingDebugLogEntries: [String] = []
    private var debugLogFlushTask: Task<Void, Never>?
    private let preferences: UserDefaults
    private let waveformAnalysisCoordinator: any WaveformAnalysisScheduling
    /// Incremented on every play() call; completion handlers compare against this
    /// to detect stale callbacks from previous scheduleSegment calls.
    private var playGeneration: UInt64 = 0

    init(
        userDefaults: UserDefaults = .standard,
        waveformAnalysisCoordinator: (any WaveformAnalysisScheduling)? = nil
    ) {
        self.preferences = userDefaults
        self.waveformAnalysisCoordinator = waveformAnalysisCoordinator ?? WaveformAnalysisCoordinator.shared
    }

    #if DEBUG
    /// Construct a paused transport over a real audio file without preparing the audio graph or analysis.
    convenience init(transportTestFile url: URL) throws {
        self.init()
        let file = try AVAudioFile(forReading: url)
        audioFile = file
        currentURL = url
        fileName = url.lastPathComponent
        duration = Double(file.length) / file.processingFormat.sampleRate
    }
    var transportTestLoopFrames: Range<Int64>? { loopFrames }
    var transportTestStartingFrame: Int64 { startingFramePosition }
    #endif

    /// Only the plain wave does without the three bands.
    var prefersColoredWaveform: Bool { preferences.string(forKey: WaveLook.key) != WaveLook.plain.rawValue }

    var analyzedKey: String? {
        keyAnalysisResult?.key
    }

    var analyzedCamelot: String? {
        keyAnalysisResult?.camelot
    }

    var currentTime: TimeInterval {
        playbackTelemetry.currentTime
    }

    var realtimeLUFS: Float? {
        playbackTelemetry.realtimeLUFS
    }

    var realtimeAmplitudeDB: Float? {
        playbackTelemetry.realtimeAmplitudeDB
    }

    var faceExpression: Double {
        playbackTelemetry.faceExpression
    }

    var progress: Double {
        guard duration > 0 else { return 0 }
        return min(max(currentTime / duration, 0), 1)
    }

    private func updatePlaybackTelemetry(_ mutation: (inout PlaybackTelemetry) -> Void) {
        var nextTelemetry = playbackTelemetry
        mutation(&nextTelemetry)
        clock.set(nextTelemetry)
    }

    private func resetPlaybackTelemetry() {
        updatePlaybackTelemetry { telemetry in
            telemetry = PlaybackTelemetry()
        }
    }

    private func clearRealtimePlaybackMetrics(resetFace: Bool = false) {
        updatePlaybackTelemetry { telemetry in
            telemetry.realtimeLUFS = nil
            telemetry.realtimeAmplitudeDB = nil
            if resetFace {
                telemetry.faceExpression = 0
            }
        }
    }

    private func updateFaceExpression(for telemetry: inout PlaybackTelemetry) {
        guard waveformSamples.count > 1, duration > 0 else { return }

        let progress = min(max(telemetry.currentTime / duration, 0), 1)
        let scaledIndex = progress * Double(waveformSamples.count - 1)
        let lowerIndex = min(max(Int(scaledIndex.rounded(.down)), 0), waveformSamples.count - 1)
        let upperIndex = min(lowerIndex + 1, waveformSamples.count - 1)
        let fraction = Float(scaledIndex - Double(lowerIndex))
        let lowerValue = waveformSamples[lowerIndex]
        let upperValue = waveformSamples[upperIndex]
        let interpolatedValue = lowerValue + (upperValue - lowerValue) * fraction
        let targetExpression = Double(min(max(interpolatedValue, 0), 1)) * 2 - 1
        let alpha = targetExpression > telemetry.faceExpression ? faceAttackAlpha : faceReleaseAlpha
        telemetry.faceExpression += (targetExpression - telemetry.faceExpression) * alpha
    }

    var formattedCurrentTime: String {
        Self.formatTime(currentTime)
    }

    var formattedDuration: String {
        Self.formatTime(duration)
    }

    /// Opens a file. Files AVAudioFile can't read (Opus in .m4a) are decoded once in the background and
    /// played from that copy.
    @discardableResult
    func open(url: URL, autoplay: Bool = true) -> Bool {
        prepareTask?.cancel()
        isPreparingAudio = false
        guard isSupported(url: url) else {
            errorMessage = "Unsupported file type."
            return false
        }
        switch AudioDecoding.status(of: url) {
        case .native:
            sourceURL = nil
            return openPlayable(url: url, autoplay: autoplay)
        case .cached(let copy):
            return openDecodedCopy(copy, of: url, autoplay: autoplay)
        case .needsDecoding(let dest):
            stopAndReset()
            sourceURL = url
            fileName = url.lastPathComponent
            isPreparingAudio = true
            addDebugLog("Decoding \(url.lastPathComponent) (not readable by Core Audio directly)")
            prepareTask = Task { [weak self] in
                do {
                    try await AudioDecoding.decode(url, to: dest)
                    guard let self, !Task.isCancelled, self.sourceURL == url else { return }
                    self.isPreparingAudio = false
                    self.openDecodedCopy(dest, of: url, autoplay: autoplay)
                } catch {
                    guard let self, !Task.isCancelled, self.sourceURL == url else { return }
                    self.isPreparingAudio = false
                    self.errorMessage = error.localizedDescription
                }
            }
            return true
        }
    }

    @discardableResult
    private func openDecodedCopy(_ copy: URL, of original: URL, autoplay: Bool) -> Bool {
        let ok = openPlayable(url: copy, autoplay: autoplay)
        sourceURL = original
        fileName = original.lastPathComponent
        return ok
    }

    @discardableResult
    private func openPlayable(url: URL, autoplay: Bool) -> Bool {
        errorMessage = nil

        let previousURL = currentURL
        let startedAccessingSecurityScopedResource = url.startAccessingSecurityScopedResource()
        stopPlayback()
        stopEngine()
        analysisTask?.cancel()
        waveformGeneration &+= 1
        waveformPreviewSamples = []
        bpmAnalysisTask?.cancel()
        keyAnalysisTask?.cancel()
        spectrogramTask?.cancel()
        coloredWaveformTask?.cancel()
        qualityAnalysisTask?.cancel()
        if previousURL != url {
            cancelWaveformFamily(for: previousURL)
        }
        resetCues()
        resetTrackInfo()
        resetStems()
        waveformSamples = []
        coloredWaveformData = nil
        spectrogramImage = nil
        isAnalyzingSpectrogram = false
        isAnalyzingColoredWaveform = false
        bpm = nil
        analyzedBPM = nil
        isAnalyzingBPM = false
        keyAnalysisResult = nil
        isAnalyzingKey = false
        audioQuality = nil
        isAnalyzingQuality = false
        resetPlaybackTelemetry()
        fileName = url.lastPathComponent
        currentURL = url

        embeddedTitle = nil
        embeddedArtist = nil
        extractBPM(from: url)

        do {
            let file = try AVAudioFile(forReading: url)
            audioFile = file
            duration = Double(file.length) / file.processingFormat.sampleRate
            startingFramePosition = 0

            let engine = AVAudioEngine()
            let node = AVAudioPlayerNode()
            engine.attach(node)
            // What a mix does to this track sits right after it, so its stems and meters stay as they are.
            deckLevel = 1; deckCents = 0; deckHoldsKey = false; deckLead = nil
            let low = AVAudioUnitEQ(numberOfBands: 1)
            low.bands[0].filterType = .lowShelf
            low.bands[0].frequency = 200
            low.bands[0].gain = 0
            low.bands[0].bypass = false
            low.bypass = true
            engine.attach(low)
            engine.connect(node, to: low, format: file.processingFormat)
            deckLow = low
            if opensAsDeck {
                let speed = AVAudioUnitVarispeed()
                engine.attach(speed)
                engine.connect(low, to: speed, format: file.processingFormat)
                engine.connect(speed, to: engine.mainMixerNode, format: file.processingFormat)
                deckSpeed = speed
                opensAsDeck = false
            } else {
                engine.connect(low, to: engine.mainMixerNode, format: file.processingFormat)
                deckSpeed = nil
            }
            // Key shift on the whole mix, so the stems (also into the main mixer) follow it.
            let pitch = AVAudioUnitTimePitch()
            engine.attach(pitch)
            let mixFormat = engine.mainMixerNode.outputFormat(forBus: 0)
            engine.disconnectNodeOutput(engine.mainMixerNode)
            engine.connect(engine.mainMixerNode, to: pitch, format: mixFormat)
            engine.connect(pitch, to: engine.outputNode, format: mixFormat)
            pitchUnit = pitch
            setPlaybackRate(1)
            resetKey()

            volumeSubscription = PlayerVolume.shared.$position.sink { [weak self, weak engine] position in
                engine?.mainMixerNode.outputVolume = PlayerLevel.gain(at: position) * (self?.deckLevel ?? 1)
            }
            try engine.start()
            audioEngine = engine
            playerNode = node
            replaceSecurityScopedResource(with: url, startedAccessing: startedAccessingSecurityScopedResource)
            configureRealtimeMetersIfNeeded()
        } catch {
            if startedAccessingSecurityScopedResource {
                url.stopAccessingSecurityScopedResource()
            }
            releaseSecurityScopedResource()
            let diagnostic = diagnosticDescription(for: error)
            addDebugLog("File open error: \(diagnostic)")
            errorMessage = "Failed to open audio file: \(diagnostic)"
            audioFile = nil
            audioEngine = nil
            playerNode = nil
            pitchUnit = nil
            lufsMeter = nil
            duration = 0
            currentURL = nil
            resetPlaybackTelemetry()
            return false
        }

        // Analysis first: if the output device isn't running, AVAudioPlayerNode.play() raises an ObjC
        // exception ("player did not see an IO cycle") that skips the rest of open().
        loadOrAnalyze(url: url)
        loadCachedStems(for: url)
        if autoplay { play() }
        if showSpectrogram {
            analyzeAndRenderSpectrogram(for: url)
        }
        return true
    }

    func togglePlay() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    @discardableResult
    func setStudioLoop(_ range: Range<Double>?) -> Range<Double>? {
        guard let audioFile else { return nil }
        let rate = audioFile.processingFormat.sampleRate
        guard let range else {
            guard loopFrames != nil else { return nil }
            // Read the wrapped playhead before dropping the old mapping.
            let frame = isPlaying ? currentFramePosition() : startingFramePosition
            loopFrames = nil
            studioLoop = nil
            seek(to: Double(frame) / rate)
            return nil
        }
        guard range.lowerBound.isFinite, range.upperBound.isFinite else { return nil }
        let first = Int64((min(duration, max(0, range.lowerBound)) * rate).rounded())
        let end = Int64((min(duration, max(0, range.upperBound)) * rate).rounded())
        guard end > first else { return nil }
        loopFrames = first..<end
        studioLoop = (Double(first) / rate)..<(Double(end) / rate)
        seek(to: Double(first) / rate)
        return studioLoop
    }

    /// The main decoder drives replenishment for every stem. Keep several
    /// iterations queued so UI refresh and decoder latency do not set the seam.
    private func enqueueLoopSegment(generation: UInt64) {
        guard generation == playGeneration, let loopFrames, let audioFile, let playerNode else { return }
        let start = queuedLoopFrames == 0 ? startingFramePosition : loopFrames.lowerBound
        let count = loopFrames.upperBound - start
        if isStemMixActive, stemPlayer.isAttached {
            stemPlayer.scheduleLoopSegment(start..<loopFrames.upperBound, at: queuedLoopFrames,
                                           sourceRate: audioFile.processingFormat.sampleRate)
        }
        queuedLoopFrames += count
        let refill: @MainActor @Sendable () -> Void = { [weak self] in
            self?.enqueueLoopSegment(generation: generation)
        }
        playerNode.scheduleSegment(audioFile, startingFrame: start, frameCount: AVAudioFrameCount(count),
                                   at: nil, completionCallbackType: .dataConsumed) { _ in
            Task { @MainActor in refill() }
        }
    }

    func play() { play(at: nil) }

    private func play(at clock: AVAudioTime?) {
        guard let playerNode, let audioFile, let audioEngine else { return }
        if !audioEngine.isRunning {
            do { try audioEngine.start() } catch { return }
        }

        playGeneration &+= 1
        let expectedGeneration = playGeneration
        let startFrame = startingFramePosition
        let totalFrames = AVAudioFrameCount(audioFile.length - startFrame)
        guard totalFrames > 0 else { return }

        if loopFrames != nil {
            stemPlayer.stop()
            queuedLoopFrames = 0
            for _ in 0..<8 { enqueueLoopSegment(generation: expectedGeneration) }
        } else {
            let handlePlaybackCompletion: @MainActor @Sendable () -> Void = { [weak self] in
                self?.handlePlaybackCompletion(generation: expectedGeneration)
            }
            // Read to the end is not heard to the end: the last second is still on its way out.
            playerNode.scheduleSegment(audioFile, startingFrame: startFrame, frameCount: totalFrames, at: nil,
                                       completionCallbackType: .dataPlayedBack) { _ in
                Task { @MainActor in handlePlaybackCompletion() }
            }
        }
        if clock == nil, isStemMixActive, stemPlayer.isAttached {
            // Resolve every file seek before starting the shared clock.
            if loopFrames == nil {
                stemPlayer.prepare(from: Double(startFrame) / audioFile.processingFormat.sampleRate)
            }
            updateMonitoring()
            let start = StemPlayer.sharedStartTime()
            stemPlayer.start(at: start)
            playerNode.play(at: start)
        } else {
            playerNode.volume = 1
            if let clock {
                playerNode.prepare(withFrameCount: 8192)
                playerNode.play(at: clock)
            } else { playerNode.play() }
        }
        isPlaying = true
        startPlaybackLoop()
    }

    func pause() {
        guard let playerNode else { return }
        playGeneration &+= 1  // invalidate any pending completion
        startingFramePosition = currentFramePosition()
        playerNode.stop()
        stemPlayer.stop()
        isPlaying = false
        stopPlaybackLoop()
        clearRealtimePlaybackMetrics()
    }

    func seek(to seconds: TimeInterval) {
        guard audioFile != nil else { return }
        let clamped = min(max(seconds, 0), duration)
        let sampleRate = audioFile!.processingFormat.sampleRate
        let targetFrame = AVAudioFramePosition((clamped * sampleRate).rounded())
        if let loopFrames, !loopFrames.contains(targetFrame) {
            self.loopFrames = nil
            studioLoop = nil
        }
        let wasPlaying = isPlaying

        if wasPlaying {
            playGeneration &+= 1  // invalidate any pending completion
            playerNode?.stop()
            stemPlayer.stop()
            stopPlaybackLoop()
        }

        startingFramePosition = targetFrame
        lufsMeter?.reset()
        lowEndListener?.reset()
        freqAnalyzer.resetInput()
        firedDrops = firedDrops.filter { id in cues.first { $0.id == id }.map { $0.time < clamped } ?? false }
        updatePlaybackTelemetry { telemetry in
            telemetry.currentTime = clamped
            telemetry.realtimeLUFS = nil
            telemetry.realtimeAmplitudeDB = nil
            updateFaceExpression(for: &telemetry)
        }

        if wasPlaying {
            play()
        }
    }

    func seekToFraction(_ fraction: Double) {
        let clamped = min(max(fraction, 0), 1)
        seek(to: clamped * duration)
    }

    func setScrubbing(_ scrubbing: Bool) {
        isScrubbing = scrubbing
    }

    func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            return false
        }

        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { [weak self] item, _ in
            guard let self else { return }
            let url: URL?
            if let data = item as? Data {
                url = URL(dataRepresentation: data, relativeTo: nil)
            } else if let itemURL = item as? URL {
                url = itemURL
            } else {
                url = nil
            }

            if let url {
                Task { @MainActor in
                    self.open(url: url)
                }
            }
        }

        return true
    }

    deinit {
        if let currentURL {
            let waveformAnalysisCoordinator = waveformAnalysisCoordinator
            Task {
                await waveformAnalysisCoordinator.cancelAll(for: currentURL)
            }
        }
        analysisTask?.cancel()
        bpmAnalysisTask?.cancel()
        keyAnalysisTask?.cancel()
        spectrogramTask?.cancel()
        coloredWaveformTask?.cancel()
        qualityAnalysisTask?.cancel()
        playbackTask?.cancel()
        debugLogFlushTask?.cancel()
    }

    private func handlePlaybackCompletion(generation: UInt64) {
        guard generation == playGeneration else { return }
        isPlaying = false
        stopPlaybackLoop()
        startingFramePosition = 0
        updatePlaybackTelemetry { telemetry in
            telemetry.currentTime = duration
            telemetry.realtimeLUFS = nil
            telemetry.realtimeAmplitudeDB = nil
        }
    }

    private func currentFramePosition() -> AVAudioFramePosition {
        guard let playerNode, let nodeTime = playerNode.lastRenderTime,
              let playerTime = playerNode.playerTime(forNodeTime: nodeTime) else {
            return startingFramePosition
        }
        let frame = startingFramePosition + max(playerTime.sampleTime, 0)
        return loopFrames.map { StudioLoop.position(frame, in: $0) } ?? frame
    }

    private func extractBPM(from url: URL) {
        let asset = AVURLAsset(url: url)
        let capturedURL = url
        Task {
            let metadata = try? await asset.load(.metadata)
            guard let metadata else { return }

            // Local tags are available even when the studio agent is offline.
            for item in metadata where item.commonKey == .commonKeyTitle || item.commonKey == .commonKeyArtist {
                guard let text = try? await item.load(.stringValue)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !text.isEmpty else { continue }
                guard self.currentURL == capturedURL else { return }
                if item.commonKey == .commonKeyTitle { self.embeddedTitle = text }
                else { self.embeddedArtist = text }
            }
            for item in metadata {
                if let key = item.commonKey?.rawValue, key == "tempo" {
                    if let value = try? await item.load(.value) as? NSNumber {
                        guard self.currentURL == capturedURL else { return }
                        self.bpm = value.intValue
                        return
                    }
                }
                if let identifier = item.identifier {
                    if identifier == .id3MetadataBeatsPerMinute ||
                       identifier == .iTunesMetadataBeatsPerMin {
                        if let value = try? await item.load(.value) {
                            if let number = value as? NSNumber {
                                guard self.currentURL == capturedURL else { return }
                                self.bpm = number.intValue
                                return
                            } else if let string = value as? String, let parsed = Int(string) {
                                guard self.currentURL == capturedURL else { return }
                                self.bpm = parsed
                                return
                            }
                        }
                    }
                }
            }
        }
    }

    func addDebugLog(_ message: String) {
        let timestamp = Date().formatted(date: .omitted, time: .standard)
        pendingDebugLogEntries.append("[\(timestamp)] \(message)")
        scheduleDebugLogFlushIfNeeded()
    }

    func debugLogSnapshot() -> [String] {
        debugLog + pendingDebugLogEntries
    }

    func clearDebugLog() {
        debugLogFlushTask?.cancel()
        debugLogFlushTask = nil
        pendingDebugLogEntries.removeAll()
        debugLog.removeAll()
    }

    private func diagnosticDescription(for error: Error) -> String {
        if let localizedError = error as? LocalizedError,
           let description = localizedError.errorDescription,
           !description.isEmpty {
            return description
        }

        let nsError = error as NSError
        var components = ["[\(nsError.domain) \(nsError.code)] \(nsError.localizedDescription)"]

        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError {
            components.append("underlying=[\(underlying.domain) \(underlying.code)] \(underlying.localizedDescription)")
        }
        if let failureReason = nsError.userInfo[NSLocalizedFailureReasonErrorKey] as? String,
           !failureReason.isEmpty {
            components.append("reason=\(failureReason)")
        }
        if let filePath = nsError.userInfo[NSFilePathErrorKey] as? String,
           !filePath.isEmpty {
            components.append("path=\(filePath)")
        }

        return components.joined(separator: " | ")
    }

    private func cancelWaveformFamily(for url: URL?) {
        guard let url else { return }
        let waveformAnalysisCoordinator = waveformAnalysisCoordinator
        Task {
            await waveformAnalysisCoordinator.cancelAll(for: url)
        }
    }

    private func cancelColoredWaveformAnalysis(for url: URL?) {
        guard let url else { return }
        let waveformAnalysisCoordinator = waveformAnalysisCoordinator
        Task {
            await waveformAnalysisCoordinator.cancelColoredWaveform(for: url)
        }
    }

    private func cancelSpectrogramAnalysis(for url: URL?) {
        guard let url else { return }
        let waveformAnalysisCoordinator = waveformAnalysisCoordinator
        Task {
            await waveformAnalysisCoordinator.cancelSpectrogram(for: url)
        }
    }

    private func cancelQualityAnalysis(for url: URL?) {
        guard let url else { return }
        let waveformAnalysisCoordinator = waveformAnalysisCoordinator
        Task {
            await waveformAnalysisCoordinator.cancelQuality(for: url)
        }
    }

    private func scheduleDebugLogFlushIfNeeded() {
        guard debugLogFlushTask == nil else { return }
        debugLogFlushTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: self.debugLogFlushDelayNanoseconds)
            guard !Task.isCancelled else { return }
            self.flushPendingDebugLogs()
        }
    }

    private func flushPendingDebugLogs() {
        debugLogFlushTask = nil
        guard !pendingDebugLogEntries.isEmpty else { return }
        debugLog.append(contentsOf: pendingDebugLogEntries)
        if debugLog.count > 50 {
            debugLog.removeFirst(debugLog.count - 50)
        }
        pendingDebugLogEntries.removeAll()
    }

    private func cachedKeyLogLine(for result: KeyAnalyzer.KeyAnalysisResult) -> String {
        if result.isResolved {
            return "Loaded cached key: \(result.key ?? "--") (\(result.camelot ?? "--")) conf=\(String(format: "%.2f", result.confidence))"
        }
        return "Loaded cached key: UNCERTAIN reason=\(result.uncertaintyReason?.rawValue ?? "unknown") conf=\(String(format: "%.2f", result.confidence))"
    }

    private func keyCompletionLogLine(for result: KeyAnalyzer.KeyAnalysisResult) -> String {
        if result.isResolved {
            let runnerUp = result.runnerUpKey ?? "--"
            return "Key analysis complete: \(result.key ?? "--") (\(result.camelot ?? "--")) conf=\(String(format: "%.2f", result.confidence)) runnerUp=\(runnerUp)"
        }
        let runnerUp = result.runnerUpKey ?? "--"
        let reason = result.uncertaintyReason?.rawValue ?? "unknown"
        return "Key analysis complete: UNCERTAIN reason=\(reason) conf=\(String(format: "%.2f", result.confidence)) runnerUp=\(runnerUp)"
    }

    /// The player shows this track, or shows it in another way.
    func prepareColoredWaveform() {
        // Until the plain wave is there, the measuring starts on its own right after it.
        if !waveformSamples.isEmpty, let url = currentURL { prepareColoredWaveformIfNeeded(for: url) }
    }

    func toggleSpectrogram() {
        showSpectrogram.toggle()
        if showSpectrogram, spectrogramImage == nil, !isAnalyzingSpectrogram, let url = currentURL {
            analyzeAndRenderSpectrogram(for: url)
        } else if !showSpectrogram {
            spectrogramTask?.cancel()
            isAnalyzingSpectrogram = false
            cancelSpectrogramAnalysis(for: currentURL)
        }
    }

    private func analyzeAndRenderSpectrogram(for url: URL) {
        let capturedURL = url
        spectrogramTask?.cancel()
        isAnalyzingSpectrogram = true
        addDebugLog("Spectrogram analysis started for: \(url.lastPathComponent)")
        spectrogramTask = Task { [weak self] in
            defer {
                self?.isAnalyzingSpectrogram = false
                self?.spectrogramTask = nil
            }
            guard let self else { return }
            do {
                let data = try await self.waveformAnalysisCoordinator.spectrogram(
                    url: url,
                    targetColumns: 2000,
                    freqBins: 128
                )
                guard !Task.isCancelled, self.currentURL == capturedURL, self.showSpectrogram else { return }

                let image = await Task.detached(priority: .utility) {
                    Self.renderSpectrogramImage(data: data)
                }.value
                guard !Task.isCancelled, self.currentURL == capturedURL, self.showSpectrogram else { return }

                self.spectrogramImage = image
                self.addDebugLog("Spectrogram rendered for: \(url.lastPathComponent)")
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, self.currentURL == capturedURL else { return }
                self.addDebugLog("Spectrogram error: \(self.diagnosticDescription(for: error))")
            }
        }
    }

    private func configureRealtimeMetersIfNeeded() {
        guard lufsMeter == nil else { return }
        guard let engine = audioEngine else { return }
        let tapFormat = engine.mainMixerNode.outputFormat(forBus: 0)
        let meter = LUFSMeter(sampleRate: tapFormat.sampleRate, channelCount: Int(tapFormat.channelCount))
        lufsMeter = meter
        let listener = LowEndListener(sampleRate: tapFormat.sampleRate)
        lowEndListener = listener
        engine.mainMixerNode.installTap(onBus: 0, bufferSize: 1024, format: tapFormat) { buffer, _ in
            meter.process(buffer: buffer)
            listener.process(buffer: buffer)
        }
    }

    private func disableRealtimeMeters() {
        if let engine = audioEngine {
            engine.mainMixerNode.removeTap(onBus: 0)
        }
        lufsMeter = nil
        lowEndListener = nil
        clearRealtimePlaybackMetrics()
    }

    private func prepareColoredWaveformIfNeeded(for url: URL) {
        guard prefersColoredWaveform, coloredWaveformData == nil, !isAnalyzingColoredWaveform else { return }

        let capturedURL = url
        Task { [weak self] in
            guard let self else { return }
            if let cached = await AudioCache.shared.getCached(for: url),
               let cachedColoredWaveform = cached.coloredWaveformData, !cachedColoredWaveform.columns.isEmpty,
               self.currentURL == capturedURL,
               self.prefersColoredWaveform {
                self.coloredWaveformData = cachedColoredWaveform
                self.addDebugLog("Loaded cached RGB waveform for: \(url.lastPathComponent)")
                return
            }

            guard self.currentURL == capturedURL, self.prefersColoredWaveform else { return }
            self.analyzeColoredWaveform(for: url, shouldCache: true)
        }
    }

    private func analyzeColoredWaveform(for url: URL, shouldCache: Bool = false) {
        guard prefersColoredWaveform else {
            isAnalyzingColoredWaveform = false
            return
        }

        coloredWaveformTask?.cancel()

        let capturedURL = url
        isAnalyzingColoredWaveform = true
        addDebugLog("RGB waveform analysis started for: \(url.lastPathComponent)")
        coloredWaveformTask = Task { [weak self] in
            defer {
                self?.isAnalyzingColoredWaveform = false
                self?.coloredWaveformTask = nil
            }
            guard let self else { return }
            do {
                let data = try await self.waveformAnalysisCoordinator.coloredWaveform(
                    url: url,
                    targetColumns: 2000
                )
                guard !Task.isCancelled, self.currentURL == capturedURL, self.prefersColoredWaveform else { return }

                self.coloredWaveformData = data
                self.addDebugLog("RGB waveform analysis complete: \(url.lastPathComponent)")

                if shouldCache {
                    await AudioCache.shared.upsertColoredWaveform(
                        data,
                        waveformSamples: self.waveformSamples,
                        analyzedBPM: self.analyzedBPM,
                        keyAnalysisResult: self.keyAnalysisResult,
                        analyzedQuality: self.audioQuality,
                        for: url
                    )
                    self.addDebugLog("RGB waveform cached for: \(url.lastPathComponent)")
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, self.currentURL == capturedURL, self.prefersColoredWaveform else { return }
                self.addDebugLog("RGB waveform error: \(self.diagnosticDescription(for: error))")
            }
        }
    }

    nonisolated static func renderSpectrogramImage(data: [[Float]]) -> CGImage? {
        let width = data.count
        guard width > 0 else { return nil }
        let height = data[0].count

        // Color stops: 0.0 → dark navy, 0.3 → deep blue, 0.65 → red-orange, 1.0 → yellow
        func colorForValue(_ v: Float) -> (UInt8, UInt8, UInt8) {
            let t = min(max(v, 0), 1)
            let r: Float, g: Float, b: Float
            if t < 0.3 {
                let f = t / 0.3
                r = Float(5) + f * Float(0 - 5)
                g = Float(5) + f * Float(20 - 5)
                b = Float(20) + f * Float(80 - 20)
            } else if t < 0.65 {
                let f = (t - 0.3) / 0.35
                r = Float(0) + f * Float(220 - 0)
                g = Float(20) + f * Float(80 - 20)
                b = Float(80) + f * Float(20 - 80)
            } else {
                let f = (t - 0.65) / 0.35
                r = Float(220) + f * Float(255 - 220)
                g = Float(80) + f * Float(240 - 80)
                b = Float(20) + f * Float(30 - 20)
            }
            return (UInt8(min(max(r, 0), 255)), UInt8(min(max(g, 0), 255)), UInt8(min(max(b, 0), 255)))
        }

        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for x in 0..<width {
            for y in 0..<height {
                // Flip y so low freq at bottom
                let bin = height - 1 - y
                let value = data[x][bin]
                let (r, g, b) = colorForValue(value)
                let offset = (y * width + x) * 4
                pixels[offset] = r
                pixels[offset + 1] = g
                pixels[offset + 2] = b
                pixels[offset + 3] = 255
            }
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        return context.makeImage()
    }

    private func loadOrAnalyze(url: URL) {
        Task { [weak self] in
            guard let self else { return }
            let cached = await AudioCache.shared.getCached(for: url)
            guard self.currentURL == url else { return }

            if let cached {
                self.addDebugLog("Cache hit for: \(url.lastPathComponent)")
                let isWaveformMissing = cached.waveformSamples.isEmpty
                if isWaveformMissing {
                    self.analyzeWaveform(for: url, shouldCache: true)
                } else {
                    self.waveformSamples = cached.waveformSamples
                }
                self.coloredWaveformData = cached.coloredWaveformData.flatMap { $0.columns.isEmpty ? nil : $0 }
                if let cachedBPM = cached.analyzedBPM {
                    self.analyzedBPM = cachedBPM
                    self.addDebugLog("Loaded cached BPM: \(cachedBPM)")
                } else {
                    self.analyzeBPM(for: url, shouldCache: true)
                }
                if let cachedKeyResult = cached.keyAnalysisResult {
                    self.keyAnalysisResult = cachedKeyResult
                    self.addDebugLog(self.cachedKeyLogLine(for: cachedKeyResult))
                } else {
                    self.analyzeKey(for: url, shouldCache: true)
                }
                if let cachedQuality = cached.analyzedQuality {
                    self.audioQuality = cachedQuality
                    self.addDebugLog("Loaded cached quality: \(cachedQuality.estimatedBitrate.rawValue)")
                } else {
                    self.analyzeQuality(for: url, shouldCache: true)
                }
                if self.prefersColoredWaveform {
                    if self.coloredWaveformData != nil {
                        self.addDebugLog("Loaded cached RGB waveform for: \(url.lastPathComponent)")
                    } else if !isWaveformMissing {
                        self.analyzeColoredWaveform(for: url, shouldCache: true)
                    }
                }
            } else {
                self.addDebugLog("Cache miss - analyzing: \(url.lastPathComponent)")
                self.analyzeWaveform(for: url, shouldCache: true, triggerFollowUpAnalysis: true)
            }
        }
    }

    private func analyzeBPM(for url: URL, shouldCache: Bool = false) {
        let capturedURL = url
        isAnalyzingBPM = true
        addDebugLog("BPM analysis started for: \(url.lastPathComponent)")
        bpmAnalysisTask = Task { [weak self] in
            defer {
                self?.isAnalyzingBPM = false
                self?.bpmAnalysisTask = nil
                self?.addDebugLog("BPM analysis ended. isAnalyzingBPM = false")
            }
            guard let self else {
                self?.addDebugLog("BPM analysis: self was nil")
                return
            }
            do {
                self.addDebugLog("BPM analysis: starting detached background task (Ellis DP analyzer)...")
                let detectedBPM = try await Task.detached(priority: .utility) {
                    try BPMAnalyzer4.analyze(url: url)
                }.value
                self.addDebugLog("BPM analysis: detached task returned \(detectedBPM)")
                guard !Task.isCancelled else {
                    self.addDebugLog("BPM analysis: task was cancelled")
                    return
                }
                guard self.currentURL == capturedURL else {
                    self.addDebugLog("BPM analysis: URL changed, discarding result")
                    return
                }
                self.analyzedBPM = detectedBPM
                self.addDebugLog("BPM analysis complete: \(detectedBPM) BPM")

                if shouldCache {
                    await AudioCache.shared.updateBPM(detectedBPM, for: url)
                    self.addDebugLog("BPM cached for: \(url.lastPathComponent)")
                }
            } catch is CancellationError {
                self.addDebugLog("BPM analysis: CancellationError")
                return
            } catch {
                self.addDebugLog("BPM analysis error: \(error)")
                guard !Task.isCancelled, self.currentURL == capturedURL else { return }
                self.analyzedBPM = nil
            }
        }
    }

    private func analyzeKey(for url: URL, shouldCache: Bool = false) {
        let capturedURL = url
        isAnalyzingKey = true
        addDebugLog("Key analysis started for: \(url.lastPathComponent)")
        keyAnalysisTask = Task { [weak self] in
            defer {
                self?.isAnalyzingKey = false
                self?.keyAnalysisTask = nil
                self?.addDebugLog("Key analysis ended. isAnalyzingKey = false")
            }
            guard let self else {
                self?.addDebugLog("Key analysis: self was nil")
                return
            }
            do {
                self.addDebugLog("Key analysis: starting detached background task...")
                let result = try await Task.detached(priority: .utility) {
                    try KeyAnalyzer.analyze(url: url)
                }.value
                self.addDebugLog("Key analysis: detached task returned status=\(result.status.rawValue)")
                guard !Task.isCancelled else {
                    self.addDebugLog("Key analysis: task was cancelled")
                    return
                }
                guard self.currentURL == capturedURL else {
                    self.addDebugLog("Key analysis: URL changed, discarding result")
                    return
                }
                self.keyAnalysisResult = result
                self.addDebugLog(self.keyCompletionLogLine(for: result))

                if shouldCache {
                    await AudioCache.shared.updateKey(result, for: url)
                    self.addDebugLog("Key cached for: \(url.lastPathComponent)")
                }
            } catch is CancellationError {
                self.addDebugLog("Key analysis: CancellationError")
                return
            } catch {
                self.addDebugLog("Key analysis error: \(error)")
                guard !Task.isCancelled, self.currentURL == capturedURL else { return }
                self.keyAnalysisResult = nil
            }
        }
    }

    private func analyzeQuality(for url: URL, shouldCache: Bool = false) {
        let capturedURL = url
        isAnalyzingQuality = true
        addDebugLog("Quality analysis started for: \(url.lastPathComponent)")
        qualityAnalysisTask = Task { [weak self] in
            defer {
                self?.isAnalyzingQuality = false
                self?.qualityAnalysisTask = nil
            }
            guard let self else { return }
            do {
                let (result, debug) = try await self.waveformAnalysisCoordinator.quality(url: url)
                guard !Task.isCancelled, self.currentURL == capturedURL else { return }
                self.audioQuality = result
                self.addDebugLog("Quality: \(result.estimatedBitrate.rawValue) | frames=\(debug.totalFrames)")
                self.addDebugLog("  rel16k=\(String(format: "%.1f", debug.medianRel16k)) rel17k=\(String(format: "%.1f", debug.medianRel17k)) rel18k=\(String(format: "%.1f", debug.medianRel18k))")
                self.addDebugLog("  rel19k=\(String(format: "%.1f", debug.medianRel19k)) rel20k=\(String(format: "%.1f", debug.medianRel20k))")

                if shouldCache {
                    await AudioCache.shared.updateQuality(result, for: url)
                    self.addDebugLog("Quality cached for: \(url.lastPathComponent)")
                }
            } catch is CancellationError {
                return
            } catch {
                self.addDebugLog("Quality analysis error: \(self.diagnosticDescription(for: error))")
                guard !Task.isCancelled, self.currentURL == capturedURL else { return }
                self.audioQuality = nil
            }
        }
    }

    private func analyzeWaveform(
        for url: URL,
        shouldCache: Bool = false,
        triggerFollowUpAnalysis: Bool = false
    ) {
        let capturedURL = url
        let targetSamples = 2000
        analysisTask?.cancel()
        waveformGeneration &+= 1
        let generation = waveformGeneration
        waveformPreviewSamples = []
        addDebugLog("Waveform analysis started for: \(url.lastPathComponent)")
        analysisTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.waveformGeneration == generation {
                    self.waveformPreviewSamples = []
                    self.analysisTask = nil
                }
            }

            do {
                let samples = try await self.waveformAnalysisCoordinator.waveform(
                    url: url,
                    targetSamples: targetSamples,
                    onPreview: { [weak self] preview in
                        Task { @MainActor [weak self] in
                            guard let self,
                                  self.waveformGeneration == generation,
                                  self.currentURL == capturedURL,
                                  self.analysisTask?.isCancelled == false,
                                  self.waveformSamples.isEmpty else { return }
                            self.waveformPreviewSamples = preview
                        }
                    }
                )
                guard !Task.isCancelled, self.currentURL == capturedURL, self.waveformGeneration == generation else { return }
                self.waveformSamples = samples
                self.waveformPreviewSamples = []
                if shouldCache {
                    await AudioCache.shared.store(waveformSamples: samples, analyzedBPM: nil, for: url)
                    self.addDebugLog("Waveform cached for: \(url.lastPathComponent)")
                }
                if self.prefersColoredWaveform {
                    self.analyzeColoredWaveform(for: url, shouldCache: true)
                }
                if self.showSpectrogram, self.spectrogramImage == nil, !self.isAnalyzingSpectrogram {
                    self.analyzeAndRenderSpectrogram(for: url)
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, self.currentURL == capturedURL, self.waveformGeneration == generation else { return }
                let diagnostic = self.diagnosticDescription(for: error)
                self.waveformSamples = []
                self.waveformPreviewSamples = []
                self.addDebugLog("Waveform analysis error: \(diagnostic)")
                self.errorMessage = "Failed to analyze waveform: \(diagnostic)"
            }

            guard !Task.isCancelled, self.currentURL == capturedURL, self.waveformGeneration == generation else { return }

            if triggerFollowUpAnalysis {
                self.analyzeBPM(for: url, shouldCache: true)
                self.analyzeKey(for: url, shouldCache: true)
                self.analyzeQuality(for: url, shouldCache: true)
            }
        }
    }

    private func startPlaybackLoop() {
        guard playbackTask == nil else { return }
        playbackTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled, self.isPlaying {
                var nextTelemetry = self.playbackTelemetry
                if !self.isScrubbing {
                    let framePos = self.currentFramePosition()
                    let sampleRate = self.audioFile?.processingFormat.sampleRate ?? 44100
                    nextTelemetry.currentTime = Double(framePos) / sampleRate
                    self.listenForDrop(at: nextTelemetry.currentTime)
                    self.requestTrackInfoIfPlaying(at: nextTelemetry.currentTime)
                }
                if let meter = self.lufsMeter {
                    nextTelemetry.realtimeLUFS = meter.shortTermLUFS
                    if let peak = meter.takePeakDB() { nextTelemetry.realtimeAmplitudeDB = peak }
                } else {
                    nextTelemetry.realtimeLUFS = nil
                    nextTelemetry.realtimeAmplitudeDB = nil
                }
                self.updateFaceExpression(for: &nextTelemetry)
                self.clock.set(nextTelemetry)
                try? await Task.sleep(nanoseconds: self.playbackLoopIntervalNanoseconds)
            }
            if !Task.isCancelled {
                self.isPlaying = false
                self.playbackTask = nil
            }
        }
    }

    private func stopPlaybackLoop() {
        playbackTask?.cancel()
        playbackTask = nil
    }

    // MARK: - Cues

    var cues: [Cue] { cueAnalysis?.cues ?? [] }

    /// BPM to show: the file's tag, else the cue grid (fitted over the whole track), else BPMAnalyzer4
    /// (first 60 s, integer, occasionally an octave off).
    var displayBPM: Int? {
        if let bpm, bpm > 0 { return bpm }   // some files carry TBPM = 0
        if let grid = beatGrid { return Int(grid.bpm.rounded()) }
        return analyzedBPM
    }
    var beatGrid: BeatGrid? { cueAnalysis?.grid }

    /// Real-time drop recognition. A confident drop cue only *arms* the listener (from 2 bars before to 2
    /// bars after it); the moment fires when the low end of what is playing actually jumps ≥ 6 dB over the
    /// previous 2 s — never on the cue's clock alone. No jump inside the window: no moment.
    private func listenForDrop(at now: TimeInterval) {
        guard let listener = lowEndListener, !isDropMoment else { return }
        let bar = beatGrid?.barPeriod ?? 2
        guard let armed = cues.first(where: { $0.kind == .drop && !$0.isSuggestion && !firedDrops.contains($0.id)
                                              && now >= $0.time - 2 * bar && now <= $0.time + 2 * bar }),
              let rise = listener.rise(), rise >= Self.dropRiseDB
        else { return }
        firedDrops.insert(armed.id)
        // The tap sees audio when it is rendered; it reaches the speakers one output latency later.
        let latency = (audioEngine.map { $0.outputNode.presentationLatency } ?? 0) + pitchLatency
        dropMomentTask?.cancel()
        dropMomentTask = Task { [weak self] in
            if latency > 0 { try? await Task.sleep(nanoseconds: UInt64(latency * 1_000_000_000)) }
            guard let self, !Task.isCancelled else { return }
            self.dropEvents.send(armed)
            self.isDropMoment = true
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                 userInfo: [.announcement: "Drop", .priority: NSAccessibilityPriorityLevel.medium.rawValue])
            try? await Task.sleep(nanoseconds: UInt64(Self.dropMomentDuration * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self.isDropMoment = false
        }
    }

    /// Low-end jump that confirms a drop is happening (kick + bass coming back in).
    static let dropRiseDB: Float = 6

    // MARK: - Track info (queued after playback starts)

    /// After one second of actual playback, queue the track with the agent (once per file). Opening a file
    /// never triggers network work by itself; skipping through tracks quickly doesn't flood the agent.
    private func requestTrackInfoIfPlaying(at now: TimeInterval) {
        guard FeatureFlags.trackInfo, now >= 1, let url = currentURL, trackInfoRequestedURL != url else { return }
        trackInfoRequestedURL = url
        trackInfo = .queued(position: 0)
        trackInfoTask = Task { [weak self] in
            let state = await TrackInfoClient.shared.fetch(self?.agentURL(url) ?? url) { [weak self] progress in
                await self?.applyTrackInfoProgress(progress, for: url)
            }
            guard let self, !Task.isCancelled, self.currentURL == url else { return }
            self.trackInfo = state
            if state == .offline {
                // Agent not running: check again quietly; labels appear by themselves once it's up.
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                guard !Task.isCancelled, self.currentURL == url, self.trackInfo == .offline else { return }
                self.trackInfoRequestedURL = nil
                self.requestTrackInfoIfPlaying(at: max(self.currentTime, 1))
                return
            }
            if case .ready(let info) = state {
                self.addDebugLog("Track info: \(info.labels.style?.value ?? "no style") (\(info.sources.count) sources)")
            }
        }
    }

    private func applyTrackInfoProgress(_ progress: TrackInfoState, for url: URL) {
        guard currentURL == url else { return }
        trackInfo = progress
    }

    /// Ask again (e.g. after starting the agent).
    func retryTrackInfo() {
        trackInfoTask?.cancel()
        trackInfoRequestedURL = nil
        trackInfo = .idle
        requestTrackInfoIfPlaying(at: max(currentTime, 1))
    }

    private func resetTrackInfo() {
        trackInfoTask?.cancel()
        trackInfoTask = nil
        trackInfoRequestedURL = nil
        trackInfo = .idle
    }

    // MARK: Stems

    private func resetStems() {
        stemsTask?.cancel()
        stemsTask = nil
        studioStemsPhase = nil
        if analyzerTargets.contains(where: { if case .stem = $0 { return true } else { return false } }) {
            setAnalyzer([])   // the stem nodes are about to go
        }
        playerNode?.volume = 1
        audition = nil
        auditioningProposal = nil
        previewUnavailable = false
        previewURL = nil
        stemPlayer.detach()
        currentStemSet = nil
        stemLanes = []
        stemsModelName = nil
        stemsState = StemsState.initial
        // The mix mode follows the drawer, which may stay open across tracks.
        midiTask?.cancel()
        midiTask = nil
        studioMidiPhase = nil
        midiStateBeforePreparation = nil
        midiRouteBeforePreparation = nil
        studioGuide = nil
        midiRoute = nil
        studioFallback = false
        midiState = FeatureFlags.trackInfo ? .idle : .unavailable
    }

    /// Cached stems come up by themselves (no agent, no network). On a cache miss, dev builds quietly ask the
    /// agent whether it already has the track separated (GET only, never starts a separation) and pull it in;
    /// otherwise the drawer offers the button.
    private func loadCachedStems(for url: URL) {
        stemsTask = Task { [weak self] in
            if let set = await StemStore.shared.cached(for: url) {
                await self?.loadStemSet(set, for: url)
                return
            }
            guard FeatureFlags.trackInfo, !Task.isCancelled,
                  let path = self?.agentURL(url).path else { return }
            let set = await StemClient.restore(url, agentPath: path) { [weak self] state in
                await self?.applyStemsProgress(state, for: url)
            }
            guard let self, !Task.isCancelled, self.currentURL == url else { return }
            if let set {
                await self.loadStemSet(set, for: url)
            } else if self.stemsState.isWorking {
                self.stemsState = StemsState.initial   // download failed half-way: back to the button
            }
        }
    }

    private func loadStemSet(_ set: StemSet, for url: URL) async {
        guard currentURL == url else { return }
        stemsState = .loading
        async let peaksResult = StemStore.shared.peaks(for: set)
        async let offsetResult = StemStore.shared.alignment(for: set, source: url)
        let (peaks, offset) = await (peaksResult, offsetResult)
        guard !Task.isCancelled, currentURL == url, let audioEngine else { return }
        guard stemPlayer.attach(set, to: audioEngine, offsetFrames: offset) else {
            stemsState = .failed("Couldn't open the stems")
            return
        }
        previewURL = nil
        audition = nil
        auditioningProposal = nil
        previewUnavailable = false
        stemsModelName = set.manifest.modelName
        currentStemSet = set
        stemLanes = set.files.map { StemLane(kind: $0.kind, peaks: peaks[$0.kind] ?? [], rmsDb: $0.rmsDb) }
        stemsState = .ready
        addDebugLog("Stems: \(set.files.count) from \(set.manifest.modelName), aligned by \(offset) frames")
        loadExistingMidi(for: url)
        if isStemMixActive, isPlaying { restartForMixChange() }
    }

    // MARK: MIDI

    /// Already made for this file (installed in ~/Music/Mocawave/MIDI, or ready on the midi agent: GET only)?
    private func loadExistingMidi(for url: URL) {
        guard FeatureFlags.trackInfo else { return }
        let path = agentURL(url).path
        midiTask?.cancel()
        studioMidiPhase = nil
        midiStateBeforePreparation = nil
        midiRouteBeforePreparation = nil
        midiTask = Task { [weak self] in
            #if MOCA_LIVE_DEV
            let saved = await MidiClient.shared.savedStudio(for: path)
            guard !Task.isCancelled, self?.currentURL == url else { return }
            if let saved {
                self?.studioGuide = saved
                self?.midiState = .ready(saved)
                return
            }
            if DJSetAgent.usesCloud, AgentAPI.isStudioPath(path), await self?.cloudMidi(for: url, path: path) == true { return }
            guard !Task.isCancelled, self?.currentURL == url else { return }
            if await AgentAPI.availableStudio(for: path), !Task.isCancelled {
                // The status key includes BPM. Wait for analysis rather than querying a 120-BPM key.
                let tempo = await Self.awaitStudioTempo { [weak self] in
                    guard let self, self.currentURL == url else { return nil }
                    return self.beatGrid?.bpm ?? self.displayBPM.map(Double.init)
                }
                guard !Task.isCancelled, self?.currentURL == url else { return }
                if let tempo {
                    let client = MidiClient(api: AgentAPI(midiBase: AgentAPI.studio, studioTempo: tempo))
                    let restored = await client.existing(sourcePath: path) { [weak self] state in
                        await self?.applyMidiProgress(state, for: url)
                    }
                    guard !Task.isCancelled, self?.currentURL == url else { return }
                    if let restored {
                        self?.studioGuide = restored
                        self?.midiState = .ready(restored)
                        self?.midiRoute = "Studio 26"
                        StudioSelection.local.remember(restored, for: URL(fileURLWithPath: path))
                        return
                    }
                }
            }
            #endif
            guard !Task.isCancelled else { return }
            var set = await MidiClient.shared.existing(sourcePath: path) { [weak self] state in
                await self?.applyMidiProgress(state, for: url)
            }
            if set == nil, DJSetAgent.usesCloud, !Task.isCancelled {
                set = await MidiClient(api: .cloud()).existing(sourcePath: path) { [weak self] state in
                    await self?.applyMidiProgress(state, for: url)
                }
            }
            guard let self, !Task.isCancelled, self.currentURL == url else { return }
            self.midiState = set.map { .ready($0) } ?? .idle
        }
    }

    #if MOCA_LIVE_DEV
    /// The Studio MIDI anybody on the list already made of this audio at this tempo. True when it is ready to use.
    private func cloudMidi(for url: URL, path: String) async -> Bool {
        let tempo = await Self.awaitStudioTempo { [weak self] in
            guard let self, self.currentURL == url else { return nil }
            return self.beatGrid?.bpm ?? self.displayBPM.map(Double.init)
        }
        guard let tempo, !Task.isCancelled, currentURL == url else { return false }
        let set = await MidiClient(api: .cloud(tempo: tempo)).existing(sourcePath: path) { [weak self] state in
            await self?.applyMidiProgress(state, for: url)
        }
        guard let set, !Task.isCancelled, currentURL == url else { return false }
        clearStudioMidiPreparation()
        studioGuide = set
        midiState = .ready(set)
        midiRoute = "Studio 26"
        StudioSelection.local.remember(set, for: URL(fileURLWithPath: path))
        return true
    }
    #endif

    @MainActor static func awaitStudioTempo(timeout: TimeInterval = 5, _ current: () -> Double?) async -> Double? {
        let deadline = Date().addingTimeInterval(timeout)
        while !Task.isCancelled {
            if let tempo = current(), (20...400).contains(tempo) { return tempo }
            guard Date() < deadline else { return nil }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return nil
    }

    static func prepareStudioMidiClient(timeout: TimeInterval = 5,
                                        current: () -> Double?,
                                        makeClient: (Double) -> MidiClient = {
                                            MidiClient(api: AgentAPI(midiBase: AgentAPI.studio, studioTempo: $0))
                                        }) async -> MidiClient? {
        guard let tempo = await awaitStudioTempo(timeout: timeout, current),
              !Task.isCancelled else { return nil }
        return makeClient(tempo)
    }

    /// Make the drums + bass MIDI for the open track (needs its stems). Progress lands in `midiState`.
    func makeMidi() {
        guard FeatureFlags.trackInfo, let url = currentURL, !midiState.isWorking else { return }
        let path = agentURL(url).path
        midiTask?.cancel()
        midiStateBeforePreparation = midiState
        midiRouteBeforePreparation = midiRoute
        midiRoute = nil
        studioMidiPhase = nil
        #if MOCA_LIVE_DEV
        if AgentAPI.isStudioPath(path) { studioMidiPhase = "Starting Studio…" }
        #endif
        midiState = .queued(position: 0)
        midiTask = Task { [weak self] in
            #if MOCA_LIVE_DEV
            if DJSetAgent.usesCloud, AgentAPI.isStudioPath(path), await self?.cloudMidi(for: url, path: path) == true { return }
            guard !Task.isCancelled, self?.currentURL == url else { return }
            let route = await StudioStartup.shared.route(for: path)
            guard !Task.isCancelled, self?.currentURL == url else { return }
            let studio = route == .studio
            self?.studioFallback = route == .unavailable
            #else
            let studio = false
            #endif
            guard !Task.isCancelled, self?.currentURL == url else { return }
            self?.midiRoute = studio ? "Studio 26" : "Legacy"
            let client: MidiClient
            if studio {
                self?.studioMidiPhase = "Detecting tempo…"
                let prepared = await Self.prepareStudioMidiClient(current: { [weak self] in
                    guard let self, self.currentURL == url else { return nil }
                    return self.beatGrid?.bpm ?? self.displayBPM.map(Double.init)
                })
                guard !Task.isCancelled, self?.currentURL == url else { return }
                self?.clearStudioMidiPreparation()
                guard let prepared else {
                    self?.midiState = .failed("Couldn't detect tempo. Wait for BPM detection, then retry.")
                    return
                }
                client = prepared
            } else {
                self?.clearStudioMidiPreparation()
                if let installed = MidiClient.installed(sourcePath: path) {
                    self?.midiState = .ready(installed)
                    return
                }
                client = .shared
            }
            let result = await client.make(sourcePath: path) { [weak self] state in
                await self?.applyMidiProgress(state, for: url)
            }
            guard let self, !Task.isCancelled, self.currentURL == url else { return }
            switch result {
            case .success(let set):
                if studio {
                    self.studioGuide = set
                    StudioSelection.local.remember(set, for: URL(fileURLWithPath: path))
                }
                self.midiState = .ready(set)
                DJCloudCopy.shared.soon()
                self.addDebugLog("MIDI: \(set.manifest.files.count) files in \(set.directory.path)")
            case .failure(.offline): self.midiState = .offline
            case .failure(.needsStems): self.midiState = .needsStems
            case .failure(.cancelled): self.midiState = .idle
            case .failure(let error):
                self.midiState = .failed(error.message)
                self.addDebugLog("MIDI failed: \(error.message)")
            }
        }
    }

    private func clearStudioMidiPreparation() {
        studioMidiPhase = nil
        midiStateBeforePreparation = nil
        midiRouteBeforePreparation = nil
    }

    func cancelStudioMidiPreparation() {
        guard studioMidiPhase != nil else { return }
        midiTask?.cancel()
        midiTask = nil
        if let previous = midiStateBeforePreparation, case .ready = previous {
            midiState = previous
        } else {
            midiState = studioGuide.map { .ready($0) } ?? midiStateBeforePreparation ?? .idle
        }
        midiRoute = midiRouteBeforePreparation
        clearStudioMidiPreparation()
    }

    private func applyMidiProgress(_ state: MidiState, for url: URL) {
        guard !Task.isCancelled, currentURL == url, midiTask?.isCancelled == false else { return }
        midiState = state
    }

    /// Separate the open track with the local agent (dev builds). Progress lands in `stemsState`.
    func separateStems() {
        guard FeatureFlags.trackInfo, let url = currentURL, !stemsState.isWorking, stemsState != .ready else { return }
        stemsTask?.cancel()
        let path = agentURL(url).path
        studioStemsPhase = nil
        #if MOCA_LIVE_DEV
        if AgentAPI.isStudioPath(path) { studioStemsPhase = "Starting Studio…" }
        #endif
        stemsState = .queued(position: 0)
        stemsTask = Task { [weak self] in
            if DJSetAgent.usesCloud, let set = await StemClient.cloud.existing(url, agentPath: path, progress: { [weak self] state in
                await self?.applyStemsProgress(state, for: url)
            }) {
                guard let self, !Task.isCancelled, self.currentURL == url else { return }
                self.studioStemsPhase = nil
                await self.loadStemSet(set, for: url)
                return
            }
            guard !Task.isCancelled, self?.currentURL == url else { return }
            self?.stemsState = .queued(position: 0)
            #if MOCA_LIVE_DEV
            let route = await StudioStartup.shared.route(for: path)
            guard !Task.isCancelled, self?.currentURL == url else { return }
            let studio = route == .studio
            self?.studioFallback = route == .unavailable
            #else
            let studio = false
            #endif
            guard !Task.isCancelled, self?.currentURL == url else { return }
            self?.studioStemsPhase = nil
            let client = studio ? StemClient(base: AgentAPI.studio) : .shared
            let result = await client.separate(url, agentPath: path) { [weak self] state in
                await self?.applyStemsProgress(state, for: url)
            }
            guard let self, !Task.isCancelled, self.currentURL == url else { return }
            switch result {
            case .success(let set):
                DJCloudCopy.shared.soon()
                await self.loadStemSet(set, for: url)
            case .failure(.offline):
                self.stemsState = .offline
                // The click was a request to separate: start the engine right away (once per track), and
                // startLocalEngine() resumes the separation when it's up.
                if !studio, self.engineAutoStartURL != url, LocalEngine.isInstalled {
                    self.engineAutoStartURL = url
                    self.startLocalEngine()
                }
            case .failure(.cancelled):
                self.stemsState = .idle
            case .failure(let error):
                self.stemsState = .failed(error.message)
                self.addDebugLog("Stems failed: \(error.message)")
            }
        }
    }

    /// Starts the local agent through its helper, waits for it, then picks up what was waiting on it:
    /// a separation the user asked for, and the labels.
    func startLocalEngine() {
        guard engineStart != .starting else { return }
        guard LocalEngine.requestStart() else {
            engineStart = .notInstalled
            return
        }
        engineStart = .starting
        engineTask?.cancel()
        engineTask = Task { [weak self] in
            let up = await LocalEngine.waitUntilUp()
            guard let self, !Task.isCancelled else { return }
            guard up else {
                self.engineStart = .failed
                return
            }
            self.engineStart = .idle
            self.addDebugLog("Local engine started")
            if self.stemsState == .offline {
                self.stemsState = .idle
                self.separateStems()
            }
            if self.trackInfo == .offline { self.retryTrackInfo() }
        }
    }

    private func applyStemsProgress(_ state: StemsState, for url: URL) {
        guard !Task.isCancelled, currentURL == url, stemsTask?.isCancelled == false else { return }
        stemsState = state
    }

    /// Stops following the job (the agent keeps it, so asking again later picks it up where it is).
    func cancelStems() {
        stemsTask?.cancel()
        stemsTask = nil
        studioStemsPhase = nil
        stemsState = StemsState.initial
    }

    // MARK: Analyzer

    /// Points the analyzer at the mix and / or stems (empty turns it off). A stem works while the stems play
    /// (mixer drawer open); the mix taps the key-shift unit, i.e. exactly what goes to the speakers.
    func setAnalyzer(_ targets: [AnalyzerTarget]) {
        guard FeatureFlags.freqAnalyzer else { return }
        var sources: [(target: AnalyzerTarget, node: AVAudioNode)] = []
        for target in targets {
            let node: AVAudioNode?
            switch target {
            case .mix: node = pitchUnit
            case .stem(let kind): node = stemPlayer.node(for: kind)
            }
            if let node, !sources.contains(where: { $0.target == target }) { sources.append((target, node)) }
        }
        freqAnalyzer.set(sources)
        analyzerTargets = freqAnalyzer.targets
    }

    /// Click: analyze only this (again: off). Shift-click (`adding`): add it to / take it out of the overlay.
    func toggleAnalyzer(_ target: AnalyzerTarget, adding: Bool = false) {
        if adding {
            setAnalyzer(analyzerTargets.contains(target) ? analyzerTargets.filter { $0 != target } : analyzerTargets + [target])
        } else {
            setAnalyzer(analyzerTargets == [target] ? [] : [target])
        }
    }

    // Leave the master at unity for inspection. Pre-fader taps can still read each stem.
    var shouldMonitorStems: Bool { isStemMixActive && (isStemMixDirty || audition != nil || auditioningProposal != nil) }

    private func updateMonitoring() {
        guard stemPlayer.isAttached else { return }
        let monitor = shouldMonitorStems
        playerNode?.volume = monitor ? 0 : 1
        stemPlayer.apply(stemLanes, audible: monitor, audition: audition, proposed: auditioningProposal)
    }

    func setStemMixActive(_ active: Bool) {
        guard isStemMixActive != active else { return }
        if !active { endAudition() }
        isStemMixActive = active
        guard stemPlayer.isAttached else { return }
        if isPlaying { restartForMixChange() }
        else { updateMonitoring() }
    }

    private func restartForMixChange() {
        guard let playerNode, let audioFile else { return }
        guard isStemMixActive else {
            playerNode.volume = 1
            stemPlayer.stop()
            return
        }
        // Reopening an edited mix must start all sources from the very same frame.
        // No delayed main-mute task may survive a seek or a rapid close/reopen.
        if shouldMonitorStems || loopFrames != nil {
            seek(to: Double(currentFramePosition()) / audioFile.processingFormat.sampleRate)
            return
        }
        updateMonitoring()
        let rate = audioFile.processingFormat.sampleRate
        // Project the last rendered source frame onto the shared start time.
        // A cold decoder may consume the initial lead. Never play against an expired clock.
        for lead in [0.05, 0.15] {
            let start = StemPlayer.sharedStartTime(lead: lead)
            var position = Double(currentFramePosition()) / rate + lead * Double(playbackRate)
            if let render = playerNode.lastRenderTime, render.isHostTimeValid, render.isSampleTimeValid,
               start.hostTime >= render.hostTime, let clock = playerNode.playerTime(forNodeTime: render) {
                let advance = AVAudioTime.seconds(forHostTime: start.hostTime - render.hostTime)
                position = Double(startingFramePosition) / rate + Double(clock.sampleTime) / clock.sampleRate
                    + advance * Double(playbackRate)
            }
            stemPlayer.prepare(from: max(0, position))
            if start.hostTime > StemPlayer.sharedStartTime(lead: 0.005).hostTime {
                stemPlayer.start(at: start)
                return
            }
        }
        // Both deadlines missed. Re-anchor every player to the same source frame.
        seek(to: Double(currentFramePosition()) / rate)
    }

    /// Anything moved off unity / muted / soloed (the drawer shows "Reset").
    var isStemMixDirty: Bool {
        stemLanes.contains { $0.volume != 1 || $0.isMuted || $0.isSoloed }
    }

    func toggleStemMute(_ kind: StemKind) {
        guard let i = stemLanes.firstIndex(where: { $0.kind == kind }) else { return }
        stemLanes[i].isMuted.toggle()
    }

    /// Click = toggle this lane's solo; exclusive = solo only this one (⌥-click).
    func toggleStemSolo(_ kind: StemKind, exclusive: Bool = false) {
        guard let i = stemLanes.firstIndex(where: { $0.kind == kind }) else { return }
        let on = !stemLanes[i].isSoloed
        if exclusive {
            for j in stemLanes.indices { stemLanes[j].isSoloed = (j == i) && on }
        } else {
            stemLanes[i].isSoloed = on
        }
    }

    func setStemVolume(_ kind: StemKind, _ volume: Double) {
        guard let i = stemLanes.firstIndex(where: { $0.kind == kind }) else { return }
        stemLanes[i].volume = min(max(volume, 0), 1.5)
    }

    /// Global M: mutes every lane, or unmutes them all when they already are.
    func toggleMuteAllStems() {
        let allMuted = !stemLanes.isEmpty && stemLanes.allSatisfy(\.isMuted)
        for i in stemLanes.indices { stemLanes[i].isMuted = !allMuted }
    }

    /// Global S: solo clear.
    func clearStemSolos() {
        for i in stemLanes.indices { stemLanes[i].isSoloed = false }
    }

    /// What dragging / copying a lane exports (nil until the stems are loaded).
    func stemExportRequest(_ kind: StemKind) -> StemExport.Request? {
        guard let set = currentStemSet, let url = currentURL,
              let file = set.files.first(where: { $0.kind == kind }) else { return nil }
        let bpm = beatGrid?.bpm ?? displayBPM.map(Double.init)
        return StemExport.Request(source: file.url, kind: kind, trackName: url.deletingPathExtension().lastPathComponent,
                                  bpm: bpm.map { abs($0 - $0.rounded()) < 0.06 ? $0.rounded() : ($0 * 10).rounded() / 10 },
                                  offsetFrames: stemPlayer.offsetFrames)
    }

    func resetStemMix() {
        for i in stemLanes.indices {
            stemLanes[i].volume = 1
            stemLanes[i].isMuted = false
            stemLanes[i].isSoloed = false
        }
    }

    private func resetCues() {
        dropMomentTask?.cancel()
        isDropMoment = false
        firedDrops = []
        lowEndListener?.reset()
        cueTask?.cancel()
        cueTask = nil
        cueRequestedURL = nil
        heardCues = nil
        cueAnalysis = nil
        cuesJustDetected = false
        selectedCueID = nil
    }

    /// Runs once per file, after the waveform is on screen and a BPM is known (or BPM analysis gave up).
    private func scheduleCueDetectionIfReady() {
        guard let url = currentURL, cueRequestedURL != url, !waveformSamples.isEmpty else { return }
        cueRequestedURL = url
        cueTask = Task { [weak self] in
            let lookup = await CueStore.shared.analysis(for: url)
            let stored = lookup?.analysis
            // Current detector and a grid: use as is. Older detector, or only manual cues so far: detect again,
            // keeping the manual cues.
            if let lookup, lookup.isCurrent, let stored, stored.grid != nil {
                guard let self, !Task.isCancelled, self.currentURL == url else { return }
                self.cuesJustDetected = false
                self.cueAnalysis = stored
                self.addDebugLog("Loaded \(stored.cues.count) cached cues")
                await self.askForSections(url)
                return
            }
            // The BPM hint only picks the tempo octave the user sees; wait briefly for it (it is usually
            // set in the same pass as the waveform, or a few hundred ms later by BPMAnalyzer4).
            var waited = 0
            while let me = self, me.currentURL == url, me.displayBPM == nil,
                  me.isAnalyzingBPM || waited < 5, waited < 100, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 100_000_000)
                waited += 1
            }
            let hint = self?.displayBPM   // tag (> 0), else BPMAnalyzer4
            let started = Date()
            let detected = try? await Task.detached(priority: .utility) {
                try CueDetector.analyze(url: url, bpmHint: hint.map(Double.init))
            }.value
            guard let self, !Task.isCancelled, self.currentURL == url, let detected else { return }
            // Keep cues the user placed while detection ran (or before it ever ran).
            let manual = (self.cueAnalysis?.cues ?? []) + (stored?.cues ?? [])
            let kept = self.cueAnalysis?.grid?.isMarked == true ? self.cueAnalysis?.grid : stored?.grid
            let result = detected.keeping(CueAnalysis(grid: kept, cues: manual))
            let edited = result.cues.contains(where: \.isManual) || result.grid?.isMarked == true
            self.cuesJustDetected = true
            self.cueAnalysis = result
            self.addDebugLog(String(format: "Cues: %d in %.2fs (grid %.2f BPM)", result.cues.count,
                                    Date().timeIntervalSince(started), result.grid?.bpm ?? 0))
            await CueStore.shared.store(result, edited: edited, for: url)
            await self.askForSections(url)
        }
    }

    /// After a moment on the same track, Astra may say better where its sections are. They take the place of these when they come.
    private func askForSections(_ url: URL) async {
        heardCues = NotificationCenter.default.publisher(for: .cuesStored).compactMap { $0.object as? URL }
            .filter { $0.standardizedFileURL == url.standardizedFileURL }.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor in
                    guard let now = await CueStore.shared.analysis(for: url)?.analysis, now.heard != nil, now.grid != nil,
                          let self, self.currentURL == url, self.cueAnalysis?.heard != now.heard else { return }
                    self.cuesJustDetected = true
                    self.cueAnalysis = now
                }
            }
        try? await Task.sleep(nanoseconds: 6_000_000_000)
        guard !Task.isCancelled, currentURL == url else { return }
        NotificationCenter.default.post(name: .cuesOpened, object: url)
    }

    private func commitCueEdit(_ cues: [Cue]) {
        guard let url = currentURL else { return }
        let analysis = CueAnalysis(grid: cueAnalysis?.grid, cues: cues.sorted { $0.time < $1.time }, heard: cueAnalysis?.heard)
        cuesJustDetected = false
        cueAnalysis = analysis
        Task { await CueStore.shared.store(analysis, edited: true, for: url) }
    }

    /// The beat under the playhead is a "1": the bars count from there.
    func markOne() {
        guard let url = currentURL, let analysis = cueAnalysis, analysis.grid != nil else { return }
        let marked = analysis.marking(one: currentTime)
        cuesJustDetected = false
        cueAnalysis = marked
        Task { await CueStore.shared.store(marked, edited: true, for: url) }
    }

    /// Snaps to the nearest downbeat when a grid exists (hold ⌥ to place freely).
    func snappedCueTime(_ time: Double, snap: Bool = true) -> Double {
        let clamped = min(max(0, time), duration)
        guard snap, let grid = beatGrid else { return clamped }
        return min(max(0, grid.nearestBarTime(to: clamped)), duration)
    }

    /// Adds a cue at the playhead. A cue already within half a bar is retyped instead of duplicated.
    func addCue(kind: CueKind, snap: Bool = true) {
        guard duration > 0 else { return }
        let time = snappedCueTime(currentTime, snap: snap)
        var list = cues
        let tolerance = (beatGrid?.barPeriod ?? 2) / 2
        if let i = list.firstIndex(where: { abs($0.time - time) < tolerance }) {
            list[i].kind = kind
            if !list[i].isManual { list[i].label = nil }
            list[i].isManual = true
            list[i].confidence = 1
            selectedCueID = list[i].id
        } else {
            let cue = Cue(kind: kind, time: time, confidence: 1, isManual: true)
            list.append(cue)
            selectedCueID = cue.id
        }
        commitCueEdit(list)
    }

    func moveCue(id: UUID, to time: Double, snap: Bool) {
        var list = cues
        guard let i = list.firstIndex(where: { $0.id == id }) else { return }
        list[i].time = snappedCueTime(time, snap: snap)
        if !list[i].isManual { list[i].label = nil }   // what was heard was heard elsewhere
        list[i].isManual = true
        list[i].confidence = 1
        commitCueEdit(list)
    }

    /// Deletes the selected cue, or the one nearest the playhead (within a bar) when nothing is selected.
    func deleteCue() {
        let tolerance = beatGrid?.barPeriod ?? 2
        let target = selectedCueID.flatMap { id in cues.first { $0.id == id } }
            ?? cues.min { abs($0.time - currentTime) < abs($1.time - currentTime) }.flatMap { abs($0.time - currentTime) <= tolerance ? $0 : nil }
        guard let target else { return }
        selectedCueID = nil
        commitCueEdit(cues.filter { $0.id != target.id })
    }

    func jumpToCue(forward: Bool) {
        let now = currentTime
        let target = forward
            ? cues.first { $0.time > now + 0.05 }
            : cues.last { $0.time < now - 0.6 }   // small window so a double tap walks back past the cue just reached
        guard let target else { return }
        selectedCueID = target.id
        seek(to: target.time)
    }

    func stopAndReset() {
        let previousURL = currentURL
        stopPlayback()
        stopEngine()
        analysisTask?.cancel()
        waveformGeneration &+= 1
        waveformPreviewSamples = []
        bpmAnalysisTask?.cancel()
        keyAnalysisTask?.cancel()
        spectrogramTask?.cancel()
        coloredWaveformTask?.cancel()
        qualityAnalysisTask?.cancel()
        cancelWaveformFamily(for: previousURL)
        resetCues()
        resetTrackInfo()
        resetStems()
        duration = 0
        waveformSamples = []
        coloredWaveformData = nil
        spectrogramImage = nil
        isAnalyzingSpectrogram = false
        showSpectrogram = false
        isAnalyzingColoredWaveform = false
        fileName = "No file loaded"
        bpm = nil
        analyzedBPM = nil
        keyAnalysisResult = nil
        audioQuality = nil
        isAnalyzingQuality = false
        resetPlaybackTelemetry()
        currentURL = nil
        sourceURL = nil
        releaseSecurityScopedResource()
    }

    private func stopPlayback() {
        loopFrames = nil
        studioLoop = nil
        playGeneration &+= 1  // invalidate any pending completion
        playerNode?.stop()
        stemPlayer.stop()
        isPlaying = false
        stopPlaybackLoop()
        clearRealtimePlaybackMetrics()
    }

    private func stopEngine() {
        setAnalyzer([])   // remove its taps before the nodes go away
        disableRealtimeMeters()
        audition = nil
        auditioningProposal = nil
        previewUnavailable = false
        previewURL = nil
        stemPlayer.detach()
        audioEngine?.stop()
        audioEngine = nil
        playerNode = nil
        pitchUnit = nil
        deckLow = nil
        deckSpeed = nil
        deckLevel = 1
        deckCents = 0
        deckHoldsKey = false
        resetKey()
        playbackRate = 1
        audioFile = nil
        startingFramePosition = 0
    }

    private func replaceSecurityScopedResource(with url: URL, startedAccessing: Bool) {
        releaseSecurityScopedResource()
        guard startedAccessing else { return }
        securityScopedURL = url
        isAccessingSecurityScopedURL = true
    }

    private func releaseSecurityScopedResource() {
        guard isAccessingSecurityScopedURL, let securityScopedURL else {
            self.securityScopedURL = nil
            isAccessingSecurityScopedURL = false
            return
        }

        securityScopedURL.stopAccessingSecurityScopedResource()
        self.securityScopedURL = nil
        isAccessingSecurityScopedURL = false
    }

    private func isSupported(url: URL) -> Bool {
        supportedExtensions.contains(url.pathExtension.lowercased())
    }

    private static func formatTime(_ time: TimeInterval) -> String {
        guard time.isFinite && !time.isNaN else { return "00:00" }
        let totalSeconds = max(Int(time.rounded()), 0)
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }
}

#if MOCA_LIVE_DEV
@MainActor
enum ReviewLoopCommand {
    @discardableResult
    static func apply(proposal: MidiProposal, player: AudioPlayerViewModel,
                      selection: inout Range<Double>?, selectionLoop: inout Range<Double>?,
                      viewport: inout StemViewport) -> Bool {
        guard let range = proposal.reviewLoop(trackDuration: player.duration),
              let actual = player.setStudioLoop(range) else { return false }
        let normalized = (actual.lowerBound / player.duration)..<(actual.upperBound / player.duration)
        selection = normalized
        selectionLoop = actual
        PlayerTabSelection.reveal(normalized, viewport: &viewport)
        return true
    }
}
#endif
