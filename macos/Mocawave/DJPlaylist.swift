import Foundation

/// A playlist made in Mocawave. It is the person's, not a file of this Mac: it goes to their cloud and comes back from it.
nonisolated struct DJPlaylist: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var name: String
    /// Paths, in order. "cloud:…" is a track that is not on this Mac.
    var tracks: [String]
    /// Seconds since 1970. The later one wins when two Macs disagree.
    var changed: Double
    var gone: Bool? = nil
    /// The folder of playlists it is in, by name.
    var folder: String? = nil

    static let away = "cloud:"

    /// Names go in a path, see `DJPlaylistShelf.url`.
    static func clean(_ name: String) -> String {
        String(name.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters)).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "."))).prefix(100))
    }
}
