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
}

enum StemLaneMetrics {
    static let laneHeight: CGFloat = 64
    /// Track header column (name, M/S, fader + dB), DAW-style on the left.
    static let headerWidth: CGFloat = 216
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
    static let neutral = Color(white: 0.68)
    static let rail = Color.white.opacity(0.22)
    static let divider = Color.white.opacity(0.09)
    static let selected = Color.white.opacity(0.075)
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
    /// What the analyzer listens to (empty = off) and its frames; a nil feed hides the analyzer toggles.
    var analyzerTargets: [AnalyzerTarget] = []
    var analyzerFeed: AnalyzerFeed? = nil
    /// The lane whose MIDI is shown under the lanes (instead of the analyzer).
    var midiViewer: StemKind? = nil

    static let rulerHeight: CGFloat = 14

    /// How many lanes have been revealed (they come in one by one when separation finishes).
    @State private var revealed: Int
    @State private var revealGeneration = 0
    @State private var selectedKind: StemKind?

    /// Selection is independent of gain and routing. Clicking the time ruler only seeks.
    private func selectLane(at y: CGFloat) {
        var top = StemLaneMetrics.globalRowHeight + StemLaneMetrics.spacing
        for lane in lanes {
            let bottom = top + StemLaneMetrics.laneHeight
            if (top..<bottom).contains(y) {
                if selectedKind != lane.kind { selectedKind = lane.kind }
                return
            }
            top = bottom + StemLaneMetrics.spacing
        }
    }

    init(state: StemsState, lanes: [StemLane], progress: Double, hasTrack: Bool, columns: StemLaneColumns,
         actions: StemLaneActions = StemLaneActions(), engine: EngineStartState = .idle,
         sections: [WaveformSection] = [], grid: BeatGrid? = nil, duration: Double = 0,
         midi: MidiState = .unavailable, analyzerTargets: [AnalyzerTarget] = [], analyzerFeed: AnalyzerFeed? = nil,
         midiViewer: StemKind? = nil) {
        self.engine = engine
        self.midi = midi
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

    static func contentHeight(state: StemsState, lanes: [StemLane], hasGrid: Bool = false,
                              hasAnalyzer: Bool = false) -> CGFloat {
        if state == .ready, !lanes.isEmpty {
            return StemLaneMetrics.globalRowHeight + StemLaneMetrics.spacing
                + CGFloat(lanes.count) * StemLaneMetrics.laneHeight + StemLaneMetrics.spacing * CGFloat(lanes.count - 1)
                + (hasGrid ? StemLaneMetrics.spacing + rulerHeight : 0)
                + (hasAnalyzer ? StemLaneMetrics.spacing + AnalyzerPanel.height : 0)
        }
        if state.isWorking {
            let n = CGFloat(StemKind.allCases.count)
            return n * StemLaneMetrics.laneHeight + (n - 1) * StemLaneMetrics.spacing
        }
        return StemLaneMetrics.messageHeight
    }

    static func panelHeight(state: StemsState, lanes: [StemLane], hasGrid: Bool = false,
                            hasAnalyzer: Bool = false) -> CGFloat {
        InspectorDrawer.chromeHeight + contentHeight(state: state, lanes: lanes, hasGrid: hasGrid, hasAnalyzer: hasAnalyzer)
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
        return VStack(spacing: StemLaneMetrics.spacing) {
            laneRows(ready: ready, anySolo: anySolo)
            // The slot under the lanes, on their grid: the MIDI of a lane, or the analyzer.
            if ready, let midiViewer, let set = midi.set {
                MidiViewerPanel(kind: midiViewer, set: set, time: progress * duration)
                    .transition(Self.slotTransition)
            } else if ready, !analyzerTargets.isEmpty, let analyzerFeed {
                AnalyzerPanel(targets: analyzerTargets, feed: analyzerFeed,
                              headerWidth: columns.leading - StemLaneMetrics.headerGap)
                    .transition(Self.slotTransition)
            }
        }
    }

    @ViewBuilder
    private func laneRows(ready: Bool, anySolo: Bool) -> some View {
        VStack(spacing: StemLaneMetrics.spacing) {
            if ready {
                StemGlobalRow(trackCount: lanes.count, progress: progress, allMuted: lanes.allSatisfy(\.isMuted), anySolo: anySolo, sections: sections,
                              columns: columns, actions: actions,
                              analyzerOn: analyzerFeed == nil ? nil : analyzerTargets.contains(.mix))
                ForEach(Array(lanes.enumerated()), id: \.element.kind) { index, lane in
                    StemLaneRow(lane: lane, index: index, anySolo: anySolo, isRevealed: index < revealed,
                                progress: progress, columns: columns, actions: actions, midi: midi,
                                analyzerOn: analyzerFeed == nil ? nil : analyzerTargets.contains(.stem(lane.kind)),
                                isViewingMidi: midiViewer == lane.kind,
                                isSelected: selectedKind == lane.kind || lane.isSoloed ||
                                    analyzerTargets.contains(.stem(lane.kind)) || midiViewer == lane.kind,
                                select: { selectedKind = lane.kind })
                }
                if FeatureFlags.barRuler, let grid, duration > 0 {
                    // Bar numbers under the lanes, on the lanes' time axis (same columns as the waveforms).
                    HStack(spacing: 0) {
                        Color.clear.frame(width: columns.leading)
                        BarRulerOverlay(grid: grid, duration: duration)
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
            if ready, !sections.isEmpty {
                SectionBackdrop(sections: sections, columns: columns)
                    .transition(.opacity)
            }
        }
        .overlay {
            if ready {
                PlayheadLayer(progress: progress, columns: columns, onSeek: actions.seek, onSelect: selectLane)
            }
        }
    }

    private static let slotTransition = AnyTransition.asymmetric(
        insertion: .opacity.combined(with: .offset(y: -10)), removal: .opacity.combined(with: .offset(y: -6)))

    private struct RevealKey: Equatable {
        var ready: Bool
        var kinds: [StemKind]
    }

    /// Uses the key's values, not `self`: on macOS 12/13 onChange closures can see the previous view's
    /// properties (the cue flags never revealed because of that).
    private func reveal(_ key: RevealKey) {
        if let selectedKind, !key.ready || !key.kinds.contains(selectedKind) {
            self.selectedKind = nil
        }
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

    // MARK: Messages (idle, offline, failed)

    @ViewBuilder
    private var message: some View {
        HStack(spacing: 0) {
            Spacer(minLength: columns.leading)
            Group {
                switch state {
                case .ready:
                    subline("No audible stems detected")
                case .offline:
                    // Not a network problem: the local engine just isn't running. One click starts it, then
                    // the separation the user asked for carries on by itself.
                    VStack(spacing: 5) {
                        PrimaryDrawerButton(title: engine == .starting ? "Starting engine…" : "Start engine",
                                            icon: "power", isBusy: engine == .starting,
                                            isEnabled: engine != .starting,
                                            help: "Starts the local stems engine on this Mac, then separates the track",
                                            action: actions.startEngine)
                        subline(engineSubline)
                    }
                case .failed(let reason):
                    VStack(spacing: MocaSpace.xs) {
                        HStack(spacing: MocaSpace.s) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundColor(MocaTheme.Cue.drop)
                            Text("Separation failed: \(reason)")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundColor(.white.opacity(0.86))
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(reason)
                            QuietButton(title: "Retry", icon: "arrow.clockwise", action: actions.separate)
                        }
                        subline("The agent log has the details")
                    }
                default:
                    VStack(spacing: 5) {
                        SeparateButton(isEnabled: hasTrack && state != .unavailable, action: actions.separate)
                        subline(hasTrack ? "BS-Roformer · runs on this Mac · ~4 min" : "Open a track first")
                    }
                }
            }
            .frame(maxWidth: .infinity)
            Spacer(minLength: columns.trailing)
        }
        .frame(height: StemLaneMetrics.messageHeight)
        .transition(.opacity)
    }

    private var engineSubline: String {
        switch engine {
        case .starting: return "Loading on this Mac · no internet needed"
        case .notInstalled: return "One-time setup: run tools/install-mocawave-agent.sh"
        case .failed: return "It didn't start · details in dj-stack/agent/agent.log"
        case .idle: return "The stems engine isn't running · it works offline, on this Mac"
        }
    }

    private func subline(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9, weight: .medium, design: .monospaced))
            .foregroundColor(.white.opacity(0.42))
            .lineLimit(1)
    }
}

// MARK: - Header accessory

/// Header row content, on the lanes' grid: progress while working, model + reset once ready.
struct StemsHeaderAccessory: View {
    let state: StemsState
    let modelName: String?
    let isMixDirty: Bool
    let trailingWidth: CGFloat
    let onCancel: () -> Void
    let onReset: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: MocaSpace.s) {
                if state.isWorking {
                    working
                } else if state == .ready {
                    ready
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // The close button (22) sits in the right column; keep the rest of that column free.
            Color.clear.frame(width: max(trailingWidth - 22, 0), height: 1)
        }
        .frame(height: 22)
        .animation(MocaMotion.state, value: state.isWorking)
    }

    @ViewBuilder
    private var working: some View {
        Text(state.stageLabel.uppercased())
            .font(.system(size: 8, weight: .semibold, design: .monospaced))
            .foregroundColor(.white.opacity(0.72))
            .lineLimit(1)
            .fixedSize()
        StemProgressBar(progress: state.displayProgress)
            .frame(height: 4)
        if let p = state.displayProgress {
            Text("\(Int((p * 100).rounded(.down)))%")
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundColor(.white.opacity(0.92))
                .monospacedDigit()
                .fixedSize()
        }
        if let eta = state.etaText {
            Text(eta)
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .foregroundColor(.white.opacity(0.5))
                .fixedSize()
        }
        QuietButton(title: "Cancel", icon: "stop.fill", action: onCancel)
            .help("Stop following the separation (the agent finishes it in the background)")
    }

    @ViewBuilder
    private var ready: some View {
        if let modelName {
            Text(modelName.uppercased())
                .font(.system(size: 7.5, weight: .bold, design: .monospaced))
                .foregroundColor(.white.opacity(0.72))
                .padding(.horizontal, 5)
                .frame(height: 13)
                .background(Capsule().fill(Color.white.opacity(0.08)))
                .help("Separated with \(modelName)")
        }
        HStack(spacing: 4) {
            Circle().fill(Color.accentColor).frame(width: 5, height: 5)
            Text(isMixDirty ? "STEM MIX" : "ORIGINAL")
                .font(.system(size: 7.5, weight: .semibold, design: .monospaced))
                .foregroundColor(.white.opacity(0.5))
        }
        .help("Solo, mute or adjust a fader to hear the stems. Reset restores the original mix.")
        Spacer(minLength: 0)
        if isMixDirty {
            QuietButton(title: "Reset", icon: "arrow.counterclockwise", action: onReset)
                .help("Unmute, unsolo and set every fader back to 0 dB")
                .transition(.opacity)
        }
    }
}

// MARK: - Pieces

/// The one primary action of the idle drawer.
private struct SeparateButton: View {
    let isEnabled: Bool
    let action: () -> Void

    var body: some View {
        PrimaryDrawerButton(title: "Separate stems", icon: "slider.horizontal.3", isEnabled: isEnabled,
                            help: "Split the track into vocals, drums, bass, guitar, piano and other", action: action)
    }
}

/// The drawer's one primary action (Separate stems, Start engine).
struct PrimaryDrawerButton: View {
    let title: String
    let icon: String
    var isBusy = false
    var isEnabled = true
    let help: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if isBusy {
                    ProgressView().controlSize(.mini).colorScheme(.dark)
                } else {
                    Image(systemName: icon).font(.system(size: 10, weight: .semibold))
                }
                Text(title).font(.system(size: 11, weight: .semibold))
            }
            .foregroundColor(.white)
            .padding(.horizontal, 14)
            .frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(hovered ? 1 : 0.86)))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.white.opacity(0.16), lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled || isBusy ? 1 : 0.4)
        .onHover { hovered = $0 }
        .animation(MocaMotion.state, value: hovered)
        .help(help)
        .accessibilityLabel(title)
    }
}

/// Small text button for secondary actions in the drawer (Cancel, Retry, Reset).
struct QuietButton: View {
    let title: String
    let icon: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 7, weight: .bold))
                Text(title).font(.system(size: 9, weight: .medium))
            }
            .foregroundColor(.white.opacity(hovered ? 0.95 : 0.66))
            .padding(.horizontal, 7)
            .frame(height: 16)
            .background(Capsule().fill(Color.white.opacity(hovered ? 0.12 : 0.06)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .fixedSize()
        .accessibilityLabel(title)
    }
}

/// Thin progress bar; indeterminate (nil) shows a sliding highlight instead.
struct StemProgressBar: View {
    let progress: Double?
    @State private var sweep = false

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.1))
                if let progress {
                    Capsule()
                        .fill(Color.accentColor)
                        .frame(width: max(geo.size.height, geo.size.width * progress))
                        .animation(.linear(duration: 1), value: progress)   // the agent reports ~1×/s: glide
                } else {
                    Capsule()
                        .fill(Color.accentColor.opacity(0.7))
                        .frame(width: geo.size.width * 0.25)
                        .offset(x: sweep ? geo.size.width * 0.75 : 0)
                }
            }
            .clipShape(Capsule())
        }
        .onAppear {
            guard progress == nil, !MocaMotion.reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { sweep = true }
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
    @State private var shimmer = false

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 3) {
                Image(systemName: kind.symbol).font(.system(size: 8, weight: .semibold))
                    .foregroundColor(kind.color.opacity(0.55))
                    .frame(width: 10)
                Text(kind.title).font(.system(size: 8, weight: .semibold, design: .monospaced))
                    .foregroundColor(.white.opacity(0.32))
            }
            .frame(width: columns.leading, alignment: .leading)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.035))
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
                        LinearGradient(colors: [.clear, Color.white.opacity(0.07), .clear],
                                       startPoint: .leading, endPoint: .trailing)
                            .frame(width: 90)
                            .offset(x: shimmer ? geo.size.width : -90)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 4))
            }

            HStack(spacing: 0) {
                Spacer(minLength: 8)
                Capsule().fill(Color.white.opacity(0.08)).frame(height: 3)
            }
            .frame(width: columns.trailing)
        }
        .frame(height: height)
        .onAppear {
            guard !MocaMotion.reduceMotion else { return }
            // Diagonal sweep: each lane a beat after the one above.
            withAnimation(.linear(duration: 1.6).repeatForever(autoreverses: false).delay(Double(index) * 0.08)) {
                shimmer = true
            }
        }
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
    var midi: MidiState = .unavailable
    /// Analyzer toggle state; nil hides the toggle (feature off).
    var analyzerOn: Bool? = nil
    /// This lane's MIDI is open in the slot under the lanes.
    var isViewingMidi = false
    var isSelected = false
    var select: () -> Void = {}
    @State private var hovered = false

    private var tint: Color { isSelected ? lane.kind.color : LanePalette.neutral }

    private var isAudible: Bool { lane.gain(anySolo: anySolo) > 0 }
    private var height: CGFloat { StemLaneMetrics.laneHeight }

    var body: some View {
        HStack(spacing: 0) {
            header
                .padding(.horizontal, MocaSpace.s)
                .frame(width: columns.leading - StemLaneMetrics.headerGap, height: height, alignment: .leading)
                .contentShape(Rectangle())
                .simultaneousGesture(TapGesture().onEnded { select() })
                .onHover { hovered = $0 }
            Color.clear.frame(width: StemLaneMetrics.headerGap)
            waveform
        }
        .frame(height: height)
        .background(RoundedRectangle(cornerRadius: 7)
            .fill(isSelected ? LanePalette.selected : Color.white.opacity(hovered ? 0.035 : 0)))
        .overlay(alignment: .bottom) {
            LanePalette.divider.frame(height: 1).allowsHitTesting(false)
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
            HStack(spacing: 5) {
                dragHandle
                Spacer(minLength: 4)
                if midi != .unavailable, MidiState.supports(lane.kind) {
                    MidiChip(kind: lane.kind, state: midi, onMake: { select(); actions.makeMidi() },
                             isViewing: isViewingMidi, onView: { select(); actions.toggleMidiViewer(lane.kind) })
                        .scaleEffect(1.15)
                        .frame(width: 48, height: 22)
                }
                if let analyzerOn {
                    AnalyzerToggle(isOn: analyzerOn, color: lane.kind.color,
                                   help: analyzerOn ? "Close the \(lane.kind.rawValue) analyzer (⇧-click: take it out of the overlay)"
                                       : "Analyze \(lane.kind.rawValue): spectrum + stereo field, pre-fader (⇧-click: overlay it on the others)") { adding in
                        select()
                        actions.toggleAnalyzer(.stem(lane.kind), adding)
                    }
                    .scaleEffect(1.3)
                    .frame(width: 24, height: 22)
                }
                toggles
            }
            HStack(spacing: 6) {
                fader
                Text(StemLane.dbText(lane.volume) + " dB")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundColor(lane.volume == 1 ? MocaTheme.secondaryText : .white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(width: 57, alignment: .trailing)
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
                select()
                actions.toggleSolo(lane.kind, exclusive)
            }
        }
    }

    private var waveform: some View {
        ZStack {
            StemWaveformCanvas(peaks: lane.peaks, color: unplayedColor).equatable()
            StemWaveformCanvas(peaks: lane.peaks, color: playedColor).equatable()
                .mask(alignment: .leading) {
                    GeometryReader { geo in
                        Rectangle().frame(width: geo.size.width * min(max(progress, 0), 1))
                    }
                }
        }
        .padding(.vertical, 7)
        .mask(alignment: .leading) {
            // Reveal: a left-to-right wipe, like the lane being written.
            Rectangle().scaleEffect(x: isRevealed ? 1 : 0.001, anchor: .leading)
        }
        .opacity(isRevealed ? 1 : 0)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .animation(MocaMotion.state, value: isAudible)
    }

    private var playedColor: Color { tint.opacity(isAudible ? 1 : 0.40) }
    private var unplayedColor: Color { tint.opacity(isAudible ? 0.82 : 0.28) }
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
                .foregroundColor(isOn ? .black.opacity(0.88) : hovered ? .white : MocaTheme.secondaryText)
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
                Capsule().fill((isAudible ? color : Color.white).opacity(isAudible ? 1 : 0.25))
                    .frame(width: max(x + thumbW / 2, 0), height: 3)
                Rectangle().fill(Color.white.opacity(0.35))
                    .frame(width: 1, height: 8)
                    .offset(x: unityX - 0.5)
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color.white.opacity(hovered || dragStart != nil ? 1 : 0.86))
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

/// A stem's peak envelope as the main waveform draws it (2 pt bars, 1 pt gaps), so lanes and strip share bars.
/// Equatable: redrawn only when the envelope, colour or size change, not on every playhead tick.
struct StemWaveformCanvas: View, Equatable {
    let peaks: [Float]
    let color: Color

    var body: some View {
        Canvas { context, size in
            guard !peaks.isEmpty, size.width > 0 else { return }
            let barWidth: CGFloat = 2, gap: CGFloat = 1
            let count = max(1, Int((size.width + gap) / (barWidth + gap)))
            let bars = Self.resample(peaks, to: count)
            var path = Path()
            for i in 0..<count {
                let h = max(1, CGFloat(bars[i]) * size.height)
                path.addRoundedRect(in: CGRect(x: CGFloat(i) * (barWidth + gap), y: (size.height - h) / 2, width: barWidth, height: h),
                                    cornerSize: CGSize(width: 1, height: 1))
            }
            context.fill(path, with: .color(color))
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
    @State private var hoverX: CGFloat?

    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: columns.leading).frame(width: columns.leading).allowsHitTesting(false)
            GeometryReader { geo in
                let w = max(geo.size.width, 1)
                ZStack(alignment: .topLeading) {
                    if let hoverX {
                        Rectangle().fill(Color.white.opacity(0.22)).frame(width: 1).offset(x: hoverX)
                    }
                    Rectangle().fill(Color.white.opacity(0.9)).frame(width: 1)
                        .shadow(color: .black.opacity(0.5), radius: 1)
                        .offset(x: w * min(max(progress, 0), 1) - 0.5)
                    MouseTrackingView(onMove: { hoverX = min(max($0, 0), w) }, onExit: { hoverX = nil })
                }
                .frame(width: w, height: geo.size.height, alignment: .topLeading)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                    onSelect(value.startLocation.y)
                    onSeek(min(max(value.location.x / w, 0), 1))
                })
            }
            Spacer(minLength: columns.trailing).frame(width: columns.trailing).allowsHitTesting(false)
        }
        .accessibilityHidden(true)
    }
}


/// Section markers behind the stem lanes: a faint wash of each section's colour (drop red, build amber,
/// break purple, intro/outro blue) and a thin locator line where it starts. Only in the waveform column,
/// under the lanes, so the waveforms stay the stems' own colours.
struct SectionBackdrop: View, Equatable {
    let sections: [WaveformSection]
    let columns: StemLaneColumns

    static let washOpacity = 0.045
    static let lineOpacity = 0.42

    var body: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: columns.leading)
            Canvas { context, size in
                let sorted = sections.sorted { $0.start < $1.start }
                for (i, section) in sorted.enumerated() {
                    let x0 = size.width * CGFloat(min(max(section.start, 0), 1))
                    let x1 = size.width * CGFloat(i + 1 < sorted.count ? min(max(sorted[i + 1].start, 0), 1) : 1)
                    guard x1 > x0 else { continue }
                    context.fill(Path(CGRect(x: x0, y: 0, width: x1 - x0, height: size.height)),
                                 with: .color(section.color.opacity(Self.washOpacity)))
                    context.fill(Path(CGRect(x: x0, y: 0, width: 1, height: size.height)),
                                 with: .color(section.color.opacity(Self.lineOpacity)))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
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
            .foregroundColor((isSelected ? kind.color : Color.white).opacity(isAudible ? 1 : 0.56))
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
    let columns: StemLaneColumns
    let actions: StemLaneActions
    /// MIX analyzer toggle state; nil hides it.
    var analyzerOn: Bool? = nil

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 4) {
                Text("TRACKS   /   " + String(format: "%02d", trackCount))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(MocaTheme.secondaryText)
                Spacer(minLength: 4)
                if let analyzerOn {
                    AnalyzerToggle(isOn: analyzerOn, color: AnalyzerTarget.mix.color,
                                   help: analyzerOn ? "Close the mix analyzer" : "Analyze the mix: spectrum + stereo field (⇧-click: overlay it on the stems)") { adding in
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
            SectionRuler(sections: sections, progress: progress)
        }
        .frame(height: StemLaneMetrics.globalRowHeight)
    }
}

/// Show full cue names where they fit, retaining the compact flag in narrow sections.
private struct SectionRuler: View {
    let sections: [WaveformSection]
    let progress: Double

    var body: some View {
        GeometryReader { geo in
            ForEach(Array(sections.enumerated()), id: \.offset) { index, section in
                let next = index + 1 < sections.count ? sections[index + 1].start : 1
                let width = max(0, geo.size.width * CGFloat(next - section.start) - 2)
                let current = progress >= section.start && progress < next
                if let label = section.label, width >= 12 {
                    let title = CueKind.allCases.first(where: { $0.letter == label })?.title ?? label
                    Text(width >= 46 ? title : label)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.white.opacity(current ? 1 : 0.93))
                        .lineLimit(1)
                        .padding(.horizontal, width >= 46 ? 6 : 2)
                        .frame(width: width, height: 20, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 4)
                            .fill(section.color.opacity(current ? 0.54 : 0.22)))
                        .overlay(alignment: .leading) {
                            Capsule().fill(section.color).frame(width: 2, height: 14)
                        }
                        .offset(x: geo.size.width * CGFloat(section.start),
                                y: (geo.size.height - 20) / 2)
                }
            }
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
