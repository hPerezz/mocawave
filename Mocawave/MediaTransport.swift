import Combine
import Foundation
import MediaPlayer

/// Owns the system media session for the tab that actually started playback.
@MainActor
final class MediaTransport {
    static let shared = MediaTransport()

    enum Command {
        case play, pause, toggle

        func shouldPlay(isPlaying: Bool) -> Bool {
            switch self {
            case .play: return true
            case .pause: return false
            case .toggle: return !isPlaying
            }
        }
    }

    struct Snapshot: Equatable {
        let id: UUID
        let title: String
        let artist: String?
        let duration: Double
        let rate: Double
        let defaultRate: Double
    }

    private var previous: (snapshot: Snapshot, elapsed: Double, date: Date)?

    private weak var store: TabStore?
    struct Target: Equatable {
        let id: UUID
        let url: URL
    }

    static func selectTarget(playing: Target?, available: [Target], previous: Target?) -> Target? {
        if let playing { return playing }
        guard let previous, available.contains(previous) else { return nil }
        return previous
    }

    private var lastTarget: Target?
    private var timer: AnyCancellable?
    private var handlers: [(MPRemoteCommand, Any)] = []

    func start(store: TabStore) {
        guard timer == nil else { return }
        self.store = store
        timer = Timer.publish(every: 0.25, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in self?.refresh() }
        refresh()
    }

    private func currentTarget() -> PlayerTab? {
        guard let store else { return nil }
        let available = store.tabs.compactMap { tab in
            tab.viewModel.loadedURL.map { Target(id: tab.id, url: $0) }
        }
        let playing = store.tabs.first { $0.viewModel.isPlaying && $0.viewModel.loadedURL != nil }
            .flatMap { tab in tab.viewModel.loadedURL.map { Target(id: tab.id, url: $0) } }
        guard let target = Self.selectTarget(playing: playing, available: available, previous: lastTarget) else {
            return nil
        }
        lastTarget = target
        return store.tabs.first { $0.id == target.id }
    }

    func playbackStarted(in tab: PlayerTab) {
        guard store?.tabs.contains(where: { $0.id == tab.id }) == true,
              let url = tab.viewModel.loadedURL else { return }
        lastTarget = Target(id: tab.id, url: url)
    }

    func refresh() {
        guard let tab = currentTarget() else {
            if lastTarget != nil {
                lastTarget = nil
                releaseSession()
            }
            return
        }
        if handlers.isEmpty {
            registerCommands()
        }

        let player = tab.viewModel
        guard let url = player.loadedURL else { return }
        let snapshot = Snapshot(id: tab.id,
                                title: player.embeddedTitle ?? url.deletingPathExtension().lastPathComponent,
                                artist: player.embeddedArtist, duration: player.duration,
                                rate: player.isPlaying ? Double(player.playbackRate) : 0,
                                defaultRate: Double(player.playbackRate))
        let now = Date()
        let elapsed = player.currentTime
        if let previous, previous.snapshot == snapshot {
            let expected = previous.elapsed + now.timeIntervalSince(previous.date) * snapshot.rate
            if abs(expected - elapsed) < 0.5 { return }
        }
        previous = (snapshot, elapsed, now)
        let center = MPNowPlayingInfoCenter.default()
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: snapshot.title,
            MPMediaItemPropertyPlaybackDuration: player.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: player.currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: player.isPlaying ? Double(player.playbackRate) : 0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: Double(player.playbackRate)
        ]
        if let artist = snapshot.artist {
            info[MPMediaItemPropertyArtist] = artist
        }
        center.nowPlayingInfo = info
        center.playbackState = player.isPlaying ? .playing : .paused
    }

    private func registerCommands() {
        let center = MPRemoteCommandCenter.shared()
        for (remote, command) in [(center.playCommand, Command.play),
                                  (center.pauseCommand, .pause),
                                  (center.togglePlayPauseCommand, .toggle)] {
            let handler = Self.callback(for: command, transport: self)
            handlers.append((remote, remote.addTarget(handler: handler)))
            remote.isEnabled = true
        }
    }

    nonisolated private static func callback(for command: Command, transport: MediaTransport)
        -> @Sendable (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        { [weak transport] _ in
            if Thread.isMainThread {
                return MainActor.assumeIsolated { transport?.handle(command) ?? .noSuchContent }
            }
            return DispatchQueue.main.sync { transport?.handle(command) ?? .noSuchContent }
        }
    }

    private func handle(_ command: Command) -> MPRemoteCommandHandlerStatus {
        guard let player = currentTarget()?.viewModel else { return .noSuchContent }
        let shouldPlay = command.shouldPlay(isPlaying: player.isPlaying)
        if shouldPlay != player.isPlaying {
            player.togglePlay()
        }
        refresh()
        return player.isPlaying == shouldPlay ? .success : .commandFailed
    }

    private func releaseSession() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
        for (command, handler) in handlers {
            command.removeTarget(handler)
            command.isEnabled = false
        }
        handlers.removeAll()
        previous = nil
    }
}
