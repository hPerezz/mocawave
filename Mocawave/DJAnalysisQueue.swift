import AVFoundation
import Combine
import Foundation

struct DJTrackMetadata: Equatable, Sendable {
    let title: String?
    let artist: String?
    let duration: Double?
}

@MainActor
final class DJAnalysisQueue: ObservableObject {
    @Published private(set) var pending: [URL] = []
    @Published private(set) var results: [URL: DJTrackMetadata] = [:]
    @Published private(set) var failed: Set<URL> = []

    private var known: Set<URL> = []
    private var pendingIndices: [URL: Int] = [:]
    private var work: [URL] = []
    private var nextIndex = 0
    private var running = false

    func enqueue(_ urls: [URL]) {
        let additions = urls.compactMap { incoming -> URL? in
            guard incoming.isFileURL else { return nil }
            let url = incoming.standardizedFileURL
            return known.insert(url).inserted ? url : nil
        }
        guard !additions.isEmpty else { return }

        for (index, url) in additions.enumerated() {
            pendingIndices[url] = pending.count + index
        }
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
            let metadata = await Task.detached(priority: .utility) {
                await Self.readMetadata(url)
            }.value
            if let metadata {
                results[url] = metadata
            } else {
                failed.insert(url)
            }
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

    nonisolated private static func readMetadata(_ url: URL) async -> DJTrackMetadata? {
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
        let seconds = duration.seconds

        return DJTrackMetadata(title: title, artist: artist,
                               duration: seconds.isFinite && seconds >= 0 ? seconds : nil)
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
