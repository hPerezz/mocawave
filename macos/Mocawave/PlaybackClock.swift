import AppKit
import Combine
import SwiftUI

/// Where the music is, and how loud, twenty times a second. Apart from the player, so a tick redraws the few things
/// that move and never the rest of the window.
@MainActor final class PlaybackClock: ObservableObject {
    nonisolated deinit {}

    struct Reading: Equatable {
        var currentTime: TimeInterval = 0
        var realtimeLUFS: Float? = nil
        var realtimeAmplitudeDB: Float? = nil
        var faceExpression: Double = 0
    }

    private(set) var reading = Reading()
    /// Something moved while nobody could see it.
    private var owes = false
    private let seen: () -> Bool
    private var watching: AnyCancellable?

    /// `seen` says whether any window of the app is on screen: covered, folded or on another desktop, it is not.
    init(seen: @escaping () -> Bool = { NSApp?.occlusionState.contains(.visible) ?? true }) {
        self.seen = seen
        watching = NotificationCenter.default.publisher(for: NSApplication.didChangeOcclusionStateNotification)
            .sink { [weak self] _ in self?.catchUp() }
    }

    func set(_ next: Reading) {
        guard next != reading else { return }
        let shows = seen()
        if shows { objectWillChange.send() }
        reading = next
        owes = !shows
    }

    func catchUp() {
        guard owes, seen() else { return }
        owes = false
        objectWillChange.send()
    }
}

/// The part of a screen that moves with the music. What is outside stays as it is.
struct Ticking<Content: View>: View {
    @ObservedObject private var clock: PlaybackClock
    private let content: () -> Content

    init(_ player: AudioPlayerViewModel, @ViewBuilder content: @escaping () -> Content) {
        clock = player.clock
        self.content = content
    }

    var body: some View { content() }
}
