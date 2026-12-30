import Foundation

/// The sections of a track as Astra heard them, before they are put on the bars. Seconds of the file.
nonisolated struct DJHeardSections: Codable, Equatable, Sendable {
    struct Section: Codable, Equatable, Sendable {
        let start: Double
        let name: String
        /// What enters or leaves there.
        var why: String? = nil
    }
    let sections: [Section]
    /// Which version of the listening found them, and when.
    var recipe: String? = nil
    var at: String? = nil
    /// Where they start in another hearing that agrees, asked for only when the first is not on the "1" of bars nobody was sure of.
    /// Empty when none did.
    var again: [Double]? = nil
}
