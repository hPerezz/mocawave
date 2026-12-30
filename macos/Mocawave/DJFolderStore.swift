import Foundation
import UniformTypeIdentifiers

/// Owns the read-only security scopes for saved folders or audio files.
@MainActor
final class DJFolderStore {
    private struct Record: Codable {
        var path: String
        var bookmark: Data
    }

    enum FolderError: LocalizedError {
        case inaccessible

        var errorDescription: String? {
            "This item could not be accessed. Select it again to renew access."
        }
    }

    private let defaults: UserDefaults
    private let storageKey: String
    private let directories: Bool
    private var records: [Record]
    private var active: [URL] = []

    private(set) var unavailableCount = 0

    /// Every item kept, also the ones that cannot be reached now.
    var paths: [String] { records.map(\.path) }

    func forget(_ path: String) {
        records.removeAll { $0.path == path }
        for url in active where canonicalPath(url) == path { url.stopAccessingSecurityScopedResource() }
        active.removeAll { canonicalPath($0) == path }
        save()
    }

    init(defaults: UserDefaults = .standard, storageKey: String = "DJFolderStore.bookmarks.v1", directories: Bool = true) {
        self.defaults = defaults
        self.storageKey = storageKey
        self.directories = directories
        records = defaults.data(forKey: storageKey)
            .flatMap { try? JSONDecoder().decode([Record].self, from: $0) } ?? []
    }

    deinit {
        for url in active {
            url.stopAccessingSecurityScopedResource()
        }
    }

    func restore() -> [URL] {
        // Acquire the new scopes before releasing the old ones so access is
        // uninterrupted when an already-open folder is restored again.
        var restored: [URL] = []
        var updatedRecords: [Record] = []
        var unavailable = 0

        for var record in records {
            do {
                var stale = false
                let url = try URL(
                    resolvingBookmarkData: record.bookmark,
                    options: [.withSecurityScope, .withoutUI, .withoutMounting],
                    relativeTo: nil,
                    bookmarkDataIsStale: &stale
                )
                guard url.startAccessingSecurityScopedResource() else {
                    throw FolderError.inaccessible
                }

                guard isAccessibleResource(url) else {
                    url.stopAccessingSecurityScopedResource()
                    throw FolderError.inaccessible
                }

                let path = canonicalPath(url)
                if restored.contains(where: { canonicalPath($0) == path }) {
                    url.stopAccessingSecurityScopedResource()
                    continue
                }

                if stale {
                    // Keep the old bookmark if refreshing it fails, allowing
                    // subsequent launches to retry it.
                    if let bookmark = try? makeBookmark(url) {
                        record.bookmark = bookmark
                    }
                }
                record.path = path
                restored.append(url)
            } catch {
                // Preserve offline volumes and revoked bookmarks for retry.
                unavailable += 1
            }
            updatedRecords.append(record)
        }

        for url in active {
            url.stopAccessingSecurityScopedResource()
        }
        active = restored
        records = updatedRecords
        unavailableCount = unavailable
        save()
        return active
    }

    func remember(_ url: URL) throws {
        let started = url.startAccessingSecurityScopedResource()
        var retained = false
        defer {
            if started && !retained {
                url.stopAccessingSecurityScopedResource()
            }
        }
        guard isAccessibleResource(url) else {
            throw FolderError.inaccessible
        }
        let bookmark = try makeBookmark(url)
        let path = canonicalPath(url)
        let replacement = Record(path: path, bookmark: bookmark)
        if let index = records.firstIndex(where: { $0.path == path }) {
            records[index] = replacement
        } else {
            records.append(replacement)
        }
        save()
        if started && !active.contains(where: { canonicalPath($0) == path }) {
            active.append(url)
            retained = true
        }
    }

    private func canonicalPath(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    private func isAccessibleResource(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey]) else { return false }
        return (directories ? values.isDirectory == true : values.isRegularFile == true)
            && FileManager.default.isReadableFile(atPath: url.path)
    }

    private func makeBookmark(_ url: URL) throws -> Data {
        try url.bookmarkData(
            options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
    }

    private func save() {
        if let data = try? JSONEncoder().encode(records) {
            defaults.set(data, forKey: storageKey)
        }
    }
}


nonisolated enum DJLibraryImport {
    static let playlistExtensions: Set<String> = ["m3u", "m3u8"]
    static let audioExtensions: Set<String> = ["mp3", "wav", "aac", "m4a", "flac", "aif", "aiff"]

    enum Kind {
        case folder, audio, playlist, unsupported
    }

    static func kind(of url: URL) -> Kind {
        guard url.isFileURL else { return .unsupported }
        let started = url.startAccessingSecurityScopedResource()
        defer { if started { url.stopAccessingSecurityScopedResource() } }
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey]),
              FileManager.default.isReadableFile(atPath: url.path) else { return .unsupported }
        if values.isDirectory == true { return .folder }
        if values.isRegularFile == true && audioExtensions.contains(url.pathExtension.lowercased()) { return .audio }
        if values.isRegularFile == true && playlistExtensions.contains(url.pathExtension.lowercased()) { return .playlist }
        return .unsupported
    }

    static func fileURL(from item: NSSecureCoding?) -> URL? {
        let url: URL?
        switch item {
        case let value as URL: url = value
        case let value as Data: url = URL(dataRepresentation: value, relativeTo: nil)
        case let value as String:
            url = value.hasPrefix("/") ? URL(fileURLWithPath: value) : URL(string: value)
        default: url = nil
        }
        guard let url, url.isFileURL else { return nil }
        return url
    }

    @MainActor static func collect(_ providers: [NSItemProvider], completion: @escaping @MainActor ([URL?]) -> Void) {
        let group = DispatchGroup()
        var urls = Array<URL?>(repeating: nil, count: providers.count)
        for (index, provider) in providers.enumerated() {
            group.enter()
            // Initiate every load before returning from the drop callback.
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url = fileURL(from: item)
                DispatchQueue.main.async {
                    urls[index] = url
                    group.leave()
                }
            }
        }
        group.notify(queue: .main) {
            completion(urls)
        }
    }
}
