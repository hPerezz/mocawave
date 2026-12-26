import Foundation

/// What is known of a track that goes to rekordbox.
nonisolated enum DJRekordboxPlan {
    struct Source: Sendable {
        let duration: Double?
        let cues: [Cue]
    }
}
