import CryptoKit
import Foundation

/// The same file kept in more than one folder is one song in the library.
nonisolated enum DJCopies {
    /// Each extra copy, and the one shown in its place: the first by path. Only files that are the same
    /// byte for byte count, so two versions of a song stay two songs.
    static func find(in tracks: Set<URL>) -> [URL: URL] {
        var groups = [tracks.sorted { $0.path < $1.path }]
        // Cheapest first: most files are ruled out by their size and never opened.
        for key in [size, middle, whole] {
            groups = groups.flatMap { group -> [[URL]] in
                var alike: [Data: [URL]] = [:]
                for url in group {
                    if Task.isCancelled { return [] }
                    if let key = key(url) { alike[key, default: []].append(url) }
                }
                return alike.values.filter { $0.count > 1 }
            }
        }
        var copies: [URL: URL] = [:]
        for group in groups { for url in group.dropFirst() { copies[url] = group[0] } }
        return copies
    }

    private static func bytes(_ url: URL) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue
    }

    private static func size(_ url: URL) -> Data? {
        // Empty files are alike without being the same song.
        bytes(url).flatMap { $0 > 0 ? Data("\($0)".utf8) : nil }
    }

    private static func middle(_ url: URL) -> Data? {
        guard let size = bytes(url), let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard (try? file.seek(toOffset: UInt64(size / 2))) != nil, let data = try? file.read(upToCount: 1 << 16) else { return nil }
        return Data("\(size) ".utf8) + SHA256.hash(data: data)
    }

    private static func whole(_ url: URL) -> Data? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        var hash = SHA256()
        do {
            while try autoreleasepool(invoking: {
                guard !Task.isCancelled, let data = try file.read(upToCount: 1 << 20), !data.isEmpty else { return false }
                hash.update(data: data)
                return true
            }) {}
        } catch { return nil }
        return Task.isCancelled ? nil : Data(hash.finalize())
    }
}
