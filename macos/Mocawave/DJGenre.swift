import Foundation

nonisolated enum DJGenre {
    private static let aliases = [
        "deep house": "Deep House", "house deep": "Deep House",
        "progressive house": "Progressive House", "prog house": "Progressive House",
        "house progressive": "Progressive House", "indie dance": "Indie Dance",
        "melodic techno": "Melodic Techno", "tech house": "Tech House",
        "afro house": "Afro House", "organic house": "Organic House",
        "drum and bass": "Drum & Bass", "drum & bass": "Drum & Bass",
        "dnb": "Drum & Bass", "nu disco": "Nu Disco", "house": "House",
        "techno": "Techno", "progressive": "Progressive"
    ]

    static func resolve(_ tag: String?, _ url: URL, profile: DJVerifiedProfile? = nil) -> (label: String?, source: String) {
        if let profile, let genre = profile.genre {
            return (genre, profile.explanation)
        }
        let raw = tag?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let parts = raw.components(separatedBy: CharacterSet(charactersIn: ",;/"))
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
        let folder = url.deletingLastPathComponent().lastPathComponent
        let hint = aliases[folder.drop(while: { $0.isNumber || $0 == " " || $0 == "-" }).lowercased()]
        let specific = parts.first { !["electronic","electronica","dance","house","unknown","other","edm"].contains($0) }
        if let specific {
            return (aliases[specific] ?? (parts.count == 1 ? raw : specific.capitalized), "File tag · " + raw)
        }
        if let hint, parts.first != "house" || hint.contains("House") {
            return (hint, "Folder · " + folder + (raw.isEmpty ? "" : "  /  File tag · " + raw))
        }
        return (raw.isEmpty ? nil : raw, raw.isEmpty ? "No genre tag" : "File tag · " + raw)
    }
}
