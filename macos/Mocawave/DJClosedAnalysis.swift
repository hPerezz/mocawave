import Foundation

/// A cache-only look at tracks that need not be opened in the player.
nonisolated enum DJClosedAnalysis {
    private struct Stamp: Equatable, Sendable {
        let size: UInt64
        let date: Date
    }

    static func lookupForExport(_ urls: [URL], cues: CueStore = .shared,
                                metadataDirectory: URL) async -> [URL: DJRekordboxPlan.Source] {
        await lookupVerified(urls) { url, _, _ in
            let duration = DJAnalysisQueue.cachedDuration(for: url, directory: metadataDirectory)
            let storedCues = await cues.analysis(for: url)
            let exportCues = storedCues.map { entry in
                entry.isCurrent ? entry.analysis.cues : entry.analysis.cues.filter(\.isManual)
            } ?? []
            guard duration != nil || !exportCues.isEmpty else { return nil }
            return DJRekordboxPlan.Source(duration: duration, cues: exportCues)
        }
    }

    private static func lookupVerified<Value: Sendable>(
        _ urls: [URL], read: @Sendable @escaping (URL, Stamp, String) async -> Value?
    ) async -> [URL: Value] {
        let task = Task.detached(priority: .utility) {
            var result: [URL: Value] = [:]
            for url in urls {
                guard !Task.isCancelled else { return [:] as [URL: Value] }
                if let analysis = await lookupOne(url, read: read) {
                    result[url] = analysis
                }
            }
            return Task.isCancelled ? [:] : result
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private static func lookupOne<Value: Sendable>(
        _ url: URL, read: @Sendable (URL, Stamp, String) async -> Value?
    ) async -> Value? {
        let supportedExtensions: Set<String> = ["mp3", "wav", "aac", "m4a", "flac", "aif", "aiff"]
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost",
              supportedExtensions.contains(url.pathExtension.lowercased()) else { return nil }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard !Task.isCancelled,
              let before = stamp(for: url),
              let key = AudioCache.trackKey(for: url, requireReadablePrefix: true),
              let result = await read(url, before, key) else { return nil }
        guard !Task.isCancelled,
              stamp(for: url) == before,
              AudioCache.trackKey(for: url, requireReadablePrefix: true) == key,
              stamp(for: url) == before else { return nil }
        return result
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
