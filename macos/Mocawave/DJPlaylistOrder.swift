import Foundation

/// Persists the browser's ordering independently of the audio files.
@MainActor
final class DJPlaylistOrder {
    nonisolated deinit {}

    private let defaults: UserDefaults
    private let folderKey = "DJPlaylistOrder.folders.v1"
    private let playlistKey = "DJPlaylistOrder.playlists.v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func restore(folder: URL, scanned: [URL]) -> [URL] {
        restore(source: folder, scanned: scanned, playlist: false)
    }

    func restore(playlist: URL, scanned: [URL]) -> [URL] {
        restore(source: playlist, scanned: scanned, playlist: true)
    }

    private func restore(source: URL, scanned: [URL], playlist: Bool) -> [URL] {
        guard source.isFileURL else { return [] }
        let path = Self.canonicalPath(source)
        let root = playlist ? nil : path
        let key = playlist ? playlistKey : folderKey
        let available = AvailableTracks(scanned, root: root)
        let orders = savedOrders(key: key)
        let previous = orders[path] ?? []
        let order = merge(previous, with: available.paths, root: root)
        if !playlist || orders[path] != nil {
            save(order, source: path, orders: orders, key: key)
        }
        return order.compactMap { available.byPath[$0] }
    }

    func move(folder: URL, tracks: [URL], source: URL, target: URL, after: Bool) -> [URL] {
        move(sourceURL: folder, tracks: tracks, source: source, target: target, after: after, playlist: false)
    }

    func move(playlist: URL, tracks: [URL], source: URL, target: URL, after: Bool) -> [URL] {
        move(sourceURL: playlist, tracks: tracks, source: source, target: target, after: after, playlist: true)
    }

    private func move(sourceURL: URL, tracks: [URL], source: URL, target: URL, after: Bool, playlist: Bool) -> [URL] {
        guard sourceURL.isFileURL else { return [] }
        let path = Self.canonicalPath(sourceURL)
        let root = playlist ? nil : path
        let key = playlist ? playlistKey : folderKey
        let available = AvailableTracks(tracks, root: root)
        let orders = savedOrders(key: key)
        let previous = orders[path] ?? []
        var order = merge(previous, with: available.paths, root: root)

        if let sourcePath = available.path(for: source, root: root),
           let targetPath = available.path(for: target, root: root),
           sourcePath != targetPath,
           available.byPath[sourcePath] != nil,
           available.byPath[targetPath] != nil {
            order.removeAll { $0 == sourcePath }
            if let destination = order.firstIndex(of: targetPath) {
                order.insert(sourcePath, at: destination + (after ? 1 : 0))
            }
            save(order, source: path, orders: orders, key: key)
        }

        return order.compactMap { available.byPath[$0] }
    }

    private func savedOrders(key: String) -> [String: [String]] {
        defaults.dictionary(forKey: key) as? [String: [String]] ?? [:]
    }

    private func save(_ order: [String], source: String, orders: [String: [String]], key: String) {
        guard order != (orders[source] ?? []) else { return }
        var updatedOrders = orders
        updatedOrders[source] = order
        defaults.set(updatedOrders, forKey: key)
    }

    private func merge(_ previous: [String], with paths: [String], root: String?) -> [String] {
        var seen = Set<String>()
        let validPaths = previous.filter { Self.isWithinRoot($0, root: root) }
        return (validPaths + paths).filter { seen.insert($0).inserted }
    }

    /// Resolve each unique input once, preserving the caller's original URL and scan order.
    private struct AvailableTracks {
        private(set) var paths: [String] = []
        private(set) var byPath: [String: URL] = [:]
        private var byURL: [URL: String] = [:]
        private var seenURLs = Set<URL>()

        init(_ tracks: [URL], root: String?) {
            for track in tracks where seenURLs.insert(track).inserted {
                guard let path = DJPlaylistOrder.trackPath(track, root: root) else { continue }
                byURL[track] = path
                if byPath[path] == nil {
                    paths.append(path)
                    byPath[path] = track
                }
            }
        }

        func path(for url: URL, root: String?) -> String? {
            if seenURLs.contains(url) {
                return byURL[url]
            }
            return DJPlaylistOrder.trackPath(url, root: root)
        }
    }

    private nonisolated static func canonicalPath(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    private nonisolated static func trackPath(_ url: URL, root: String?) -> String? {
        guard url.isFileURL else { return nil }
        let path = root == nil ? url.standardizedFileURL.path : canonicalPath(url)
        return isWithinRoot(path, root: root) ? path : nil
    }

    private nonisolated static func isWithinRoot(_ path: String, root: String?) -> Bool {
        guard let root else { return path.hasPrefix("/") }
        let prefix = root.hasSuffix("/") ? root : root + "/"
        return path != root && path.hasPrefix(prefix)
    }
}
