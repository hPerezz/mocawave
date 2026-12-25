import CryptoKit
import Foundation

/// The music a set can be made from.
@MainActor
enum DJSetCatalogue {
    /// Tracks beside the given ones: that is usually where the rest of the pack is.
    static func nearby(_ tracks: [URL]) async -> [URL] {
        guard let music = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first?.resolvingSymlinksInPath() else { return [] }
        let folders = Set(tracks.map { $0.deletingLastPathComponent() }).filter { $0.path.hasPrefix(music.path + "/") }
        return await Task.detached(priority: .userInitiated) {
            folders.sorted { $0.path < $1.path }.flatMap { (try? DJBrowserView.audioFiles(in: $0)) ?? [] }.prefix(600).map(\.standardizedFileURL)
        }.value
    }

    /// The library, every set and the folders around them, one copy of each song. `first` wins over copies.
    static func gather(_ session: DJBrowserSession, sets: [DJLiveSet], first: [URL]) async -> [URL] {
        let known = first + session.allTracks + sets.flatMap { $0.order + ($0.bench ?? []) }
        let found = await nearby(known)
        var songs = Set<String>()
        // What the artist already put in this set stays; anything else they turned down is not offered again.
        let chosen = Set(first)
        return (known + found).filter { (chosen.contains($0) || !session.signals.avoids($0)) && songs.insert($0.deletingPathExtension().lastPathComponent.lowercased()).inserted }
    }
}

/// The short names chats use for tracks.
@MainActor
final class DJTrackNames {
    private var ids: [URL: String] = [:]
    private var urls: [String: URL] = [:]

    // Avoid the back-deployed isolated deinit trampoline on older macOS runtimes.
    nonisolated deinit {}

    /// The same in every launch, because a chat outside the app may come back to a track days later.
    func id(of url: URL) -> String {
        if let id = ids[url] { return id }
        let id = (7...64).lazy.map { "t" + Self.short(url, $0) }.first { self.urls[$0] == nil }!
        ids[url] = id
        urls[id] = url
        return id
    }

    func track(_ id: String) -> URL? { urls[id] }

    static func short(_ url: URL, _ length: Int = 7) -> String {
        String(SHA256.hash(data: Data(url.standardizedFileURL.path.utf8)).map { String(format: "%02x", $0) }.joined().prefix(length))
    }

    /// Seconds into the track where it hits: its measured drop, or a little before the middle.
    func impact(_ track: URL, session: DJBrowserSession) async -> Double {
        let shape: DJTrackShape
        if let known = session.signals.shapes[track] { shape = known }
        else { shape = await session.signals.shape(track, bpm: session.queue.results[track]?.bpm) }
        return shape.mainDrop ?? 0.45 * (session.queue.results[track]?.duration ?? DJSetSchedule.assumedDuration)
    }
}
