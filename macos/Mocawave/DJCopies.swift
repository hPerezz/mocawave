import CryptoKit
import Foundation

/// The same recording kept in more than one folder is one song in the library.
nonisolated enum DJCopies {
    /// Each extra copy, and the one shown in its place: the first by path. Only files whose
    /// sound is the same byte for byte count, so two versions of a song stay two songs. The tags of an MP3 do not matter:
    /// other programs write a key or a cue in one copy and not in the other.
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

    /// Where the sound is: the whole file, or an MP3 without the tags before and after it.
    static func sound(_ url: URL) -> Range<Int>? {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue, size > 0 else { return nil }
        guard url.pathExtension.lowercased() == "mp3", let file = try? FileHandle(forReadingFrom: url) else { return 0..<size }
        defer { try? file.close() }
        func read(_ at: Int, _ count: Int) -> [UInt8] {
            guard at >= 0, (try? file.seek(toOffset: UInt64(at))) != nil else { return [] }
            return (try? file.read(upToCount: count)).flatMap { $0 }.map([UInt8].init) ?? []
        }
        var start = 0, end = size
        while case let head = read(start, 10), head.count == 10, head.starts(with: Array("ID3".utf8)) {
            start += 10 + head[6...9].reduce(0) { $0 << 7 | Int($1 & 0x7F) } + (head[5] & 0x10 != 0 ? 10 : 0)
        }
        // Some programs leave zeros between the tag and the sound.
        while case let block = read(start, 4096), !block.isEmpty {
            let zeros = block.prefix { $0 == 0 }.count
            start += zeros
            if zeros < block.count { break }
        }
        while end > start {
            if end - start > 128, read(end - 128, 3) == Array("TAG".utf8) { end -= 128; continue }
            let foot = read(end - 32, 32)
            guard foot.count == 32, foot.starts(with: Array("APETAGEX".utf8)) else { break }
            func number(_ at: Int) -> Int { (0..<4).reduce(0) { $0 | Int(foot[at + $1]) << (8 * $1) } }
            end -= max(32, number(12) + (foot[23] & 0x80 != 0 ? 32 : 0))
        }
        return start < end ? start..<end : 0..<size
    }

    private static func size(_ url: URL) -> Data? {
        // Empty files are alike without being the same song.
        sound(url).map { Data("\($0.count)".utf8) }
    }

    private static func middle(_ url: URL) -> Data? {
        guard let sound = sound(url), let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        let half = sound.lowerBound + sound.count / 2
        guard (try? file.seek(toOffset: UInt64(half))) != nil, let data = try? file.read(upToCount: min(1 << 16, sound.upperBound - half)) else { return nil }
        return Data("\(sound.count) ".utf8) + SHA256.hash(data: data)
    }

    private static func whole(_ url: URL) -> Data? {
        guard let sound = sound(url), let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        var hash = SHA256(), left = sound.count
        do {
            try file.seek(toOffset: UInt64(sound.lowerBound))
            while try autoreleasepool(invoking: {
                guard !Task.isCancelled, left > 0, let data = try file.read(upToCount: min(1 << 20, left)), !data.isEmpty else { return false }
                hash.update(data: data)
                left -= data.count
                return true
            }) {}
        } catch { return nil }
        return Task.isCancelled ? nil : Data(hash.finalize())
    }
}
