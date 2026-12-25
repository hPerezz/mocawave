import SwiftUI

// MARK: - Layout

/// The strip's column grid, so stem lanes line up in time with the main waveform above them: the left column
/// sits under the play button, the right one under the mascot, the middle one is exactly the waveform box.
struct StemLaneColumns: Equatable {
    /// Width under the play button (drawer content starts 12 pt in, the waveform box 68 pt in: 56).
    var leading: CGFloat
    /// Width under the mascot slot.
    var trailing: CGFloat
}

/// Everything the drawer can ask the player to do.
struct StemLaneActions {
    var openTrack: () -> Void = {}
    var separate: () -> Void = {}
    var cancel: () -> Void = {}
    var seek: (Double) -> Void = { _ in }
    var toggleMute: (StemKind) -> Void = { _ in }
    var toggleSolo: (StemKind, _ exclusive: Bool) -> Void = { _, _ in }
    var setVolume: (StemKind, Double) -> Void = { _, _ in }
    var resetMix: () -> Void = {}
    var startEngine: () -> Void = {}
    var muteAll: () -> Void = {}
    var clearSolo: () -> Void = {}
    /// Make the drums + bass MIDI (midi agent).
    var makeMidi: () -> Void = {}
    /// The stem as a WAV for a DAW (exported on first use); nil if it can't be made.
    var exportFile: (StemKind) -> URL? = { _ in nil }
    /// Analyzer on / off for a lane or the mix (Modules/FreqAnalyzer); `adding` (⇧-click) overlays it.
    var toggleAnalyzer: (AnalyzerTarget, _ adding: Bool) -> Void = { _, _ in }
    /// MIDI piano roll for a lane, in the analyzer's slot (click on a ready MIDI chip).
    var toggleMidiViewer: (StemKind) -> Void = { _ in }
    var fold: (StemKind) -> Void = { _ in }
    var selectRange: (Range<Double>?) -> Void = { _ in }
    var loopRange: (Range<Double>) -> Void = { _ in }
    var loopLengths: [Int: Range<Double>] = [:]
    var setLoopLength: (Int) -> Void = { _ in }
    var looping = false
}

enum StemLaneMetrics {
    static let laneHeight: CGFloat = 64
    static let foldedHeight: CGFloat = 32
    /// Track header column (name, M/S, fader + dB), DAW-style on the left.
    static let headerWidth: CGFloat = 230
    static let headerGap: CGFloat = 8
    /// Global row on top: ALL M/S + section ruler.
    static let globalRowHeight: CGFloat = 28
    static let spacing: CGFloat = 2
    /// Idle / offline / failed: one message block.
    static let messageHeight: CGFloat = 46
    static let maxVolume = 1.5
    static let unityDetent = 0.05
}

private enum LanePalette {
    static let rail = Color.ink.opacity(0.22)
    static let divider = Color.ink.opacity(0.09)
}

extension StemsState {
    /// The drawer's progress bar: separation is 0–96 %, copying into the cache the rest, so it never runs back.
    var displayProgress: Double? {
        switch self {
        case .separating(let p, _, _): return min(max(p, 0), 1) * 0.96
        case .downloading(let p): return 0.96 + min(max(p, 0), 1) * 0.04
        case .loading: return 1
        default: return nil
        }
    }

    /// Short stage name for the progress row (agent stages: loading · separating · writing).
    var stageLabel: String {
        switch self {
        case .queued(let position): return position > 1 ? "Queued · \(position - 1) ahead" : "Starting"
        case .separating(_, _, let stage):
            switch stage {
            case "loading": return "Loading model"
            case "writing": return "Saving"
            default: return "Separating"
            }
        case .downloading: return "Saving"
        case .loading: return "Loading stems"
        default: return ""
        }
    }

    /// "~1:20 left", nil while the agent can't tell yet.
    var etaText: String? {
        guard case .separating(_, let eta?, _) = self, eta.isFinite, eta >= 0 else { return nil }
        let s = max(1, Int(eta.rounded()))
        return String(format: "~%d:%02d left", s / 60, s % 60)
    }

    /// Lanes are shown (skeleton or real) in these states; the rest are a single message line.
    var showsLanes: Bool { isWorking || self == .ready }
}

extension StemLane {
    /// Fader readout: "0.0", "+3.5", "−6.0", "−∞".
    static func dbText(_ volume: Double) -> String {
        guard volume > 0.0001 else { return "−∞" }
        let db = 20 * log10(volume)
        if abs(db) < 0.05 { return "0.0" }
        return (db > 0 ? "+" : "−") + String(format: "%.1f", abs(db))
    }
}

// MARK: - Drawer

/// Stems drawer: "Separate stems" → progress with skeleton lanes → one lane per stem, like a tiny DAW.
/// Lanes are time-aligned with the main waveform (same column grid), share its playhead and seek on click.
struct StemLanesView: View {
    let state: StemsState
    let lanes: [StemLane]
    let progress: Double
    let hasTrack: Bool
    let columns: StemLaneColumns
    var actions = StemLaneActions()
    var engine: EngineStartState = .idle
    /// The track's sections (from the cue flags above), tinted behind the lanes so the arrangement reads
    /// across stems.
    var sections: [WaveformSection] = []
    /// Bar grid for the ruler under the lanes (bar numbers live here, not on the main waveform).
    var grid: BeatGrid? = nil
    var duration: Double = 0
    /// MIDI from the drums / bass stems (chip on those lanes).
    var midi: MidiState = .unavailable
    var midiPhase: String? = nil
    var midiFailure: String? = nil
    /// What the analyzer listens to (empty = off) and its frames; a nil feed hides the analyzer toggles.
    var analyzerTargets: [AnalyzerTarget] = []
    var analyzerFeed: AnalyzerFeed? = nil
    /// The lane whose MIDI is shown under the lanes (instead of the analyzer).
    var midiViewer: StemKind? = nil
    var viewport: StemViewport
    var folded: Set<StemKind>
    var selection: Range<Double>?
    var activeLoop: Range<Double>?

    static let rulerHeight: CGFloat = 14

    /// How many lanes have been revealed (they come in one by one when separation finishes).
    @State private var revealed: Int
    @State private var revealGeneration = 0
    @Binding private var selectedKinds: Set<StemKind>

    private func select(_ kind: StemKind) {
        selectedKinds = StemSelection.clicked(kind, in: selectedKinds, adding: NSEvent.modifierFlags.contains(.shift))
    }

    /// Selection is independent of gain and routing. Clicking the time ruler only seeks.
    private func selectLane(at y: CGFloat) {
        var top = StemLaneMetrics.globalRowHeight + StemLaneMetrics.spacing
        for lane in lanes {
            let bottom = top + (folded.contains(lane.kind) ? StemLaneMetrics.foldedHeight : StemLaneMetrics.laneHeight)
            if (top..<bottom).contains(y) {
                select(lane.kind)
                return
            }
            top = bottom + StemLaneMetrics.spacing
        }
    }

    init(state: StemsState, lanes: [StemLane], progress: Double, hasTrack: Bool, columns: StemLaneColumns,
         actions: StemLaneActions = StemLaneActions(), engine: EngineStartState = .idle,
         sections: [WaveformSection] = [], grid: BeatGrid? = nil, duration: Double = 0,
         midi: MidiState = .unavailable, midiPhase: String? = nil, midiFailure: String? = nil, analyzerTargets: [AnalyzerTarget] = [], analyzerFeed: AnalyzerFeed? = nil,
         midiViewer: StemKind? = nil, viewport: StemViewport = .init(), folded: Set<StemKind> = [],
         selection: Range<Double>? = nil, activeLoop: Range<Double>? = nil,
         selectedKinds: Binding<Set<StemKind>> = .constant([])) {
        _selectedKinds = selectedKinds
        self.viewport = viewport
        self.folded = folded
        self.selection = selection
        self.activeLoop = activeLoop
        self.engine = engine
        self.midi = midi
        self.midiPhase = midiPhase
        self.midiFailure = midiFailure
        self.analyzerTargets = analyzerTargets
        self.analyzerFeed = analyzerFeed
        self.midiViewer = midiViewer
        self.sections = sections
        self.grid = grid
        self.duration = duration
        self.state = state
        self.lanes = lanes
        self.progress = progress
        self.hasTrack = hasTrack
        self.columns = columns
        self.actions = actions
        // Opening the drawer on a ready track: lanes are simply there (the drawer has its own entrance).
        _revealed = State(initialValue: state == .ready ? lanes.count : 0)
    }

    static func contentHeight(state: StemsState, lanes: [StemLane], hasGrid: Bool = false) -> CGFloat {
        if state == .ready, !lanes.isEmpty {
            return StemLaneMetrics.globalRowHeight + StemLaneMetrics.spacing
                + CGFloat(lanes.count) * StemLaneMetrics.laneHeight + StemLaneMetrics.spacing * CGFloat(lanes.count - 1)
                + (hasGrid ? StemLaneMetrics.spacing + rulerHeight : 0)
        }
        if state.isWorking {
            let n = CGFloat(StemKind.allCases.count)
            return n * StemLaneMetrics.laneHeight + (n - 1) * StemLaneMetrics.spacing
        }
        return StemLaneMetrics.messageHeight
    }

    static func panelHeight(state: StemsState, lanes: [StemLane], hasGrid: Bool = false) -> CGFloat {
        InspectorDrawer.chromeHeight + contentHeight(state: state, lanes: lanes, hasGrid: hasGrid)
    }

    var body: some View {
        Group {
            if state.showsLanes && (state != .ready || !lanes.isEmpty) {
                laneStack
            } else {
                message
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onChange(of: RevealKey(ready: state == .ready, kinds: lanes.map(\.kind))) { key in reveal(key) }
    }

    // MARK: Lanes

    /// Slots: the real lanes once known (skeletons until revealed), six skeletons while separating.
    private var laneStack: some View {
        let ready = state == .ready && !lanes.isEmpty
        let anySolo = lanes.contains { $0.isSoloed }
        return laneRows(ready: ready, anySolo: anySolo)
    }

    private func laneRows(ready: Bool, anySolo: Bool) -> some View {
        let layout = StemClipLayout(grid: grid, duration: duration, markers: sections.map(\.start))
        return VStack(spacing: StemLaneMetrics.spacing) {
            if ready {
                StemGlobalRow(trackCount: lanes.count, progress: progress, allMuted: lanes.allSatisfy(\.isMuted), anySolo: anySolo, sections: sections, viewport: viewport, activeLoop: activeLoop,
                              columns: columns, actions: actions,
                              analyzerOn: analyzerFeed == nil ? nil : analyzerTargets.contains(.mix),
                              midiPhase: midiPhase, midiFailure: midiFailure)
                ForEach(Array(lanes.enumerated()), id: \.element.kind) { index, lane in
                    StemLaneRow(lane: lane, index: index, anySolo: anySolo, isRevealed: index < revealed,
                                progress: progress, columns: columns, actions: actions, layout: layout, viewport: viewport, folded: folded.contains(lane.kind), midi: midi,
                                analyzerOn: analyzerFeed == nil ? nil : analyzerTargets.contains(.stem(lane.kind)),
                                isViewingMidi: midiViewer == lane.kind,
                                isSelected: selectedKinds.contains(lane.kind),
                                select: { select(lane.kind) })
                }
                if FeatureFlags.barRuler, let grid, duration > 0 {
                    // Bar numbers under the lanes, on the lanes' time axis (same columns as the waveforms).
                    HStack(spacing: 0) {
                        Color.clear.frame(width: columns.leading)
                        BarRulerOverlay(grid: grid, duration: duration).timeline(viewport)
                        Color.clear.frame(width: columns.trailing)
                    }
                    .frame(height: Self.rulerHeight)
                }
            } else {
                ForEach(Array(StemKind.allCases.enumerated()), id: \.element) { index, kind in
                    StemSkeletonRow(kind: kind, index: index, progress: state.displayProgress,
                                    height: StemLaneMetrics.laneHeight, columns: columns)
                }
            }
        }
        .background {
            if ready {
                SectionBackdrop(sections: sections, columns: columns, viewport: viewport, lines: layout.lines).equatable()
                    .transition(.opacity)
            }
        }
        .overlay {
            if ready {
                PlayheadLayer(progress: progress, columns: columns, onSeek: actions.seek, onSelect: selectLane,
                              viewport: viewport, selection: selection, selectRange: actions.selectRange,
                              loopRange: actions.loopRange, activeLoop: activeLoop,
                              loopLengths: actions.loopLengths, setLoopLength: actions.setLoopLength)
                    .padding(.top, StemLaneMetrics.globalRowHeight)
            }
        }
    }

    private struct RevealKey: Equatable {
        var ready: Bool
        var kinds: [StemKind]
    }

    /// Uses the key's values, not `self`: on macOS 12/13 onChange closures can see the previous view's
    /// properties (the cue flags never revealed because of that).
    private func reveal(_ key: RevealKey) {
        selectedKinds = key.ready ? selectedKinds.intersection(key.kinds) : []
        revealGeneration += 1
        let generation = revealGeneration
        guard key.ready, !key.kinds.isEmpty else {
            revealed = 0
            return
        }
        guard revealed < key.kinds.count else { return }
        if MocaMotion.reduceMotion {
            withAnimation(.easeOut(duration: 0.1)) { revealed = key.kinds.count }
            return
        }
        let start = revealed
        for i in start..<key.kinds.count {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06 + Double(i - start) * MocaMotion.staggerStep * 2) {
                guard generation == revealGeneration else { return }
                withAnimation(.easeOut(duration: 0.36)) { revealed = max(revealed, i + 1) }
            }
        }
    }

    @ViewBuilder
    private var message: some View {
        if state == .ready {
            Text("No audible stems detected")
                .font(.system(size: 12)).foregroundColor(MocaTheme.secondaryText)
                .frame(maxWidth: .infinity).frame(height: StemLaneMetrics.messageHeight)
        } else {
            StemPrompt(state: state, hasTrack: hasTrack, engine: engine, actions: actions)
        }
    }
}

// MARK: - Header accessory

/// Header row content, on the lanes' grid: progress while working, audition state and reset when relevant.
struct StemsHeaderAccessory: View {
    let state: StemsState
    let modelName: String?
    let isMixDirty: Bool
    let audition: StudioAudition?
    var proposalAudition: Bool? = nil
    var studioPhase: String? = nil
    let trailingWidth: CGFloat
    let onCancel: () -> Void
    let onReset: () -> Void

    private var monitorLabel: String? {
        if let proposalAudition { return proposalAudition ? "B · Proposal" : "A · Guide" }
        switch audition {
        case .stem(let kind): return "A · " + kind.title
        case .midi(let kind): return "B · " + kind.title + " MIDI"
        case nil: return nil
        }
    }

    var body: some View {
        HStack(spacing: MocaSpace.s) {
            if state.isWorking {
                working
            } else if state == .ready {
                ready
            }
        }
        .frame(height: 24)
        .animation(MocaMotion.state, value: state.isWorking)
    }

    @ViewBuilder
    private var working: some View {
        Text(studioPhase ?? state.stageLabel)
            .font(.system(size: 10, weight: .medium))
            .foregroundColor(.ink.opacity(0.72))
            .lineLimit(1)
            .fixedSize()
        StemProgressBar(progress: studioPhase == nil ? state.displayProgress : nil)
            .frame(minWidth: 40, maxWidth: .infinity, minHeight: 4, maxHeight: 4)
        if studioPhase == nil, let p = state.displayProgress {
            Text("\(Int((p * 100).rounded(.down)))%")
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundColor(.ink.opacity(0.92))
                .monospacedDigit()
                .fixedSize()
        }
        if studioPhase == nil, let eta = state.etaText {
            Text(eta)
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .foregroundColor(.ink.opacity(0.5))
                .fixedSize()
        }
        QuietButton(title: "Cancel", icon: "stop.fill", action: onCancel)
            .help("Stop following the separation (the agent finishes it in the background)")
    }

    @ViewBuilder
    private var ready: some View {
        if let monitorLabel {
            HStack(spacing: 4) {
                Circle().fill(Color.accentColor).frame(width: 5, height: 5)
                Text(monitorLabel)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(.ink.opacity(0.72))
            }
            .lineLimit(1)
        }
        if isMixDirty {
            QuietButton(title: "Reset", icon: "arrow.counterclockwise", action: onReset, iconOnly: true)
                .help("Reset mix: unmute, unsolo and set every fader back to 0 dB")
                .transition(.opacity)
        }
    }
}

// MARK: - Pieces

// MARK: - Separation prompt

enum StemPromptAction: String {
    case open = "Open track"
    case generate = "Generate stems"
    case start = "Start engine"
    case starting = "Starting…"
    case retry = "Retry"

    static func resolve(_ state: StemsState, track: Bool, engine: EngineStartState) -> Self? {
        guard !state.showsLanes, state != .unavailable else { return nil }
        guard track else { return .open }
        switch state {
        case .offline: return engine == .starting ? .starting : .start
        case .failed: return .retry
        default: return .generate
        }
    }

    var symbol: String {
        switch self {
        case .open: return "folder"
        case .start, .starting: return "power"
        case .retry: return "arrow.clockwise"
        case .generate: return "waveform"
        }
    }
}

private struct StemPrompt: View {
    let state: StemsState
    let hasTrack: Bool
    let engine: EngineStartState
    let actions: StemLaneActions
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var action: StemPromptAction? {
        StemPromptAction.resolve(state, track: hasTrack, engine: engine)
    }

    private var copy: (title: String, detail: String) {
        if state == .unavailable { return ("Stems unavailable", "Separation is unavailable in this build.") }
        if !hasTrack { return ("Open a track to get started", "Separate vocals, drums, bass and more.") }
        switch state {
        case .failed(let reason): return ("Couldn’t separate this track", reason)
        case .offline:
            switch engine {
            case .idle: return ("Start the stems engine", "Separation will start automatically on this Mac.")
            case .starting: return ("Starting the stems engine", "Keep listening while the model loads.")
            case .notInstalled: return ("Engine setup required", "Run tools/install-mocawave-agent.sh on this Mac.")
            case .failed: return ("Couldn’t start the engine", "Check dj-stack/agent/agent.log for details.")
            }
        default: return ("Isolate vocals and instruments", "Solo, mix and export up to six stems.")
        }
    }

    var body: some View {
        GeometryReader { space in
            HStack(spacing: 16) {
                if space.size.width >= 540 {
                    artwork.frame(width: 86, height: 50)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(copy.title).font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.ink.opacity(0.94)).lineLimit(1)
                    Text(copy.detail).font(.system(size: 12))
                        .foregroundColor(MocaTheme.secondaryText).lineLimit(2)
                        .truncationMode(.middle).help(copy.detail)
                }
                Spacer(minLength: 0)
                if action == .generate && space.size.width >= 730 {
                    Label("BS-RoFormer · On this Mac", systemImage: "desktopcomputer")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.ink.opacity(0.58)).fixedSize()
                }
                if let action { button(action) }
            }
            .padding(.leading, 7)
            .frame(width: space.size.width, height: space.size.height)
        }
        .animation(reduceMotion ? nil : MocaMotion.state, value: hovered)
    }

    private func button(_ action: StemPromptAction) -> some View {
        Button {
            switch action {
            case .open: actions.openTrack()
            case .generate, .retry: actions.separate()
            case .start: actions.startEngine()
            case .starting: break
            }
        } label: {
            HStack(spacing: 7) {
                if action == .starting {
                    ProgressView().controlSize(.mini).colorScheme(.light)
                } else {
                    Image(systemName: action.symbol)
                }
                Text(action.rawValue)
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundColor(Color.tone(0.09))
            .padding(.horizontal, 16).frame(height: 34)
            .background(Capsule().fill(Color.ink.opacity(hovered ? 1 : 0.91)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain).fixedSize()
        .disabled(action == .starting)
        .onHover { hovered = $0 }
        .help(action == .generate ? "Separate vocals, drums, bass, guitar, piano and other audio on this Mac" : action.rawValue)
    }

    // Three stylized lanes, deliberately independent of the track's waveform.
    private var artwork: some View {
        Canvas { context, size in
            let lanes: [(Color, [CGFloat])] = [
                (MocaTheme.Stem.vocals, [2,3,6,9,5,4,7,11,8,4,2,2,5,9,12,8,6,3,6,9,5,3,2,2]),
                (MocaTheme.Stem.drums, [2,10,6,3,2,2,2,10,5,3,2,3,2,11,6,3,2,2,3,10,6,3,2,2]),
                (MocaTheme.Stem.bass, [2,3,6,10,11,10,8,6,4,2,2,3,6,8,9,10,9,8,6,4,3,2,2,2])
            ]
            for (row, lane) in lanes.enumerated() {
                let center = size.height / 2 + CGFloat(row - 1) * (hovered && !reduceMotion ? 17 : 15)
                for (i, h) in lane.1.enumerated() {
                    let bar = CGRect(x: CGFloat(i) * 3.6, y: center - h / 2, width: 2.1, height: h)
                    context.fill(Path(roundedRect: bar, cornerRadius: 1), with: .color(lane.0))
                }
            }
        }
        .background(RadialGradient(colors: [MocaTheme.Stem.bass.opacity(0.12), .clear],
                                   center: .center, startRadius: 0, endRadius: 62).padding(-28))
        .accessibilityHidden(true)
    }
}

/// Small text button for secondary actions in the drawer (Cancel, Retry, Reset).
struct QuietButton: View {
    let title: String
    let icon: String
    let action: () -> Void
    var iconOnly = false
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 7, weight: .bold))
                if !iconOnly { Text(title).font(.system(size: 9, weight: .medium)) }
            }
            .foregroundColor(.ink.opacity(hovered ? 0.95 : 0.66))
            .padding(.horizontal, 7)
            .frame(height: 16)
            .background(Capsule().fill(Color.ink.opacity(hovered ? 0.12 : 0.06)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .fixedSize()
        .accessibilityLabel(title)
    }
}

/// A movement that repeats while something waits, read from the clock. A repeating `withAnimation` would also catch
/// whatever else moves in the same update, like the mascot while the window resizes, and repeat that for ever.
struct MocaSweep<Content: View>: View {
    var paused = false
    @ViewBuilder let content: (_ seconds: Double) -> Content

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: paused || MocaMotion.reduceMotion)) { time in
            content(paused || MocaMotion.reduceMotion ? 0 : time.date.timeIntervalSinceReferenceDate)
        }
    }
}

/// Thin progress bar; indeterminate (nil) shows a sliding highlight instead.
struct StemProgressBar: View {
    let progress: Double?

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.ink.opacity(0.1))
                if let progress {
                    Capsule()
                        .fill(Color.accentColor)
                        .frame(width: max(geo.size.height, geo.size.width * progress))
                        .animation(.linear(duration: 1), value: progress)   // the agent reports ~1×/s: glide
                } else {
                    MocaSweep { seconds in
                        Capsule()
                            .fill(Color.accentColor.opacity(0.7))
                            .frame(width: geo.size.width * 0.25)
                            .offset(x: geo.size.width * 0.75 * (0.5 - 0.5 * cos(seconds / 0.9 * .pi)))
                    }
                }
            }
            .clipShape(Capsule())
        }
        .accessibilityElement()
        .accessibilityLabel("Separation progress")
        .accessibilityValue(progress.map { "\(Int($0 * 100)) percent" } ?? "waiting")
    }
}

/// A lane while the stems don't exist yet: name, empty well, and the separation sweeping left to right
/// (the separator walks the track in time order, so the fill is literally where it is).
struct StemSkeletonRow: View {
    let kind: StemKind
    let index: Int
    let progress: Double?
    let height: CGFloat
    let columns: StemLaneColumns

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 3) {
                Image(systemName: kind.symbol).font(.system(size: 8, weight: .semibold))
                    .foregroundColor(kind.color.opacity(0.55))
                    .frame(width: 10)
                Text(kind.title).font(.system(size: 8, weight: .semibold, design: .monospaced))
                    .foregroundColor(.ink.opacity(0.32))
            }
            .frame(width: columns.leading, alignment: .leading)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 4).fill(Color.ink.opacity(0.035))
                    if let progress {
                        // Done part tinted, with a bright write head where the separator is.
                        ZStack(alignment: .trailing) {
                            LinearGradient(colors: [kind.color.opacity(0.03), kind.color.opacity(0.14)],
                                           startPoint: .leading, endPoint: .trailing)
                            Rectangle().fill(kind.color.opacity(0.75)).frame(width: 1.5)
                        }
                        .frame(width: max(geo.size.width * progress, 1.5))
                        .animation(.linear(duration: 1), value: progress)
                    }
                    if !MocaMotion.reduceMotion {
                        // Diagonal sweep: each lane a beat after the one above.
                        MocaSweep { seconds in
                            LinearGradient(colors: [.clear, Color.ink.opacity(0.07), .clear],
                                           startPoint: .leading, endPoint: .trailing)
                                .frame(width: 90)
                                .offset(x: -90 + (geo.size.width + 90) * (seconds / 1.6 - Double(index) * 0.05).truncatingRemainder(dividingBy: 1))
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 4))
            }

            HStack(spacing: 0) {
                Spacer(minLength: 8)
                Capsule().fill(Color.ink.opacity(0.08)).frame(height: 3)
            }
            .frame(width: columns.trailing)
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// One stem, DAW-style: track header on the left (name, M/S, fader + dB), its waveform to the right
/// (played part full colour). Drag the name into Ableton/Finder to get the stem as a WAV with the tempo.
struct StemLaneRow: View {
    let lane: StemLane
    let index: Int
    let anySolo: Bool
    let isRevealed: Bool
    let progress: Double
    let columns: StemLaneColumns
    let actions: StemLaneActions
    let layout: StemClipLayout
    let viewport: StemViewport
    let folded: Bool
    var midi: MidiState = .unavailable
    /// Analyzer toggle state; nil hides the toggle (feature off).
    var analyzerOn: Bool? = nil
    /// This lane's MIDI is open in the slot under the lanes.
    var isViewingMidi = false
    var isSelected = false
    var select: () -> Void = {}
    @State private var hovered = false

    private var tint: Color { lane.kind.color }

    private var isAudible: Bool { lane.gain(anySolo: anySolo) > 0 }
    private var height: CGFloat { folded ? StemLaneMetrics.foldedHeight : StemLaneMetrics.laneHeight }

    var body: some View {
        HStack(spacing: 0) {
            header
                .padding(.horizontal, MocaSpace.s)
                .frame(width: columns.leading - StemLaneMetrics.headerGap, height: height, alignment: .leading)
                .contentShape(Rectangle())
                .simultaneousGesture(TapGesture().onEnded { select() })
                .onHover { hovered = $0 }
            Color.clear.frame(width: StemLaneMetrics.headerGap)
            waveform.timeline(viewport)
        }
        .frame(height: height)
        .background(Rectangle()
            .fill(isSelected ? lane.kind.color.opacity(0.20) : Color.ink.opacity(hovered ? 0.035 : 0)))
        .overlay(alignment: .bottom) {
            LanePalette.divider.frame(height: 1).allowsHitTesting(false)
        }
        .overlay {
            Rectangle().strokeBorder(isSelected ? lane.kind.color.opacity(0.85) : .clear, lineWidth: 1)
                .allowsHitTesting(false)
        }
        .animation(MocaMotion.state, value: isSelected)
        .contextMenu { fileMenu }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(lane.kind.rawValue)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityAction(named: "Select track") { select() }
    }

    @ViewBuilder
    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 3) {
                Button { actions.fold(lane.kind) } label: {
                    Image(systemName: folded ? "chevron.right" : "chevron.down")
                        .font(.system(size: 8, weight: .bold)).foregroundColor(.secondary)
                        .frame(width: 12, height: 20).contentShape(Rectangle())
                }.buttonStyle(.plain).help(folded ? "Expand channel" : "Collapse channel")
                dragHandle.layoutPriority(1)
                Spacer(minLength: 1)
                if lane.kind == .vocals, midi.set?.manifest.parts["vocals"] != nil {
                    Button { actions.toggleMidiViewer(.vocals) } label: {
                        Text("PITCH").font(.system(size: 8, weight: .bold, design: .monospaced))
                            .foregroundColor(.black).frame(width: 42, height: 16)
                            .background(Capsule().fill(tint))
                            .overlay(Capsule().stroke(isViewingMidi ? Color.ink : .clear))
                    }.buttonStyle(.plain).help("Vocal pitch (P) · Drag to export vocal MIDI")
                    .onDrag {
                        guard let file = midi.set?.midiURL(for: "vocals") else { return NSItemProvider() }
                        return NSItemProvider(object: file as NSURL)
                    }
                } else if midi != .unavailable, MidiState.supports(lane.kind) {
                    MidiChip(kind: lane.kind, state: midi, onMake: { actions.makeMidi() },
                             isViewing: isViewingMidi, onView: { actions.toggleMidiViewer(lane.kind) })
                        .scaleEffect(1.15)
                        .frame(width: 48, height: 22)
                }
                if let analyzerOn {
                    AnalyzerToggle(isOn: analyzerOn, color: lane.kind.color,
                                   help: analyzerOn ? "Close the \(lane.kind.rawValue) analyzer (⇧-click: take it out of the overlay)"
                                       : "Analyze \(lane.kind.rawValue): frequency spectrum, pre-fader (⇧-click: overlay it on the others)") { adding in
                        actions.toggleAnalyzer(.stem(lane.kind), adding)
                    }
                    .scaleEffect(1.3)
                    .frame(width: 24, height: 22)
                }
                toggles
            }
            if !folded {
                HStack(spacing: 6) {
                    fader
                    Text(StemLane.dbText(lane.volume) + " dB")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundColor(lane.volume == 1 ? MocaTheme.secondaryText : .ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(width: 57, alignment: .trailing)
                }
            }
        }
    }

    /// The track name is the grip you drag into a DAW (or Finder).
    private var dragHandle: some View {
        StemDragHandle(kind: lane.kind, isAudible: isAudible, isSelected: isSelected,
                       exportFile: actions.exportFile)
    }

    private var fader: some View {
        StemFader(volume: lane.volume, color: tint, isAudible: isAudible) {
            actions.setVolume(lane.kind, $0)
        }
    }

    @ViewBuilder
    private var fileMenu: some View {
        Button("Copy \(lane.kind.rawValue.capitalized) as File (paste in Finder)") {
            guard let url = actions.exportFile(lane.kind) else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([url as NSURL])
        }
        Button("Show \(lane.kind.rawValue.capitalized) in Finder") {
            guard let url = actions.exportFile(lane.kind) else { return }
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    private var toggles: some View {
        HStack(spacing: 3) {
            MixToggle(letter: "M", isOn: lane.isMuted, color: MocaTheme.Mix.mute,
                      help: "Mute \(lane.kind.rawValue) (\(index + 1))") { _ in actions.toggleMute(lane.kind) }
            MixToggle(letter: "S", isOn: lane.isSoloed, color: MocaTheme.Mix.solo,
                      help: "Solo \(lane.kind.rawValue) (⌥-click: solo only this)") { exclusive in
                actions.toggleSolo(lane.kind, exclusive)
            }
        }
    }

    private var waveform: some View {
        ZStack {
            StemWaveformCanvas(peaks: lane.peaks, layout: layout, color: unplayedColor).equatable()
            StemWaveformCanvas(peaks: lane.peaks, layout: layout, color: playedColor).equatable()
                .mask(alignment: .leading) {
                    GeometryReader { geo in
                        Rectangle().frame(width: geo.size.width * min(max(progress, 0), 1))
                    }
                }
        }
        .padding(.vertical, 2)
        .mask(alignment: .leading) {
            // Reveal: a left-to-right wipe, like the lane being written.
            Rectangle().scaleEffect(x: isRevealed ? 1 : 0.001, anchor: .leading)
        }
        .opacity(isRevealed ? 1 : 0)
        .clipped()
        .animation(MocaMotion.state, value: isAudible)
    }

    private var playedColor: Color { tint.opacity(isAudible ? (isSelected ? 1 : 0.89) : 0.36) }
    private var unplayedColor: Color { tint.opacity(isAudible ? (isSelected ? 0.82 : 0.65) : 0.23) }
}

/// M / S buttons. ⌥-click passes `exclusive = true` (solo only this lane).
struct MixToggle: View {
    let letter: String
    let isOn: Bool
    let color: Color
    let help: String
    let action: (_ exclusive: Bool) -> Void
    @State private var hovered = false

    var body: some View {
        Button {
            action(NSEvent.modifierFlags.contains(.option))
        } label: {
            Text(letter)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(isOn ? .black.opacity(0.88) : hovered ? .ink : MocaTheme.secondaryText)
                .frame(width: 25, height: 22)
                .background(Capsule().fill(isOn ? color : LanePalette.rail.opacity(hovered ? 0.95 : 0.38)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(MocaMotion.state, value: isOn)
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Compact horizontal fader, 0…1.5 (unity at 2/3 with a detent). Drag is relative (no jump on click);
/// double-click resets to unity.
struct StemFader: View {
    let volume: Double
    let color: Color
    let isAudible: Bool
    let onChange: (Double) -> Void

    @State private var dragStart: Double?
    @State private var hovered = false

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let thumbW: CGFloat = 6
            let x = CGFloat(volume / StemLaneMetrics.maxVolume) * (w - thumbW)
            let unityX = CGFloat(1 / StemLaneMetrics.maxVolume) * (w - thumbW) + thumbW / 2
            ZStack(alignment: .leading) {
                Capsule().fill(LanePalette.rail).frame(height: 3)
                Capsule().fill((isAudible ? color : Color.ink).opacity(isAudible ? 1 : 0.25))
                    .frame(width: max(x + thumbW / 2, 0), height: 3)
                Rectangle().fill(Color.ink.opacity(0.35))
                    .frame(width: 1, height: 8)
                    .offset(x: unityX - 0.5)
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color.ink.opacity(hovered || dragStart != nil ? 1 : 0.86))
                    .frame(width: thumbW, height: 14)
                    .shadow(color: .black.opacity(0.4), radius: 1, y: 0.5)
                    .offset(x: x)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        let start = dragStart ?? volume
                        if dragStart == nil { dragStart = start }
                        var v = start + Double(value.translation.width / max(w - thumbW, 1)) * StemLaneMetrics.maxVolume
                        v = min(max(v, 0), StemLaneMetrics.maxVolume)
                        if abs(v - 1) < StemLaneMetrics.unityDetent { v = 1 }
                        onChange(v)
                    }
                    .onEnded { _ in dragStart = nil }
            )
            .simultaneousGesture(TapGesture(count: 2).onEnded { onChange(1) })
        }
        .frame(height: 20)
        .onHover { hovered = $0 }
        .help("Volume \(StemLane.dbText(volume)) dB · double-click for 0 dB")
        .accessibilityElement()
        .accessibilityLabel("Volume")
        .accessibilityValue("\(StemLane.dbText(volume)) decibels")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onChange(min(volume + 0.05, StemLaneMetrics.maxVolume))
            case .decrement: onChange(max(volume - 0.05, 0))
            @unknown default: break
            }
        }
    }
}

/// Display-only ranges in normalized source time. No audio or cue edits.
struct StemClipLayout: Equatable {
    let duration: Double
    let gap: Double
    let cuts: [Double]
    let lines: [Double]

    init(grid: BeatGrid?, duration: Double, markers: [Double]) {
        self.duration = duration
        let sections = Set(markers.filter { $0 > 0 && $0 < 1 })
        guard let grid, duration > 0, duration.isFinite, grid.barPeriod.isFinite,
              grid.barPeriod > 0, grid.downbeat.isFinite else {
            gap = 1
            cuts = sections.sorted()
            lines = []
            return
        }
        gap = grid.barPeriod / 2
        let bars = BarRulerOverlay.bars(grid: grid, duration: duration)
        var boundaries = sections
        var guides: [Double] = []
        for bar in bars where bar.time > 0 && (bar.number - 1).isMultiple(of: 4) {
            let x = bar.time / duration
            guard !sections.contains(where: { abs($0 - x) * duration < grid.barPeriod }) else { continue }
            guides.append(x)
            if (bar.number - 1).isMultiple(of: 8) { boundaries.insert(x) }
        }
        lines = guides
        cuts = boundaries.sorted()
    }

    static func regions(peaks: [Float], duration: Double, cuts: [Double], gap: Double) -> [Range<Double>] {
        guard let peak = peaks.max(), peak > 0 else { return [] }
        let threshold = peak * 0.025
        let count = Double(peaks.count)
        var spans: [Range<Double>] = []
        var first: Int?
        var last = -1
        func appendRun(_ start: Int, _ end: Int) {
            var lower = Double(start) / count
            let upper = Double(end) / count
            for cut in cuts where cut > lower && cut < upper {
                spans.append(lower..<cut)
                lower = cut
            }
            spans.append(lower..<upper)
        }
        for i in peaks.indices where peaks[i] >= threshold {
            if let start = first, Double(i - last - 1) * duration / count >= gap {
                appendRun(start, last + 1)
                first = nil
            }
            if first == nil { first = i }
            last = i
        }
        if let first { appendRun(first, last + 1) }
        return spans
    }
}

/// The played layer is masked in the parent, keeping this drawing independent of the playhead.
struct StemWaveformCanvas: View, Equatable {
    let peaks: [Float]
    let layout: StemClipLayout
    let color: Color

    var body: some View {
        Canvas { context, size in
            guard !peaks.isEmpty, size.width > 0 else { return }
            let regions = StemClipLayout.regions(peaks: peaks, duration: layout.duration,
                                                 cuts: layout.cuts, gap: layout.gap)
            let count = max(1, Int(size.width / 2))
            let step = size.width / CGFloat(count)
            let bars = Self.resample(peaks, to: count)
            var blocks = Path(), edges = Path(), wave = Path()
            for span in regions {
                let start = span.lowerBound * size.width
                let width = (span.upperBound - span.lowerBound) * size.width
                let inset = min(0.85, width * 0.12)
                let rect = CGRect(x: start + inset, y: 0, width: width - inset * 2, height: size.height)
                blocks.addRect(rect)
                edges.addRect(CGRect(x: rect.minX, y: 0, width: rect.width, height: 2))
                let lo = max(0, Int(rect.minX / step))
                let hi = min(count, Int(ceil(rect.maxX / step)))
                for i in lo..<hi where bars[i] > 0 {
                    let x = max(rect.minX, CGFloat(i) * step)
                    let w = min(step * 0.72, rect.maxX - x)
                    let h = max(1, CGFloat(bars[i]) * (size.height - 12))
                    wave.addRect(CGRect(x: x, y: (size.height - h) / 2 + 1, width: w, height: h))
                }
            }
            context.fill(blocks, with: .color(color.opacity(0.17)))
            context.stroke(blocks, with: .color(color.opacity(0.38)), lineWidth: 0.75)
            context.fill(edges, with: .color(color.opacity(0.86)))
            context.fill(wave, with: .color(color))
        }
    }

    /// Max per bucket (down) or linear (up).
    static func resample(_ values: [Float], to count: Int) -> [Float] {
        guard !values.isEmpty, count > 0 else { return [] }
        if values.count == count { return values }
        if values.count < count {
            let scale = Double(values.count - 1) / Double(max(count - 1, 1))
            return (0..<count).map { i in
                let p = Double(i) * scale
                let lo = Int(p), hi = min(lo + 1, values.count - 1)
                return values[lo] + (values[hi] - values[lo]) * Float(p - Double(lo))
            }
        }
        let bucket = Double(values.count) / Double(count)
        return (0..<count).map { i in
            let start = Int(Double(i) * bucket)
            let end = min(max(start + 1, Int(Double(i + 1) * bucket)), values.count)
            var m: Float = 0
            for j in start..<end where values[j] > m { m = values[j] }
            return m
        }
    }
}

/// Shared playhead over every lane's waveform column, plus click / drag to seek and a hover line.
private struct PlayheadLayer: View {
    let progress: Double
    let columns: StemLaneColumns
    let onSeek: (Double) -> Void
    let onSelect: (CGFloat) -> Void
    let viewport: StemViewport
    let selection: Range<Double>?
    let selectRange: (Range<Double>?) -> Void
    let loopRange: (Range<Double>) -> Void
    let activeLoop: Range<Double>?
    let loopLengths: [Int: Range<Double>]
    let setLoopLength: (Int) -> Void
    @State private var dragRange: Range<Double>?
    @State private var hoverX: CGFloat?

    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: columns.leading).frame(width: columns.leading).allowsHitTesting(false)
            GeometryReader { geo in
                let w = max(geo.size.width, 1)
                ZStack(alignment: .topLeading) {
                    if let range = activeLoop {
                        let start = viewport.local(range.lowerBound)
                        let end = viewport.local(range.upperBound)
                        Rectangle().fill(Color.accentColor.opacity(0.21))
                            .overlay(Rectangle().stroke(Color.accentColor, lineWidth: 1))
                            .frame(width: (end - start) * w).offset(x: start * w)
                    }
                    if let range = dragRange ?? selection, range != activeLoop {
                        let start = viewport.local(range.lowerBound)
                        let end = viewport.local(range.upperBound)
                        Rectangle().fill(Color.accentColor.opacity(0.10))
                            .overlay(Rectangle().stroke(Color.accentColor.opacity(0.5), lineWidth: 1))
                            .frame(width: (end - start) * w).offset(x: start * w)
                    }
                    if let hoverX {
                        Rectangle().fill(Color.ink.opacity(0.22)).frame(width: 1).offset(x: hoverX)
                    }
                    Rectangle().fill(Color.ink.opacity(0.9)).frame(width: 1)
                        .shadow(color: .black.opacity(0.5), radius: 1)
                        .offset(x: w * viewport.local(progress) - 0.5)
                    MouseTrackingView(onMove: { hoverX = min(max($0, 0), w) }, onExit: { hoverX = nil })
                }
                .frame(width: w, height: geo.size.height, alignment: .topLeading)
                .contentShape(Rectangle())
                .clipped()
                .contextMenu {
                    if activeLoop != nil {
                        StemLoopLengthMenu(ranges: loopLengths, select: setLoopLength)
                    }
                }
                .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                    let a = viewport.source(value.startLocation.x / w)
                    let b = viewport.source(value.location.x / w)
                    if abs(value.translation.width) >= 3 { dragRange = min(a,b)..<max(a,b) }
                }.onEnded { value in
                    onSelect(value.startLocation.y + StemLaneMetrics.globalRowHeight)
                    if let range = dragRange, abs(value.translation.width) >= 3 {
                        if NSEvent.modifierFlags.contains(.option) {
                            loopRange(range)
                        } else {
                            selectRange(range)
                        }
                    } else if !NSEvent.modifierFlags.contains(.shift) {
                        onSeek(viewport.source(value.location.x / w))
                    }
                    dragRange = nil
                })
            }
            Spacer(minLength: columns.trailing).frame(width: columns.trailing).allowsHitTesting(false)
        }
        .accessibilityHidden(true)
    }
}


/// Thin section locators. Clip fills belong exclusively to their channels.
struct SectionBackdrop: View, Equatable {
    let sections: [WaveformSection]
    let columns: StemLaneColumns
    let viewport: StemViewport
    let lines: [Double]

    static let lineOpacity = 0.52

    var body: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: columns.leading)
            Canvas { context, size in
                for section in sections {
                    let x0 = size.width * CGFloat(min(max(section.start, 0), 1))
                    context.fill(Path(CGRect(x: x0, y: 0, width: 1, height: size.height)),
                                 with: .color(section.color.opacity(Self.lineOpacity)))
                }
                for position in lines {
                    let x = position * size.width
                    context.fill(Path(CGRect(x: x, y: StemLaneMetrics.globalRowHeight, width: 0.7,
                                             height: size.height - StemLaneMetrics.globalRowHeight)),
                                 with: .color(.ink.opacity(0.13)))
                }
            }
            .timeline(viewport)
            Color.clear.frame(width: columns.trailing)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}


/// The lane's name as a drag source: drop it in Ableton (or Finder) and the stem arrives as a WAV,
/// aligned with the track and carrying its tempo.
struct StemDragHandle: View {
    let kind: StemKind
    let isAudible: Bool
    let isSelected: Bool
    let exportFile: (StemKind) -> URL?
    var body: some View {
        Text(kind.rawValue.capitalized)
            .font(.system(size: 13, weight: .semibold))
            .foregroundColor(kind.color.opacity(isAudible ? (isSelected ? 1 : 0.94) : 0.55))
            .lineLimit(1)
            .minimumScaleFactor(0.86)
            .padding(.vertical, 3)
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { NSCursor.openHand.push() } else { NSCursor.pop() }
            }
            .onDrag {
                guard let url = exportFile(kind) else { return NSItemProvider() }
                let provider = NSItemProvider(object: url as NSURL)
                provider.suggestedName = url.lastPathComponent
                return provider
            }
            .help("Drag onto Ableton (or Finder): \(kind.rawValue) as a WAV aligned with the track, tempo included. Ableton doesn't paste files from the clipboard, so drag it.")
            .accessibilityLabel("\(kind.rawValue) stem, draggable as a file")
    }
}

/// Top row: ALL M (mute / unmute every lane) and S (solo clear), aligned with the lanes' M/S, and a ruler
/// with the section letters over the lanes.
struct StemGlobalRow: View {
    let trackCount: Int
    let progress: Double
    let allMuted: Bool
    let anySolo: Bool
    let sections: [WaveformSection]
    let viewport: StemViewport
    let activeLoop: Range<Double>?
    let columns: StemLaneColumns
    let actions: StemLaneActions
    /// MIX analyzer toggle state; nil hides it.
    var analyzerOn: Bool? = nil
    var midiPhase: String? = nil
    var midiFailure: String? = nil

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 4) {
                if let midiPhase {
                    Text(midiPhase == "Detecting tempo…" ? "BPM…" : "Starting…")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(MocaTheme.secondaryText)
                        .lineLimit(1)
                        .help(midiPhase)
                        .accessibilityLabel("MIDI: " + midiPhase)
                } else if let midiFailure {
                    Button(action: actions.makeMidi) {
                        Text("MIDI · Retry")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(.orange)
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .help(midiFailure)
                    .accessibilityLabel("Retry MIDI: " + midiFailure)
                } else {
                    Text("TRACKS   /   " + String(format: "%02d", trackCount))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(MocaTheme.secondaryText)
                }
                Spacer(minLength: 4)
                if let analyzerOn {
                    AnalyzerToggle(isOn: analyzerOn, color: AnalyzerTarget.mix.color,
                                   help: analyzerOn ? "Close the mix analyzer" : "Analyze the mix: frequency spectrum (⇧-click: overlay it on the stems)") { adding in
                        actions.toggleAnalyzer(.mix, adding)
                    }
                }
                MixToggle(letter: "M", isOn: allMuted, color: MocaTheme.Mix.mute,
                          help: allMuted ? "Unmute all stems" : "Mute all stems") { _ in actions.muteAll() }
                MixToggle(letter: "S", isOn: anySolo, color: MocaTheme.Mix.solo,
                          help: anySolo ? "Clear solo" : "No stem soloed") { _ in actions.clearSolo() }
                    .disabled(!anySolo)
            }
            .padding(.horizontal, 6)
            .frame(width: columns.leading - StemLaneMetrics.headerGap, alignment: .leading)
            Color.clear.frame(width: StemLaneMetrics.headerGap)
            SectionRuler(sections: sections, progress: progress, viewport: viewport,
                         activeLoop: activeLoop, seek: actions.seek, loopRange: actions.loopRange,
                         loopLengths: actions.loopLengths, setLoopLength: actions.setLoopLength)
                .padding(.trailing, columns.trailing)

        }
        .frame(height: StemLaneMetrics.globalRowHeight)
    }
}

/// Show full cue names where they fit, retaining the compact flag in narrow sections.
private struct SectionRuler: View {
    let sections: [WaveformSection]
    let progress: Double

    let viewport: StemViewport
    let activeLoop: Range<Double>?
    let seek: (Double) -> Void
    let loopRange: (Range<Double>) -> Void
    let loopLengths: [Int: Range<Double>]
    let setLoopLength: (Int) -> Void

    var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            Color.clear.contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onEnded {
                    seek(viewport.source($0.location.x / w))
                })
            ForEach(Array(sections.enumerated()), id: \.offset) { index, section in
                let next = index + 1 < sections.count ? sections[index + 1].start : 1
                // Clip hit regions too, so zoomed labels never intercept mixer controls.
                let left = max(0, viewport.local(section.start)) * w
                let right = min(1, viewport.local(next)) * w
                let width = right - left - 2
                let current = progress >= section.start && progress < next
                let looping = activeLoop.map { abs($0.lowerBound - section.start) < 0.000001 && abs($0.upperBound - next) < 0.000001 } ?? false
                if let label = section.label, width >= 12 {
                    let title = CueKind.allCases.first(where: { $0.letter == label })?.title ?? label
                    Button {
                        loopRange(section.start..<next)
                    } label: {
                        Text(width >= 46 ? title : label)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(.ink.opacity(current ? 1 : 0.93))
                            .lineLimit(1)
                            .padding(.horizontal, width >= 46 ? 6 : 2)
                            .frame(width: width, height: 20, alignment: .leading)
                            .background(section.color.opacity(current ? 0.54 : 0.22))
                            .overlay(alignment: .leading) {
                                Rectangle().fill(section.color).frame(width: 2)
                            }
                            .overlay(alignment: .trailing) {
                                if looping && width > 72 {
                                    Image(systemName: "repeat").font(.system(size: 10, weight: .bold))
                                        .padding(.trailing, 6)
                                }
                            }
                            .overlay(Rectangle().strokeBorder(section.color, lineWidth: looping ? 1 : 0))
                            .frame(height: geo.size.height)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        if let activeLoop, activeLoop.overlaps(section.start..<next) {
                            StemLoopLengthMenu(ranges: loopLengths, select: setLoopLength)
                        }
                    }
                    .help("Loop " + title + " · Click again to stop looping")
                    .accessibilityLabel("Toggle loop for " + title)
                    .accessibilityValue(looping ? "Looping" : "Off")
                    .offset(x: left)
                }
            }
        }
        .clipped()
    }
}

struct StemViewport: Equatable {
    var scale = 1.0
    var start = 0.0
    func local(_ fraction: Double) -> Double { (fraction - start) * scale }
    func source(_ x: Double) -> Double { min(1, max(0, start + min(1, max(0, x)) / scale)) }
    mutating func zoom(_ factor: Double, around center: Double) {
        scale = min(16, max(1, scale * factor))
        start = min(1 - 1 / scale, max(0, center - 0.5 / scale))
    }
    mutating func pan(_ pages: Double) {
        start = min(1 - 1 / scale, max(0, start + pages / scale))
    }
}

/// Compact zoom controls for the timeline, placed over the bottom-right of the stem grid.
struct StemGridZoom: View {
    @Binding var viewport: StemViewport
    let center: Double
    @State private var hovered = false

    var body: some View {
        VStack(spacing: 0) {
            control("plus", title: "Zoom in", disabled: viewport.scale >= 16) {
                viewport.zoom(2, around: center)
            }
            control("arrow.left.and.right", title: "Fit timeline", disabled: false) {
                viewport = .init()
            }
            .contextMenu {
                Button("Pan left") { viewport.pan(-0.75) }
                    .disabled(viewport.start <= 0)
                Button("Pan right") { viewport.pan(0.75) }
                    .disabled(viewport.source(1) >= 1)
            }
            control("minus", title: "Zoom out", disabled: viewport.scale <= 1) {
                viewport.zoom(0.5, around: center)
            }
        }
        .background {
            RoundedRectangle(cornerRadius: 5)
                .fill(Color.tone(0.12).opacity(hovered ? 0.9 : 0.55))
                .allowsHitTesting(false)
        }
        .onHover { hovered = $0 }
        .animation(MocaMotion.state, value: hovered)
    }

    private func control(_ symbol: String, title: String, disabled: Bool,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .semibold))
                .foregroundColor(.ink.opacity(disabled ? 0.24 : (hovered ? 0.95 : 0.55)))
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(title)
        .accessibilityLabel(title)
    }
}

private extension View {
    func timeline(_ viewport: StemViewport) -> some View {
        GeometryReader { geo in
            self.frame(width: geo.size.width * viewport.scale, height: geo.size.height)
                .offset(x: -geo.size.width * viewport.scale * viewport.start)
        }
        .clipped()
    }
}
