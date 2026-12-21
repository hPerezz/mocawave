import Foundation

/// Owns the read-only security scopes for the lifetime of the DJ browser.
@MainActor
final class DJFolderStore {
    private struct Record: Codable {
        var path: String
        var bookmark: Data
    }

    enum FolderError: LocalizedError {
        case inaccessible

        var errorDescription: String? {
            "The folder could not be accessed. Select it again to renew access."
        }
    }

    private let defaults: UserDefaults
    private let storageKey: String
    private var records: [Record]
    private var active: [URL] = []

    private(set) var unavailableCount = 0

    init(defaults: UserDefaults = .standard, storageKey: String = "DJFolderStore.bookmarks.v1") {
        self.defaults = defaults
        self.storageKey = storageKey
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

                guard isAccessibleDirectory(url) else {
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
        guard isAccessibleDirectory(url) else {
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

    private func isAccessibleDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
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
