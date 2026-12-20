#if MOCA_LIVE_DEV
import Foundation

/// A piano-roll snapshot parsed once from the reader's verified bytes.
nonisolated struct MidiProposalPreview: Identifiable, Sendable {
    let proposal: MidiProposal
    let notes: MidiNotes
    let beatScale: Double
    let lastBeat: Double

    var requestID: String { proposal.requestID }
    var version: String { proposal.version }
    var id: String { proposal.id }

    static func guideBeatScale(tempoMicroseconds: Int?, guideBPM: Double) -> Double? {
        guard let tempoMicroseconds, tempoMicroseconds > 0, guideBPM.isFinite, guideBPM > 0 else { return nil }
        let scale = Double(tempoMicroseconds) * guideBPM / 60_000_000
        return scale.isFinite && scale > 0 ? scale : nil
    }

    init?(proposal: MidiProposal, guideBPM: Double) {
        guard let notes = MidiNotes.parse(proposal.midiData), notes.notes.count == proposal.noteCount,
              let scale = Self.guideBeatScale(tempoMicroseconds: notes.tempoMicroseconds, guideBPM: guideBPM) else { return nil }
        self.proposal = proposal
        self.notes = notes
        self.beatScale = scale
        self.lastBeat = Double(notes.lastTick) / Double(notes.ticksPerQuarter) * scale
    }

    static func prepare(_ proposals: [MidiProposal], guideBPM: Double) async -> [Self] {
        let task = Task.detached(priority: .utility) {
            proposals.compactMap { proposal in
                Task.isCancelled ? nil : Self(proposal: proposal, guideBPM: guideBPM)
            }
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }
}

/// The same change detector is used by the panel's independent publication and render polls.
struct MidiProposalPolling {
    private var previousStamp: [String]?

    mutating func changed(_ stamp: [String]) -> Bool {
        guard !Task.isCancelled, stamp != previousStamp else { return false }
        previousStamp = stamp
        return true
    }
}

/// UI-only selection. Each change of source, guide or channel is a fresh comparison in A.
struct MidiProposalComparison {
    struct Context: Equatable {
        let source: URL
        let set: MidiSet
        let kind: StemKind
    }

    struct PairContext: Equatable {
        let comparison: Context
        let proposalID: String
    }

    enum PairAvailability: Equatable {
        case none, checking, visualOnly
        case ready(MidiPreviewPair)
    }

    enum DecisionAvailability: Equatable {
        case none, checking, saving, unavailable
        case ready(MidiReviewDecision)
        case exporting(MidiReviewDecision)
    }

    enum DecisionNotice: Equatable {
        case changed, failed, exportFailed
    }

    enum DecisionAction {
        case accept, undo, export
    }

    struct DecisionChange {
        let token: UUID
        let revision: Int
    }

    private var decisionToken: UUID?
    private var decisionAvailability: DecisionAvailability = .none
    private var decisionNotice: DecisionNotice?

    private var context: Context?
    private var token: UUID?
    private var available: [MidiProposalPreview] = []
    private var selectedID: String?
    private var pairToken: UUID?
    private var pairAvailability: PairAvailability = .none

    mutating func begin(_ context: Context) -> UUID {
        let newToken = UUID()
        self.context = context
        token = newToken
        available = []
        selectedID = nil
        pairToken = nil
        pairAvailability = .none
        resetDecision(selected: false)
        return newToken
    }

    mutating func finish(_ previews: [MidiProposalPreview], token: UUID) {
        guard self.token == token else { return }
        // Keep existing menu positions when new immutable versions appear.
        let incoming = Dictionary(uniqueKeysWithValues: previews.map { ($0.id, $0) })
        let existingIDs = Set(available.map(\.id))
        available = available.compactMap { incoming[$0.id] } + previews.filter { !existingIDs.contains($0.id) }
        if let selectedID, !previews.contains(where: { $0.id == selectedID }) {
            self.selectedID = nil
            pairToken = nil
            pairAvailability = .none
            resetDecision(selected: false)
        }
    }

    func previews(for context: Context?) -> [MidiProposalPreview] {
        guard let context, self.context == context else { return [] }
        return available
    }

    func selected(for context: Context?) -> MidiProposalPreview? {
        previews(for: context).first { $0.id == selectedID }
    }

    mutating func select(_ id: String?, for context: Context?) {
        guard let context, self.context == context else { return }
        let nextID = available.first { $0.id == id }?.id
        guard nextID != selectedID else { return }
        selectedID = nextID
        pairToken = nil
        pairAvailability = nextID == nil ? .none : .checking
        resetDecision(selected: nextID != nil)
    }

    func pairContext(for context: Context?) -> PairContext? {
        guard let context, let proposal = selected(for: context) else { return nil }
        return .init(comparison: context, proposalID: proposal.id)
    }

    func pairAvailability(for context: Context?) -> PairAvailability {
        pairContext(for: context) == nil ? .none : pairAvailability
    }

    mutating func beginPairCheck(_ context: PairContext) -> UUID? {
        guard pairContext(for: context.comparison) == context else { return nil }
        let token = UUID()
        pairToken = token
        pairAvailability = .checking
        return token
    }

    func reviewAvailability(for context: Context?) -> DecisionAvailability {
        pairContext(for: context) == nil ? .none : decisionAvailability
    }

    func reviewNotice(for context: Context?) -> DecisionNotice? {
        pairContext(for: context) == nil ? nil : decisionNotice
    }

    mutating func beginDecisionLoad(_ context: PairContext) -> UUID? {
        guard pairContext(for: context.comparison) == context else { return nil }
        let token = UUID()
        decisionToken = token
        decisionAvailability = .checking
        decisionNotice = nil
        return token
    }

    mutating func beginDecisionChange(_ action: DecisionAction, for context: PairContext) -> DecisionChange? {
        guard pairContext(for: context.comparison) == context,
              let proposal = selected(for: context.comparison),
              case let .ready(decision) = decisionAvailability else { return nil }
        let isAccepted = decision.acceptedVersion == proposal.version
        switch action {
        case .accept: guard !isAccepted else { return nil }
        case .undo: guard isAccepted, decision.canUndo else { return nil }
        case .export: guard isAccepted else { return nil }
        }
        let token = UUID()
        decisionToken = token
        decisionAvailability = action == .export ? .exporting(decision) : .saving
        decisionNotice = nil
        return .init(token: token, revision: decision.revision)
    }

    /// Restore the observed review after export. Only the still-selected proposal may reveal its copy.
    mutating func finishExport(token: UUID) -> Bool {
        guard decisionToken == token, case let .exporting(decision) = decisionAvailability else { return false }
        finishDecision(decision, token: token)
        return true
    }

    /// Reload after a failed write using the same token; never replay the write.
    mutating func beginDecisionReload(token: UUID, notice: DecisionNotice) -> Bool {
        guard decisionToken == token else { return false }
        decisionAvailability = .checking
        decisionNotice = notice
        return true
    }

    mutating func finishDecision(_ decision: MidiReviewDecision?, token: UUID) {
        guard decisionToken == token else { return }
        decisionToken = nil
        decisionAvailability = decision.map(DecisionAvailability.ready) ?? .unavailable
    }

    private mutating func resetDecision(selected: Bool) {
        decisionToken = nil
        decisionAvailability = selected ? .checking : .none
        decisionNotice = nil
    }

    mutating func finishPairCheck(_ pair: MidiPreviewPair?, token: UUID) {
        guard pairToken == token else { return }
        pairToken = nil
        pairAvailability = pair.map(PairAvailability.ready) ?? .visualOnly
    }
}
#endif
