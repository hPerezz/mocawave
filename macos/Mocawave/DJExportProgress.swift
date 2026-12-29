import Foundation

/// How far a whole export is. The helper says which step it is on and counts tracks again in each one: the bar joins
/// them all, so it only ever goes forward.
nonisolated struct DJExportProgress: Equatable, Sendable {
    private struct Stage: Equatable, Sendable { let name: String; let weight: Double }
    private let stages: [Stage]
    private(set) var fraction = 0.0

    /// The weights are a guess at the time each step takes: turning music into WAV and copying it are the long ones.
    init(destination: String = "local", compatible: Bool = false) {
        let steps: [(String, Double)] = destination == "local"
            ? [("markers", 2), ("prepare", 0.3), ("rehearse", 1), ("confirm", 0.2), ("backup", 0.5), ("library", 2), ("verify", 0.5)]
            : [("markers", 2), ("prepare", 0.3), ("confirm", 0.2), compatible ? ("wav", 5) : ("stage", 2), ("analyze", 3), ("export", 0.5),
               ("copy", 4), ("database", 0.5), ("verify", 1), ("backup", 0.5), ("publish", 1)]
        stages = steps.map { Stage(name: $0.0, weight: $0.1) }
    }

    mutating func take(_ step: DJExportReply.Step) {
        // "prepare" comes twice for a drive: first the list, later the music itself, which is counted.
        let name = step.phase == "prepare" && step.total > 0 ? "stage" : step.phase
        guard let index = stages.firstIndex(where: { $0.name == name }) else { return }
        let part = step.total > 0 ? Double(min(step.total, max(0, step.current))) / Double(step.total) : 0
        let whole = stages.reduce(0) { $0 + $1.weight }, before = stages[..<index].reduce(0) { $0 + $1.weight }
        fraction = max(fraction, min(0.99, (before + stages[index].weight * part) / whole))
    }
}
