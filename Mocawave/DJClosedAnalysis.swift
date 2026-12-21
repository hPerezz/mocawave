import Foundation

/// A cache-only snapshot for tracks that need not be opened in the player.
nonisolated struct DJClosedAnalysis: Sendable {
    let bpm: Int
    let camelot: String
    let cueAnalysis: CueAnalysis?
    let duration: Double?

    private struct Stamp: Equatable, Sendable {
        let size: UInt64
        let date: Date
    }

    static func lookup(_ urls: [URL], audio: AudioCache = .shared, cues: CueStore = .shared, metadataDirectory: URL? = nil) async -> [URL: DJClosedAnalysis] {
        let task = Task.detached(priority: .utility) {
            var result: [URL: DJClosedAnalysis] = [:]
            for url in urls {
                guard !Task.isCancelled else { return [:] as [URL: DJClosedAnalysis] }
                if let analysis = await lookupOne(url, audio: audio, cues: cues, metadataDirectory: metadataDirectory) {
                    result[url] = analysis
                }
            }
            return result
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private static func lookupOne(_ url: URL, audio: AudioCache, cues: CueStore, metadataDirectory: URL?) async -> DJClosedAnalysis? {
        let supportedExtensions: Set<String> = ["mp3", "wav", "aac", "m4a", "flac", "aif", "aiff"]
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost",
              supportedExtensions.contains(url.pathExtension.lowercased()) else { return nil }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard !Task.isCancelled,
              let before = stamp(for: url),
              let key = AudioCache.trackKey(for: url, requireReadablePrefix: true),
              let (bpm, camelot) = await audio.closedAnalysis(for: key, fileSize: before.size,
                                                              modificationDate: before.date) else { return nil }
        let storedCues = await cues.analysis(for: url)
        let duration = metadataDirectory.flatMap { DJAnalysisQueue.cachedDuration(for: url, directory: $0) }
        guard !Task.isCancelled,
              stamp(for: url) == before,
              AudioCache.trackKey(for: url, requireReadablePrefix: true) == key,
              stamp(for: url) == before else { return nil }
        return DJClosedAnalysis(bpm: bpm, camelot: camelot,
                                cueAnalysis: storedCues?.isCurrent == true ? storedCues?.analysis : nil,
                                duration: duration)
    }

    private static func stamp(for url: URL) -> Stamp? {
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost",
              url.pathExtension.lowercased() != "icloud" else { return nil }
        // Construct a fresh URL to avoid Foundation's cached resource properties.
        let fresh = URL(fileURLWithPath: url.path)
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .isUbiquitousItemKey,
                                         .ubiquitousItemDownloadingStatusKey]
        guard let properties = try? fresh.resourceValues(forKeys: keys),
              properties.isRegularFile == true, properties.isSymbolicLink == false else { return nil }
        if properties.isUbiquitousItem == true,
           properties.ubiquitousItemDownloadingStatus != .current,
           properties.ubiquitousItemDownloadingStatus != .downloaded { return nil }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: fresh.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? UInt64, size > 0,
              let date = attributes[.modificationDate] as? Date else { return nil }
        return Stamp(size: size, date: date)
    }
}
