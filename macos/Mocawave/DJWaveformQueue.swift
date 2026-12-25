import Combine
import CryptoKit
import Foundation
import Darwin

@MainActor
final class DJWaveformQueue: ObservableObject {
    @Published private(set) var results: [URL: DJWaveformBars] = [:]

    private let directory: URL
    private let reader: @Sendable (URL) -> DJWaveformBars?
    private var references: [URL: Int] = [:]
    private var waiting: [URL] = []
    private var current: URL?
    private var decoding: Task<DJWaveformBars?, Never>?

    init(cacheDirectory: URL? = nil,
         reader: @escaping @Sendable (URL) -> DJWaveformBars? = DJWaveformReader.bars) {
        directory = cacheDirectory ?? FileManager.default.urls(for: .applicationSupportDirectory,
                                                               in: .userDomainMask)[0]
            .appendingPathComponent("Mocawave-1.6/DJWaveforms", isDirectory: true)
        self.reader = reader
    }

    func request(_ incoming: URL) {
        guard incoming.isFileURL else { return }
        let url = incoming.standardizedFileURL
        references[url, default: 0] += 1
        guard references[url] == 1 else { return }
        waiting.append(url)
        startNext()
    }

    func release(_ incoming: URL) {
        guard incoming.isFileURL else { return }
        let url = incoming.standardizedFileURL
        guard let count = references[url] else { return }
        if count > 1 {
            references[url] = count - 1
            return
        }
        references.removeValue(forKey: url)
        waiting.removeAll { $0 == url }
        if current == url { decoding?.cancel() }
        results.removeValue(forKey: url)
    }

    func refreshVisible(in urls: [URL]) {
        for incoming in urls {
            let url = incoming.standardizedFileURL
            guard references[url] != nil else { continue }
            if current == url { decoding?.cancel() }
            if !waiting.contains(url) { waiting.append(url) }
        }
        startNext()
    }

    private func startNext() {
        guard current == nil, !waiting.isEmpty else { return }
        let url = waiting.removeFirst()
        current = url
        let directory = directory
        let read = reader
        let show: @Sendable (DJWaveformBars) -> Void = { [weak self] plain in
            guard let self else { return }
            Task { @MainActor in
                if self.references[url] != nil, self.results[url] == nil { self.results[url] = plain }
            }
        }
        let task = Task.detached(priority: .utility) {
            Self.cachedBars(url, directory: directory, reader: read) { plain in
                // Saved before there were bands: worth showing while they are read.
                show(plain)
            }
        }
        decoding = task
        Task { [weak self] in
            let bars = await task.value
            guard let self else { return }
            if !task.isCancelled, self.references[url] != nil, self.results[url] != bars {
                self.results[url] = bars
            }
            self.current = nil
            self.decoding = nil
            self.startNext()
        }
    }

    private nonisolated struct FileStamp: Codable, Equatable, Sendable {
        let size: Int
        let modified: Date
        let inode: UInt64
        let changed: Date
    }

    private nonisolated struct Entry: Codable, Sendable {
        let version: Int
        let path: String
        let stamp: FileStamp
        let bars: [Float]
        var low: [UInt8]? = nil
        var mid: [UInt8]? = nil
        var high: [UInt8]? = nil
    }

    nonisolated private static func stamp(_ url: URL) -> FileStamp? {
        let fresh = URL(fileURLWithPath: url.path)
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey,
                                         .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
        guard let values = try? fresh.resourceValues(forKeys: keys), values.isRegularFile == true,
              let size = values.fileSize, let modified = values.contentModificationDate else { return nil }
        if values.isUbiquitousItem == true,
           values.ubiquitousItemDownloadingStatus != .downloaded,
           values.ubiquitousItemDownloadingStatus != .current { return nil }
        var information = stat()
        guard stat(url.path, &information) == 0 else { return nil }
        let changed = Date(timeIntervalSince1970: Double(information.st_ctimespec.tv_sec)
                           + Double(information.st_ctimespec.tv_nsec) / 1_000_000_000)
        return FileStamp(size: size, modified: modified, inode: UInt64(information.st_ino), changed: changed)
    }

    nonisolated private static func valid(_ bars: DJWaveformBars) -> Bool {
        bars.levels.count == 96 && bars.levels.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 }
            && [bars.low, bars.mid, bars.high].allSatisfy { $0.map { $0.count == 96 } ?? true }
    }

    nonisolated private static func cachedBars(
        _ url: URL, directory: URL, reader: @Sendable (URL) -> DJWaveformBars?, early: @Sendable (DJWaveformBars) -> Void
    ) -> DJWaveformBars? {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard !Task.isCancelled, let before = stamp(url) else { return nil }
        let version = 3
        var plain: DJWaveformBars?
        let digest = SHA256.hash(data: Data(url.path.utf8)).map { String(format: "%02x", $0) }.joined()
        let file = directory.appendingPathComponent(digest + ".json")
        if let data = try? Data(contentsOf: file),
           let entry = try? JSONDecoder().decode(Entry.self, from: data),
           [2, version].contains(entry.version), entry.path == url.path, entry.stamp == before, stamp(url) == before {
            let saved = DJWaveformBars(levels: entry.bars, low: entry.low, mid: entry.mid, high: entry.high)
            if valid(saved) {
                if entry.version == version { return saved }
                plain = saved
                early(saved)
            }
        }

        guard !Task.isCancelled, let bars = reader(url), !Task.isCancelled,
              valid(bars), stamp(url) == before else { return plain }
        let entry = Entry(version: version, path: url.path, stamp: before, bars: bars.levels, low: bars.low, mid: bars.mid, high: bars.high)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(entry).write(to: file, options: .atomic)
        } catch {
            // The visible row can still use the waveform without a disk cache.
        }
        return bars
    }
}
