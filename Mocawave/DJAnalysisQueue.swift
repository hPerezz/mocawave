import AVFoundation
import Combine
import CryptoKit
import Foundation
import Darwin

nonisolated struct DJTrackMetadata: Codable, Equatable, Sendable {
    let title: String?
    let artist: String?
    let duration: Double?
    let fileGenre: String?

    init(title: String?, artist: String?, duration: Double?, fileGenre: String? = nil) {
        self.title = title
        self.artist = artist
        self.duration = duration
        self.fileGenre = fileGenre
    }
}

@MainActor
final class DJAnalysisQueue: ObservableObject {
    @Published private(set) var pending: [URL] = []
    @Published private(set) var results: [URL: DJTrackMetadata] = [:]
    @Published private(set) var failed: Set<URL> = []

    let cacheDirectory: URL
    private let reader: @Sendable (URL) async -> DJTrackMetadata?
    private var known: Set<URL> = []

    init(cacheDirectory: URL? = nil,
         reader: @escaping @Sendable (URL) async -> DJTrackMetadata? = DJAnalysisQueue.readMetadata) {
        self.cacheDirectory = cacheDirectory ?? FileManager.default.urls(for: .applicationSupportDirectory,
                                                                         in: .userDomainMask)[0]
            .appendingPathComponent("Mocawave-1.6/DJAnalysis", isDirectory: true)
        self.reader = reader
    }
    private var pendingIndices: [URL: Int] = [:]
    private var work: [URL] = []
    private var nextIndex = 0
    private var running = false
    private var active: URL?
    private var refreshActiveRequested = false

    func enqueue(_ urls: [URL], refreshActive: Bool = false) {
        let additions = urls.compactMap { incoming -> URL? in
            guard incoming.isFileURL else { return nil }
            let url = incoming.standardizedFileURL
            if refreshActive, active == url { refreshActiveRequested = true }
            return known.insert(url).inserted ? url : nil
        }
        guard !additions.isEmpty else { return }

        for (index, url) in additions.enumerated() {
            pendingIndices[url] = pending.count + index
        }
        if !failed.isDisjoint(with: additions) { failed.subtract(additions) }
        pending.append(contentsOf: additions)
        work.append(contentsOf: additions)
        guard !running else { return }
        running = true
        Task { await drain() }
    }

    private func drain() async {
        while nextIndex < work.count {
            let url = work[nextIndex]
            nextIndex += 1
            active = url
            let directory = cacheDirectory
            let read = reader
            let metadata = await Task.detached(priority: .utility) {
                await Self.cachedMetadata(url, directory: directory, reader: read)
            }.value
            active = nil
            if refreshActiveRequested {
                refreshActiveRequested = false
                work.append(url)
                continue
            }
            if let metadata {
                results[url] = metadata
            } else {
                results.removeValue(forKey: url)
                failed.insert(url)
            }
            known.remove(url)
            removePending(url)
        }
        work.removeAll()
        nextIndex = 0
        running = false
    }

    // The work list preserves FIFO order. The published pending list is
    // an inventory, so removing a completed URL can use a constant-time swap.
    private func removePending(_ url: URL) {
        guard let index = pendingIndices.removeValue(forKey: url) else { return }
        let lastIndex = pending.count - 1
        if index != lastIndex {
            let moved = pending[lastIndex]
            pending.swapAt(index, lastIndex)
            pendingIndices[moved] = index
        }
        pending.removeLast()
    }

    private nonisolated struct FileStamp: Codable, Equatable {
        let size: Int
        let modified: Date
        let inode: UInt64
        let changed: Date
    }

    private nonisolated struct CacheEntry: Codable {
        let version: Int
        let path: String
        let stamp: FileStamp
        let metadata: DJTrackMetadata
    }

    nonisolated private static func stamp(_ url: URL) -> FileStamp? {
        let fresh = URL(fileURLWithPath: url.path)
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey,
                                        .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
        guard let values = try? fresh.resourceValues(forKeys: keys), values.isRegularFile == true,
              let size = values.fileSize, let modified = values.contentModificationDate else { return nil }
        if values.isUbiquitousItem == true,
           values.ubiquitousItemDownloadingStatus != .current,
           values.ubiquitousItemDownloadingStatus != .downloaded { return nil }
        var information = stat()
        guard stat(url.path, &information) == 0 else { return nil }
        let changed = Date(timeIntervalSince1970: Double(information.st_ctimespec.tv_sec)
                           + Double(information.st_ctimespec.tv_nsec) / 1_000_000_000)
        return FileStamp(size: size, modified: modified, inode: UInt64(information.st_ino), changed: changed)
    }

    nonisolated private static func cacheFile(for url: URL, directory: URL) -> URL {
        let digest = SHA256.hash(data: Data(url.path.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(digest + ".json")
    }

    nonisolated private static func readCache(for url: URL, file: URL,
                                              expectedStamp: FileStamp) -> DJTrackMetadata? {
        guard let data = try? Data(contentsOf: file),
              let entry = try? JSONDecoder().decode(CacheEntry.self, from: data),
              entry.version == 3, entry.path == url.path,
              entry.stamp == expectedStamp else { return nil }
        return entry.metadata
    }

    nonisolated static func cachedDuration(for url: URL, directory: URL) -> Double? {
        guard url.isFileURL else { return nil }
        let url = url.standardizedFileURL
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard let before = stamp(url),
              let duration = readCache(for: url, file: cacheFile(for: url, directory: directory),
                                       expectedStamp: before)?.duration,
              duration.isFinite, duration > 0, stamp(url) == before else { return nil }
        return duration
    }

    nonisolated private static func cachedMetadata(
        _ url: URL, directory: URL, reader: @Sendable (URL) async -> DJTrackMetadata?
    ) async -> DJTrackMetadata? {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard let before = stamp(url) else { return nil }
        let cacheFile = cacheFile(for: url, directory: directory)
        if let metadata = readCache(for: url, file: cacheFile, expectedStamp: before), stamp(url) == before {
            return metadata
        }

        guard let metadata = await reader(url), stamp(url) == before else { return nil }
        let entry = CacheEntry(version: 3, path: url.path, stamp: before, metadata: metadata)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(entry).write(to: cacheFile, options: .atomic)
        } catch {
            // Analysis remains useful even if the optional cache cannot be written.
        }
        return metadata
    }

    nonisolated static func readMetadata(_ url: URL) async -> DJTrackMetadata? {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
        guard let properties = try? url.resourceValues(forKeys: keys),
              properties.isRegularFile == true else { return nil }
        if properties.isUbiquitousItem == true,
           properties.ubiquitousItemDownloadingStatus != .current,
           properties.ubiquitousItemDownloadingStatus != .downloaded {
            return nil
        }

        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration),
              let tracks = try? await asset.loadTracks(withMediaType: .audio),
              !tracks.isEmpty else { return nil }

        let common = (try? await asset.load(.commonMetadata)) ?? []
        let title = await stringValue(common, identifier: .commonIdentifierTitle)
        let artist = await stringValue(common, identifier: .commonIdentifierArtist)
        let metadata = (try? await asset.load(.metadata)) ?? []
        let genre = await embeddedGenre(metadata)
        let seconds = duration.seconds

        return DJTrackMetadata(title: title, artist: artist,
                               duration: seconds.isFinite && seconds >= 0 ? seconds : nil,
                               fileGenre: genre)
    }

    nonisolated private static func embeddedGenre(_ metadata: [AVMetadataItem]) async -> String? {
        let identifiers: [AVMetadataIdentifier] = [
            .id3MetadataContentType, .iTunesMetadataUserGenre, .iTunesMetadataPredefinedGenre
        ]
        for identifier in identifiers {
            for item in AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: identifier) {
                guard let value = try? await item.load(.stringValue) else { continue }
                let genre = value.trimmingCharacters(in: .whitespacesAndNewlines)
                let numericGenre = genre.trimmingCharacters(in: CharacterSet(charactersIn: "()"))
                if !genre.isEmpty,
                   genre.caseInsensitiveCompare("unknown") != .orderedSame,
                   Int(numericGenre) == nil {
                    return genre
                }
            }
        }
        return nil
    }

    nonisolated private static func stringValue(_ metadata: [AVMetadataItem],
                                                identifier: AVMetadataIdentifier) async -> String? {
        for item in AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: identifier) {
            if let value = try? await item.load(.stringValue),
               !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return value
            }
        }
        return nil
    }
}
