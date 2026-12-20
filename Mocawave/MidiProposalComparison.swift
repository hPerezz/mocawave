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
        return newToken
    }

    mutating func finish(_ previews: [MidiProposalPreview], token: UUID) {
        guard self.token == token else { return }
        available = previews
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

    mutating func finishPairCheck(_ pair: MidiPreviewPair?, token: UUID) {
        guard pairToken == token else { return }
        pairToken = nil
        pairAvailability = pair.map(PairAvailability.ready) ?? .visualOnly
    }
}
#endif
