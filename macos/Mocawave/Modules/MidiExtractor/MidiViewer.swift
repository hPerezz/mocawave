import AppKit
import SwiftUI

// MIDI viewer (midi-extractor module): the drums / bass .mid as a piano roll, opened from the lane's MIDI chip
// in the slot under the stem lanes (where the analyzer opens). Drawn with Canvas only.

// MARK: - File

/// The notes of a Standard MIDI File (format 0 or 1, ticks per quarter note).
nonisolated struct MidiNotes: Equatable, Sendable {
    struct Note: Equatable, Sendable {
        let key: UInt8
        let start: Int          // ticks
        let end: Int
        let velocity: UInt8
    }

    let ticksPerQuarter: Int
    let notes: [Note]
    let tempoMicroseconds: Int?

    var keys: [UInt8] { Array(Set(notes.map(\.key))).sorted() }
    var lastTick: Int { notes.map(\.end).max() ?? 0 }

    /// Parses note on / off pairs from every track; nil for anything that isn't a tick-based SMF.
    static func parse(_ data: Data) -> MidiNotes? {
        let bytes = [UInt8](data)
        var pos = 0
        func u32() -> Int? {
            guard pos + 4 <= bytes.count else { return nil }
            defer { pos += 4 }
            return Int(bytes[pos]) << 24 | Int(bytes[pos + 1]) << 16 | Int(bytes[pos + 2]) << 8 | Int(bytes[pos + 3])
        }
        func u16() -> Int? {
            guard pos + 2 <= bytes.count else { return nil }
            defer { pos += 2 }
            return Int(bytes[pos]) << 8 | Int(bytes[pos + 1])
        }
        guard bytes.count >= 14, bytes[0..<4].elementsEqual("MThd".utf8) else { return nil }
        pos = 4
        guard let headerLength = u32(), headerLength >= 6, u16() != nil,
              let trackCount = u16(), let division = u16(), division & 0x8000 == 0, division > 0
        else { return nil }
        pos = 8 + headerLength

        var notes: [Note] = []
        var tempoMicroseconds: Int?
        for _ in 0..<trackCount {
            guard pos + 8 <= bytes.count else { break }
            let isTrack = bytes[pos..<pos + 4].elementsEqual("MTrk".utf8)
            pos += 4
            guard let length = u32() else { break }
            let end = min(pos + length, bytes.count)
            defer { pos = end }
            guard isTrack else { continue }

            var tick = 0
            var status: UInt8 = 0
            var open: [Int: (start: Int, velocity: UInt8)] = [:]   // channel << 8 | key
            func varLen() -> Int {
                var value = 0
                while pos < end {
                    let b = bytes[pos]; pos += 1
                    value = value << 7 | Int(b & 0x7F)
                    if b & 0x80 == 0 { break }
                }
                return value
            }
            while pos < end {
                tick += varLen()
                guard pos < end else { break }
                let byte = bytes[pos]
                let current: UInt8
                if byte & 0x80 != 0 {
                    current = byte
                    pos += 1
                    if byte < 0xF0 { status = byte }                // meta / sysex don't set running status
                } else {
                    current = status                                 // running status
                }
                switch current {
                case 0xFF:                                           // meta: type, length, data
                    guard pos < end else { pos = end; break }
                    let type = bytes[pos]
                    pos += 1
                    let size = varLen()
                    guard size <= end - pos else { pos = end; break }
                    if type == 0x51, size == 3, tempoMicroseconds == nil {
                        tempoMicroseconds = Int(bytes[pos]) << 16 | Int(bytes[pos + 1]) << 8 | Int(bytes[pos + 2])
                    }
                    pos += size
                case 0xF0, 0xF7:                                     // sysex
                    pos += varLen()
                default:
                    guard current >= 0x80 else { pos = end; break }   // data byte with no status: corrupt
                    let kind = current & 0xF0
                    let channel = Int(current & 0x0F)
                    let dataBytes = (kind == 0xC0 || kind == 0xD0) ? 1 : 2
                    guard pos + dataBytes <= end else { pos = end; break }
                    let key = bytes[pos], velocity = dataBytes > 1 ? bytes[pos + 1] : 0
                    pos += dataBytes
                    let id = channel << 8 | Int(key)
                    if kind == 0x90, velocity > 0 {
                        if let previous = open[id] {               // re-trigger: close the one still ringing
                            notes.append(Note(key: key, start: previous.start, end: tick, velocity: previous.velocity))
                        }
                        open[id] = (tick, velocity)
                    } else if kind == 0x80 || kind == 0x90, let started = open.removeValue(forKey: id) {
                        notes.append(Note(key: key, start: started.start, end: max(tick, started.start + 1),
                                          velocity: started.velocity))
                    }
                }
            }
            for (id, started) in open {                          // never released: one 16th
                notes.append(Note(key: UInt8(id & 0xFF), start: started.start, end: started.start + division / 4,
                                  velocity: started.velocity))
            }
        }
        return MidiNotes(ticksPerQuarter: division, notes: notes.sorted { $0.start < $1.start },
                         tempoMicroseconds: tempoMicroseconds)
    }
}

/// Parsed files by URL + modification date (a re-made MIDI is read again). Files are small (~20 KB).
@MainActor
enum MidiNotesCache {
    private static var entries: [URL: (date: Date?, notes: MidiNotes?)] = [:]

    static func notes(at url: URL) -> MidiNotes? {
        let date = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
        if let hit = entries[url], hit.date == date { return hit.notes }
        let notes = (try? Data(contentsOf: url)).flatMap(MidiNotes.parse)
        entries[url] = (date, notes)
        return notes
    }
}

// MARK: - Names

enum MidiNames {
    static let drums: [UInt8: String] = [
        35: "KICK 2", 36: "KICK", 37: "RIM", 38: "SNARE", 39: "CLAP", 40: "SNARE 2", 41: "FLOOR TOM", 42: "HH CL",
        43: "FLOOR 2", 44: "HH PED", 45: "TOM LO", 46: "HH OP", 47: "TOM MID", 48: "TOM HI", 49: "CRASH",
        50: "TOM HI", 51: "RIDE", 52: "CHINA", 53: "RIDE BL", 54: "TAMB", 55: "SPLASH", 56: "COWBELL",
        57: "CRASH 2", 59: "RIDE 2", 69: "CABASA", 70: "SHAKER", 75: "CLAVES", 76: "BLOCK", 77: "BLOCK LO",
    ]
    private static let pitchNames = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]

    static func pitch(_ key: UInt8) -> String { "\(pitchNames[Int(key) % 12])\(Int(key) / 12 - 1)" }
    static func isBlack(_ key: UInt8) -> Bool { [1, 3, 6, 8, 10].contains(Int(key) % 12) }
    static func drum(_ key: UInt8) -> String { drums[key] ?? "#\(key)" }
}

// MARK: - Panel

/// Header column (what, how many notes, Show in Finder) + the piano roll of the page the playhead is on.
struct MidiViewerPanel: View {
    let kind: StemKind
    let set: MidiSet
    /// Playhead, seconds into the track.
    let time: Double

    var panelHeight: CGFloat = AnalyzerPanel.height
    static let barsPerPage = 8

    #if MOCA_LIVE_DEV
    var source: URL? = nil
    var canAudition = false
    var auditioningProposal: Bool? = nil
    var previewUnavailable = false
    var onAuditionPair: (MidiPreviewPair, Bool) -> Void = { _, _ in }
    var onEndPair: () -> Void = {}
    var trackDuration = 0.0
    var onLoopReview: (MidiProposal) -> Void = { _ in }
    @State var comparison = MidiProposalComparison()
    @State private var decisionTask: Task<Void, Never>?
    @State private var attemptedPair = false

    private var comparisonContext: MidiProposalComparison.Context? {
        guard MidiState.supports(kind), let source,
              set.manifest.parts[kind.rawValue]?.midi == kind.rawValue + ".mid" else { return nil }
        return .init(source: source, set: set, kind: kind)
    }
    #endif

    var body: some View {
        #if MOCA_LIVE_DEV
        let context = comparisonContext
        let pairContext = comparison.pairContext(for: context)
        panelContent
            .task(id: context) {
                guard let context else { comparison = MidiProposalComparison(); return }
                let token = comparison.begin(context)
                var polling = MidiProposalPolling()
                while !Task.isCancelled {
                    let stamp = await MidiProposalReader.publicationStamp(source: context.source,
                                                                          guide: context.set.directory,
                                                                          part: context.kind.rawValue)
                    guard !Task.isCancelled else { return }
                    if polling.changed(stamp) {
                        let proposals = await MidiProposalReader.proposals(for: context.source, guide: context.set.directory,
                                                                            part: context.kind.rawValue)
                        guard !Task.isCancelled else { return }
                        let results = await MidiProposalPreview.prepare(proposals, guideBPM: context.set.manifest.bpm)
                        guard !Task.isCancelled else { return }
                        let selected = comparison.selected(for: context)?.id
                        comparison.finish(results, token: token)
                        if selected != nil && comparison.selected(for: context) == nil {
                            decisionTask?.cancel()
                            stopPair()
                        }
                    }
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                }
            }
            .task(id: pairContext) {
                guard let pairContext, let proposal = comparison.selected(for: pairContext.comparison)?.proposal else { return }
                var polling = MidiProposalPolling()
                while !Task.isCancelled {
                    let stamp = await MidiProposalReader.previewStamp(for: proposal)
                    guard !Task.isCancelled else { return }
                    if polling.changed(stamp) {
                        // A ready render is immutable. Keep an existing audition playing while checking new proposals.
                        guard let token = comparison.beginPairCheck(pairContext) else { return }
                        let pair = await MidiPreviewPairReader.pair(for: proposal, source: pairContext.comparison.source,
                                                                   guide: pairContext.comparison.set.directory)
                        guard !Task.isCancelled else { return }
                        comparison.finishPairCheck(pair, token: token)
                        if pair != nil { return }
                    }
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                }
            }
            .task(id: pairContext) {
                guard let pairContext, let proposal = comparison.selected(for: pairContext.comparison)?.proposal,
                      let token = comparison.beginDecisionLoad(pairContext) else { return }
                let decision = try? await MidiReviewDecision.load(for: proposal, source: pairContext.comparison.source,
                                                                 guide: pairContext.comparison.set.directory)
                guard !Task.isCancelled else { return }
                comparison.finishDecision(decision, token: token)
            }
            .onChange(of: context) { _ in
                decisionTask?.cancel()
                stopPair()
            }
            .onDisappear {
                decisionTask?.cancel()
                comparison = MidiProposalComparison()
                onEndPair()
            }
        #else
        panelContent
        #endif
    }

    /// Render the inspector content independently of the asynchronous readers.
    @ViewBuilder var panelContent: some View {
        let url = set.midiURL(for: kind.rawValue)
        let baseNotes = url.flatMap(MidiNotesCache.notes(at:))
        #if MOCA_LIVE_DEV
        let context = comparisonContext
        let previews = comparison.previews(for: context)
        let proposal = comparison.selected(for: context)
        let notes = proposal?.notes ?? baseNotes
        let baseBeatScale = previews.isEmpty ? 1 : (MidiProposalPreview.guideBeatScale(
            tempoMicroseconds: baseNotes?.tempoMicroseconds, guideBPM: set.manifest.bpm) ?? 1)
        let noteBeatScale = proposal?.beatScale ?? baseBeatScale
        let comparisonLastBeat = previews.map(\.lastBeat).max()
        #else
        let notes = baseNotes
        let baseBeatScale = 1.0
        let noteBeatScale = 1.0
        let comparisonLastBeat: Double? = nil
        #endif
        HStack(spacing: 0) {
            header(url: url, notes: notes)
                .padding(.horizontal, 6)
                .padding(.vertical, headerPadding)
                .frame(width: StemLaneMetrics.headerWidth - StemLaneMetrics.headerGap, height: panelHeight,
                       alignment: .topLeading)
                .background(RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.04)))
            Color.clear.frame(width: StemLaneMetrics.headerGap)
            VStack(spacing: 2) {
                #if MOCA_LIVE_DEV
                let pair = readyPair(for: context)
                if pair != nil || proposal?.proposal.reviewRange != nil {
                    comparisonControls(pair: pair, proposal: proposal?.proposal, context: context)
                }
                #endif
                ZStack {
                    RoundedRectangle(cornerRadius: 4).fill(AnalyzerPalette.well)
                    if let notes, !notes.notes.isEmpty {
                        PianoRoll(notes: notes, isDrums: kind == .drums, color: kind.color,
                                  page: page(baseNotes ?? notes, baseBeatScale: baseBeatScale, comparisonLastBeat: comparisonLastBeat),
                                  beat: beat(notes),
                                  keyNotes: kind == .drums ? set.manifest.tomNotes : [:], noteBeatScale: noteBeatScale)
                    } else {
                        Text(emptyMessage(url: url))
                            .font(.system(size: 9, weight: .medium, design: .monospaced))
                            .foregroundColor(.white.opacity(0.42))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 4))
            }
        }
        .frame(height: panelHeight)
    }

    private func emptyMessage(url: URL?) -> String {
        #if MOCA_LIVE_DEV
        if comparison.selected(for: comparisonContext) != nil { return "No notes in proposal" }
        #endif
        return url.map { "Couldn't read \($0.lastPathComponent)" } ?? "No MIDI for \(kind.rawValue)"
    }

    /// Playhead in beats from bar 1 (tick 0); negative before bar 1.
    private func beat(_ notes: MidiNotes) -> Double {
        (time - set.manifest.tick0Seconds) * set.manifest.bpm / 60
    }

    /// First bar (0-based) of the page holding the playhead, kept within the notes.
    private func page(_ notes: MidiNotes, baseBeatScale: Double, comparisonLastBeat: Double?) -> Int {
        let baseLastBeat = Double(notes.lastTick) / Double(notes.ticksPerQuarter) * baseBeatScale
        let lastBeat = max(baseLastBeat, comparisonLastBeat ?? 0)
        let lastBar = Int(lastBeat / 4)
        let bar = max(0, Int(floor(beat(notes) / 4)))
        return min(bar, lastBar) / Self.barsPerPage * Self.barsPerPage
    }

    private var compactComparison: Bool {
        #if MOCA_LIVE_DEV
        panelHeight < 112 && !comparison.previews(for: comparisonContext).isEmpty
        #else
        false
        #endif
    }

    private var headerPadding: CGFloat { compactComparison ? 3 : 5 }

    private func header(url: URL?, notes: MidiNotes?) -> some View {
        VStack(alignment: .leading, spacing: compactComparison ? 2 : 3) {
            HStack(spacing: 5) {
                Circle().fill(kind.color).frame(width: 6, height: 6)
                Text(kind.title)
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundColor(.white.opacity(0.92))
                Spacer(minLength: 2)
                #if MOCA_LIVE_DEV
                let hasProposals = !comparison.previews(for: comparisonContext).isEmpty
                Text(hasProposals ? comparisonStatus : "MIDI")
                    .font(.system(size: 7, weight: .semibold, design: .monospaced))
                    .foregroundColor(.white.opacity(hasProposals ? 0.65 : 0.36))
                #else
                Text("MIDI")
                    .font(.system(size: 7, weight: .semibold, design: .monospaced))
                    .foregroundColor(.white.opacity(0.36))
                #endif
                if compactComparison, let url {
                    Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: {
                        Image(systemName: "folder").font(.system(size: 9, weight: .medium))
                    }
                    .buttonStyle(.plain)
                    .foregroundColor(.secondary)
                    .help("Show base guide in Finder")
                    .accessibilityLabel("Show base guide in Finder")
                }
            }
            .padding(.bottom, compactComparison ? 0 : 3)
            #if MOCA_LIVE_DEV
            if !comparison.previews(for: comparisonContext).isEmpty {
                comparisonPicker
                if let proposal = comparison.selected(for: comparisonContext) {
                    MidiReviewDecisionRow(availability: comparison.reviewAvailability(for: comparisonContext),
                                          notice: comparison.reviewNotice(for: comparisonContext),
                                          version: proposal.version, onChange: changeDecision)
                }
            }
            #endif
            if compactComparison {
                if panelHeight >= 70 || comparisonWithoutReview {
                    HStack(spacing: 5) {
                        row("NOTES", notes.map { "\($0.notes.count)" } ?? "—")
                        row("BPM", String(format: "%.1f", set.manifest.bpm))
                    }
                }
                if panelHeight >= 86 {
                    HStack(spacing: 5) {
                        row(kind == .drums ? "PIECES" : "RANGE", notes.map(rangeText) ?? "—")
                        row("GRID", "1/16 · bar 1")
                    }
                }
            } else {
                row("NOTES", notes.map { "\($0.notes.count)" } ?? "—")
                row(kind == .drums ? "PIECES" : "RANGE", notes.map(rangeText) ?? "—")
                row("BPM", String(format: "%.1f", set.manifest.bpm))
                row("GRID", "1/16 · bar 1")
            }
            Spacer(minLength: 0)
            if !compactComparison, let url {
                #if MOCA_LIVE_DEV
                let finderTitle = comparison.selected(for: comparisonContext) == nil ? "Show in Finder" : "Show base in Finder"
                #else
                let finderTitle = "Show in Finder"
                #endif
                QuietButton(title: finderTitle, icon: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
                .help("Reveal \(url.lastPathComponent) (\(kind == .drums ? "the kit" : "the bass samples") sits next to it)")
            }
        }
    }

    private var comparisonWithoutReview: Bool {
        #if MOCA_LIVE_DEV
        comparison.selected(for: comparisonContext) == nil
        #else
        true
        #endif
    }

    #if MOCA_LIVE_DEV
    private var comparisonStatus: String {
        switch comparison.pairAvailability(for: comparisonContext) {
        case .none, .visualOnly: return "VISUAL ONLY"
        case .checking: return "CHECKING AUDIO"
        case .ready:
            if attemptedPair && previewUnavailable { return "AUDIO UNAVAILABLE" }
            return canAudition ? "A/B AUDIO" : "AUDIO NOT READY"
        }
    }

    private var comparisonPicker: some View {
        let context = comparisonContext
        let selected = comparison.selected(for: context)
        let previews = comparison.previews(for: context)
        return Picker("Visual MIDI comparison", selection: Binding(
            get: { comparison.selected(for: context)?.id },
            set: { id in
                guard id != comparison.selected(for: context)?.id else { return }
                decisionTask?.cancel()
                stopPair()
                comparison.select(id, for: context)
            }
        )) {
            Text("A · Base guide").tag(nil as String?)
            ForEach(Array(previews.enumerated()), id: \.element.id) { index, preview in
                Text("B\(index + 1) · \(preview.version.prefix(12))").tag(Optional(preview.id))
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .controlSize(.mini)
        .help(selected.map { "Visual MIDI · Request \($0.requestID) · Version \($0.version)" }
              ?? "Visual MIDI · Original base guide.")
    }

    private func changeDecision(_ action: MidiProposalComparison.DecisionAction) {
        guard let context = comparison.pairContext(for: comparisonContext),
              let proposal = comparison.selected(for: context.comparison)?.proposal,
              let change = comparison.beginDecisionChange(action, for: context) else { return }
        decisionTask = Task {
            let source = context.comparison.source
            let guide = context.comparison.set.directory
            do {
                try Task.checkCancellation()
                let updated: MidiReviewDecision
                switch action {
                case .accept:
                    updated = try await MidiReviewDecision.accept(for: proposal, source: source, guide: guide,
                                                                 expectedRevision: change.revision)
                case .undo:
                    updated = try await MidiReviewDecision.undo(for: proposal, source: source, guide: guide,
                                                               expectedRevision: change.revision)
                case .export:
                    let exported = try await MidiReviewDecision.exportAccepted(for: proposal, source: source, guide: guide,
                                                                              expectedRevision: change.revision)
                    guard !Task.isCancelled, comparison.finishExport(token: change.token) else { return }
                    NSWorkspace.shared.activateFileViewerSelecting([exported])
                    return
                }
                guard !Task.isCancelled else { return }
                comparison.finishDecision(updated, token: change.token)
            } catch {
                let notice: MidiProposalComparison.DecisionNotice
                switch error as? MidiReviewDecision.Error {
                case .staleRevision, .notAccepted: notice = .changed
                default: notice = action == .export ? .exportFailed : .failed
                }
                guard !Task.isCancelled, comparison.beginDecisionReload(token: change.token, notice: notice) else { return }
                let refreshed = try? await MidiReviewDecision.load(for: proposal, source: source, guide: guide)
                guard !Task.isCancelled else { return }
                comparison.finishDecision(refreshed, token: change.token)
            }
        }
    }

    private func reviewLoopControls(_ proposal: MidiProposal, range: Range<Double>,
                                    context: MidiProposalComparison.Context?, compact: Bool) -> some View {
        let label = String(format: "%.2f–%.2f s", range.lowerBound, range.upperBound)
        let visibleRange = compact
            ? reviewTime(range.lowerBound) + "–" + reviewTime(range.upperBound)
            : label
        return HStack(spacing: 5) {
            Button {
                guard comparison.selected(for: context)?.proposal == proposal,
                      proposal.reviewLoop(trackDuration: trackDuration) != nil else { return }
                onLoopReview(proposal)
            } label: {
                if compact { Image(systemName: "repeat") }
                else { Text("Loop review") }
            }
            .accessibilityLabel("Loop review")
            .foregroundColor(kind.color)
            .disabled(proposal.reviewLoop(trackDuration: trackDuration) == nil)
            .help("Select and loop the review passage from " + label)
            Text(visibleRange)
                .accessibilityLabel(label)
                .foregroundColor(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .font(.system(size: 9, weight: .semibold, design: .monospaced))
        .buttonStyle(.plain)
    }

    private func readyPair(for context: MidiProposalComparison.Context?) -> MidiPreviewPair? {
        if case .ready(let pair) = comparison.pairAvailability(for: context) { return pair }
        return nil
    }

    private func reviewTime(_ seconds: Double) -> String {
        let rounded = (seconds * 10).rounded() / 10
        if rounded < 60 { return String(format: "%.1f s", rounded) }
        return String(format: "%.0f:%04.1f", floor(rounded / 60), rounded.truncatingRemainder(dividingBy: 60))
    }

    private func comparisonControls(pair: MidiPreviewPair?, proposal: MidiProposal?,
                                    context: MidiProposalComparison.Context?) -> some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < (pair != nil && proposal?.reviewRange != nil ? 360 : 180)
            HStack(spacing: compact ? 8 : 12) {
                if let pair {
                    pairButtons(pair, compact: compact)
                }
                if let proposal, let range = proposal.reviewRange {
                    reviewLoopControls(proposal, range: range, context: context, compact: compact)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 6)
        .frame(height: 20)
        .background(RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.04)))
    }

    private func pairButtons(_ pair: MidiPreviewPair, compact: Bool) -> some View {
        HStack(spacing: compact ? 5 : 8) {
            ForEach([false, true], id: \.self) { proposed in
                let selected = auditioningProposal == proposed
                Button(proposed ? (compact ? "B" : "B · Proposal") : (compact ? "A" : "A · Guide")) {
                    attemptedPair = true
                    onAuditionPair(pair, proposed)
                }
                .foregroundColor(selected ? kind.color : .secondary)
                .disabled(!canAudition)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityLabel(proposed ? "B · Proposal" : "A · Guide")
                .help(proposed ? "Listen to the proposed MIDI render" : "Listen to the base guide render")
            }
            Button(compact ? "Exit" : "Exit preview", action: stopPair)
                .accessibilityLabel("Exit preview")
                .foregroundColor(.secondary)
                .disabled(auditioningProposal == nil && !(attemptedPair && previewUnavailable))
                .help("Restore the mix without changing the visual MIDI selection")
        }
        .fixedSize(horizontal: true, vertical: false)
        .font(.system(size: 10, weight: .semibold))
        .buttonStyle(.plain)
    }

    private func stopPair() {
        attemptedPair = false
        onEndPair()
    }
    #endif

    private func rangeText(_ notes: MidiNotes) -> String {
        let keys = notes.keys
        guard let low = keys.first, let high = keys.last else { return "—" }
        return kind == .drums ? "\(keys.count)" : "\(MidiNames.pitch(low))–\(MidiNames.pitch(high))"
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(spacing: 0) {
            Text(label)
                .font(.system(size: 7.5, weight: .semibold, design: .monospaced))
                .foregroundColor(.secondary)
                .frame(width: 44, alignment: .leading)
            Text(value)
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .foregroundColor(.white.opacity(0.86))
                .lineLimit(1)
        }
    }
}

#if MOCA_LIVE_DEV
struct MidiReviewDecisionRow: View {
    let availability: MidiProposalComparison.DecisionAvailability
    let notice: MidiProposalComparison.DecisionNotice?
    let version: String
    let onChange: (MidiProposalComparison.DecisionAction) -> Void

    var body: some View {
        HStack(spacing: 3) {
            switch availability {
            case .none, .checking:
                status(notice == nil ? "Checking review…" : "Refreshing review…")
            case .saving:
                status("Saving review…")
            case .unavailable:
                status("Review unavailable")
            case .ready(let decision):
                decisionControls(decision, exporting: false)
            case .exporting(let decision):
                decisionControls(decision, exporting: true)
            }
            if let notice {
                switch notice {
                case .changed:
                    status("State changed", color: .orange)
                        .help("Review state changed. Check the current review state before taking another action.")
                case .failed:
                    status("Write failed", color: .orange)
                        .help("The review write failed. Check the refreshed state before taking another action.")
                case .exportFailed:
                    status("Export failed", color: .orange)
                        .help("MIDI export failed. Check the refreshed review before explicitly trying again.")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 16)
    }

    @ViewBuilder
    private func decisionControls(_ decision: MidiReviewDecision, exporting: Bool) -> some View {
        let accepted = decision.acceptedVersion == version
        Button(accepted ? "Undo" : "Accept MIDI") {
            onChange(accepted ? .undo : .accept)
        }
        .controlSize(.mini)
        .accessibilityLabel(accepted ? "Undo acceptance" : "Accept MIDI")
        .disabled(exporting || (accepted && !decision.canUndo))
        .help(accepted ? "Undo acceptance of this MIDI proposal" : "Accept this version for review")
        if accepted {
            Button {
                onChange(.export)
            } label: {
                Label("Export", systemImage: "folder")
            }
            .controlSize(.mini)
            .fixedSize()
            .disabled(exporting)
            .accessibilityLabel("Export accepted MIDI and show in Finder")
            .help("Copy the accepted MIDI to Music/Mocawave/MIDI/Exports and reveal the copy in Finder")
            if exporting {
                status("Exporting…")
            } else {
                status("Accepted", color: .green)
            }
        } else if let acceptedVersion = decision.acceptedVersion {
            status("Other accepted").help("Accepted version \(acceptedVersion)")
        } else if notice == nil {
            status("Pending review")
        }
    }

    private func status(_ text: String, color: Color = .secondary) -> some View {
        Text(text).font(.system(size: 9, weight: .medium)).foregroundColor(color)
            .lineLimit(1)
    }
}
#endif

/// Eight bars of notes: one row per drum piece (named) or per semitone (piano-roll shading), bar / beat lines,
/// bar numbers, and the playhead.
struct PianoRoll: View {
    let notes: MidiNotes
    let isDrums: Bool
    let color: Color
    /// First bar of the page (0-based).
    let page: Int
    /// Playhead in beats from bar 1.
    let beat: Double
    /// Drums: the note a piece rings at (toms), shown after its name.
    var keyNotes: [UInt8: String] = [:]
    /// Proposal ticks mapped onto the base guide's beat grid using the verified proposal tempo.
    var noteBeatScale: Double = 1

    private var labelWidth: CGFloat { keyNotes.isEmpty ? 46 : 74 }
    private static let rulerHeight: CGFloat = 12

    var body: some View {
        Canvas { context, size in
            let rows = rowKeys
            guard !rows.isEmpty else { return }
            let plot = CGRect(x: labelWidth, y: Self.rulerHeight, width: max(size.width - labelWidth - 2, 1),
                              height: max(size.height - Self.rulerHeight - 2, 1))
            let rowHeight = plot.height / CGFloat(rows.count)
            let tpq = Double(notes.ticksPerQuarter)
            let pageStart = Double(page * 4) * tpq                  // `page` is a bar index
            let pageTicks = Double(4 * MidiViewerPanel.barsPerPage) * tpq
            func x(_ tick: Double) -> CGFloat { plot.minX + CGFloat((tick - pageStart) / pageTicks) * plot.width }
            func y(_ row: Int) -> CGFloat { plot.maxY - CGFloat(row + 1) * rowHeight }   // lowest key at the bottom

            // Rows: piano shading for pitches, alternating bands for drum pieces.
            var shade = Path()
            for (i, key) in rows.enumerated() where isDrums ? i % 2 == 1 : MidiNames.isBlack(key) {
                shade.addRect(CGRect(x: plot.minX, y: y(i), width: plot.width, height: rowHeight))
            }
            context.fill(shade, with: .color(Color.white.opacity(0.035)))

            // Beat and bar lines, bar numbers.
            var beats = Path(), bars = Path()
            for b in 0...(4 * MidiViewerPanel.barsPerPage) {
                let px = x(pageStart + Double(b) * tpq)
                var line = Path()
                line.move(to: CGPoint(x: px, y: plot.minY))
                line.addLine(to: CGPoint(x: px, y: plot.maxY))
                if b % 4 == 0 {
                    bars.addPath(line)
                    if b < 4 * MidiViewerPanel.barsPerPage {
                        context.draw(Text("\(page + b / 4 + 1)")
                                        .font(.system(size: 7, weight: .semibold, design: .monospaced))
                                        .foregroundColor(AnalyzerPalette.label),
                                     at: CGPoint(x: px + 3, y: Self.rulerHeight / 2), anchor: .leading)
                    }
                } else {
                    beats.addPath(line)
                }
            }
            context.stroke(beats, with: .color(AnalyzerPalette.grid), lineWidth: 0.5)
            context.stroke(bars, with: .color(AnalyzerPalette.gridStrong), lineWidth: 0.75)

            // Row labels: every drum piece; for pitches the Cs and the lowest / highest note.
            let fontSize: CGFloat = min(7, max(rowHeight - 1, 5))
            var lastLabelY = CGFloat.infinity
            for (i, key) in rows.enumerated() {
                let label: String?
                if isDrums { label = MidiNames.drum(key) + (keyNotes[key].map { " \($0)" } ?? "") }
                else if key % 12 == 0 || i == 0 || i == rows.count - 1 { label = MidiNames.pitch(key) }
                else { label = nil }
                let labelY = y(i) + rowHeight / 2
                guard let label, lastLabelY - labelY >= 9 else { continue }   // never two labels on top of each other
                lastLabelY = labelY
                context.draw(Text(label)
                                .font(.system(size: fontSize, weight: .semibold, design: .monospaced))
                                .foregroundColor(Color.white.opacity(0.5)),
                             at: CGPoint(x: labelWidth - 4, y: y(i) + rowHeight / 2), anchor: .trailing)
            }

            // Notes on this page, brighter with velocity (three steps: three fills).
            let index = Dictionary(uniqueKeysWithValues: rows.enumerated().map { ($1, $0) })
            var layers = [Path(), Path(), Path()]
            let pageEnd = pageStart + pageTicks
            for note in notes.notes {
                let start = Double(note.start) * noteBeatScale
                let noteEnd = Double(note.end) * noteBeatScale
                guard noteEnd > pageStart, start < pageEnd, let row = index[note.key] else { continue }
                let x0 = max(x(start), plot.minX)
                // Drum hits are drawn short (a hit, not a length) so fast patterns stay readable.
                let end = isDrums ? min(noteEnd, start + tpq / 4 * 0.6) : noteEnd
                let x1 = min(x(end), plot.maxX)
                let rect = CGRect(x: x0, y: y(row) + 0.5, width: max(x1 - x0 - 0.5, 1.5), height: max(rowHeight - 1, 1))
                layers[note.velocity > 100 ? 0 : (note.velocity > 64 ? 1 : 2)]
                    .addRoundedRect(in: rect, cornerSize: CGSize(width: 1, height: 1))
            }
            for (layer, opacity) in [1.0, 0.78, 0.55].enumerated() {
                context.fill(layers[layer], with: .color(color.opacity(opacity)))
            }

            // Playhead.
            let head = beat * tpq
            if head >= pageStart, head <= pageEnd {
                let px = x(head)
                context.fill(Path(CGRect(x: px - 0.5, y: 0, width: 1, height: plot.maxY)), with: .color(.white))
            }
        }
        .allowsHitTesting(false)
    }

    /// Drums: the pieces played. Pitches: every semitone from the lowest to the highest note (±1).
    private var rowKeys: [UInt8] {
        let keys = notes.keys
        guard isDrums else {
            guard let low = keys.first, let high = keys.last else { return [] }
            return Array(max(Int(low) - 1, 0)...min(Int(high) + 1, 127)).map(UInt8.init)
        }
        return keys
    }
}
