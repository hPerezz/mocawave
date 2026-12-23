import Foundation

/// Reads the local paths in a UTF-8 M3U/M3U8 playlist, in their listed order.
nonisolated enum DJPlaylistFile {
    enum ReadError: Error {
        case unsupportedURL
        case inputTooLarge
        case invalidUTF8
    }

    struct Report {
        let tracks: [URL]
        let unresolvedCount: Int
    }

    private static let maximumBytes = 4 * 1024 * 1024
    private static let audioExtensions: Set<String> = ["mp3", "wav", "aac", "m4a", "flac", "aif", "aiff"]

    static func read(_ url: URL, allowed: Set<URL>) throws -> [URL] {
        try readReport(url, allowed: allowed).tracks
    }

    struct AuthorizedTracks {
        fileprivate let byPath: [String: URL]

        init(_ allowed: Set<URL>) {
            var byPath: [String: URL] = [:]
            for track in allowed {
                guard track.isFileURL, audioExtensions.contains(track.pathExtension.lowercased()) else { continue }
                let path = track.standardizedFileURL.path
                // Retain the same winner as the previous ascending URL sort.
                if let previous = byPath[path], previous.absoluteString >= track.absoluteString { continue }
                byPath[path] = track
            }
            self.byPath = byPath
        }
    }

    static func readReport(_ url: URL, allowed: Set<URL>) throws -> Report {
        try readReport(url, authorized: AuthorizedTracks(allowed))
    }

    /// `reachable` accepts entries outside the library that the app may open anyway, such as files in
    /// the Music folder. Without it a playlist would hide tracks whose folder was never added.
    static func readReport(_ url: URL, authorized: AuthorizedTracks,
                           reachable: (URL) -> Bool = { _ in false }) throws -> Report {
        guard url.isFileURL else { throw ReadError.unsupportedURL }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maximumBytes + 1) ?? Data()
        guard data.count <= maximumBytes else { throw ReadError.inputTooLarge }
        guard var contents = String(data: data, encoding: .utf8) else { throw ReadError.invalidUTF8 }
        if contents.first == "\u{FEFF}" { contents.removeFirst() }

        let parent = url.deletingLastPathComponent()
        var result: [URL] = []
        var seen = Set<String>()
        var unresolvedCount = 0
        for line in contents.split(whereSeparator: \.isNewline) {
            let entry = line.trimmingCharacters(in: .whitespaces)
            guard !entry.isEmpty, !entry.hasPrefix("#") else { continue }
            guard !entry.contains("\0"), let track = candidate(entry, parent: parent) else {
                unresolvedCount += 1
                continue
            }
            let path = track.standardizedFileURL.path
            if let known = authorized.byPath[path] {
                if seen.insert(path).inserted { result.append(known) }
            } else if audioExtensions.contains(track.pathExtension.lowercased()), reachable(track.standardizedFileURL) {
                if seen.insert(path).inserted { result.append(track.standardizedFileURL) }
            } else {
                unresolvedCount += 1
            }
        }
        return Report(tracks: result, unresolvedCount: unresolvedCount)
    }

    private static func candidate(_ entry: String, parent: URL) -> URL? {
        let track: URL
        if entry.lowercased().hasPrefix("file:") {
            guard let url = URL(string: entry), url.isFileURL,
                  url.host == nil || url.host == "" || url.host?.lowercased() == "localhost",
                  url.path.hasPrefix("/"), url.query == nil, url.fragment == nil else { return nil }
            track = url
        } else {
            guard !entry.hasPrefix("//"), !entry.hasPrefix("\\"),
                  !entry.split(separator: "/").contains(".."),
                  URLComponents(string: entry)?.scheme == nil else { return nil }
            track = entry.hasPrefix("/") ? URL(fileURLWithPath: entry)
                : parent.appendingPathComponent(entry)
        }
        guard !track.path.split(separator: "/").contains("..") else { return nil }
        return track
    }
}
