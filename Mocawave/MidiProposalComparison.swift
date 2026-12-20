#if MOCA_LIVE_DEV
import Foundation

/// A piano-roll snapshot parsed once from the reader's verified bytes.
nonisolated struct MidiProposalPreview: Identifiable, Sendable {
    let requestID: String
    let version: String
    let notes: MidiNotes
    let beatScale: Double
    let lastBeat: Double

    var id: String { requestID + "/" + version }

    static func guideBeatScale(tempoMicroseconds: Int?, guideBPM: Double) -> Double? {
        guard let tempoMicroseconds, tempoMicroseconds > 0, guideBPM.isFinite, guideBPM > 0 else { return nil }
        let scale = Double(tempoMicroseconds) * guideBPM / 60_000_000
        return scale.isFinite && scale > 0 ? scale : nil
    }

    init?(proposal: MidiProposal, guideBPM: Double) {
        guard let notes = MidiNotes.parse(proposal.midiData), notes.notes.count == proposal.noteCount,
              let scale = Self.guideBeatScale(tempoMicroseconds: notes.tempoMicroseconds, guideBPM: guideBPM) else { return nil }
        self.requestID = proposal.requestID
        self.version = proposal.version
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

    private var context: Context?
    private var token: UUID?
    private var available: [MidiProposalPreview] = []
    private var selectedID: String?

    mutating func begin(_ context: Context) -> UUID {
        let newToken = UUID()
        self.context = context
        token = newToken
        available = []
        selectedID = nil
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
        selectedID = available.first { $0.id == id }?.id
    }
}
#endif
