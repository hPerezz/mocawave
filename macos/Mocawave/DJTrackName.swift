import Foundation

/// Files without tags are usually named "Artist - Title", sometimes after a track number.
nonisolated struct DJTrackName: Equatable, Sendable {
    let title: String
    let artist: String?

    init(_ url: URL, title: String?, artist: String?) {
        func clean(_ text: String?) -> String? {
            let value = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            // Download sites sign the end of a title: "Song (Extended Mix) www.site.com", "Song [site.com]".
            guard value.contains(".") else { return value.isEmpty ? nil : value }
            let bare = value.replacingOccurrences(of: #"[\s_-]*(?:[\[(]\s*(?:www\.)?[\w-]+\.(?:com|net|org|info|me|ru|club|vip)\s*[\])]|\bwww\.[\w.-]+)\s*$"#,
                                                  with: "", options: [.regularExpression, .caseInsensitive])
            return bare.isEmpty ? (value.isEmpty ? nil : value) : bare
        }
        if let title = clean(title) {
            self.title = title
            self.artist = clean(artist)
            return
        }
        // "079. Artist - Title": the place it had in some list is not part of the name.
        let file = url.deletingPathExtension().lastPathComponent
        let name = file.replacingOccurrences(of: #"^\d{1,3}\.\s+(?=\S)"#, with: "", options: .regularExpression)
        var parts = name.components(separatedBy: " - ").compactMap(clean)
        if parts.count > 2, parts[0].allSatisfy({ $0.isNumber || $0 == "." || $0 == "-" }) { parts.removeFirst() }
        if parts.count >= 2 {
            self.title = parts.dropFirst().joined(separator: " - ")
            self.artist = clean(artist) ?? parts[0]
        } else {
            self.title = clean(name) ?? name
            self.artist = clean(artist)
        }
    }
}
