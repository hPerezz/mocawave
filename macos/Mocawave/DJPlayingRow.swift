import SwiftUI

/// How the track in the player stands out in every list: sets, playlists, all tracks and search.
/// Each piece watches the player on its own, so playback redraws only them.
struct DJPlayingMark: View {
    @ObservedObject var vm: AudioPlayerViewModel

    var body: some View {
        // Same width in both, so the title does not move on pause.
        Image(systemName: vm.isPlaying ? "speaker.wave.2.fill" : "speaker.fill")
            .foregroundStyle(Color.accentColor).font(.system(size: 10)).frame(width: 15, alignment: .leading)
            .accessibilityLabel(vm.isPlaying ? Text("Playing now") : Text("Paused here"))
    }
}

/// The waveform of a row. In the row that is playing it has its "now" line. A click goes to that point of the track.
struct DJRowWaveform: View {
    let queue: DJWaveformQueue
    let url: URL
    let player: AudioPlayerViewModel?
    /// How long the track is, when it is not in the player yet.
    let length: Double?
    /// Plays the track from a second of it.
    let play: (Double) -> Void

    var body: some View {
        Group {
            if let player { Moving(vm: player, queue: queue, url: url) } else { DJWaveformThumbnail(queue: queue, url: url) }
        }
        .jumps { part in
            // What is in the player only moves: paused stays paused.
            if let player, player.duration > 0 { player.seekToFraction(part) } else if let length, length > 0 { play(part * length) }
        }
    }

    private struct Moving: View {
        @ObservedObject var vm: AudioPlayerViewModel
        let queue: DJWaveformQueue
        let url: URL

        var body: some View {
            DJWaveformThumbnail(queue: queue, url: url, progress: vm.duration > 0 ? vm.currentTime / vm.duration : nil, playhead: .accentColor)
        }
    }
}

extension View {
    /// A click on a wave, as a part of it from 0 to 1.
    func jumps(_ go: @escaping (Double) -> Void) -> some View {
        GeometryReader { room in
            frame(width: room.size.width, height: room.size.height)
                .contentShape(Rectangle())
                // Before the row's own clicks: two clicks here are two places, not "play from the start".
                .highPriorityGesture(DragGesture(minimumDistance: 0).onEnded { hand in
                    guard abs(hand.translation.width) < 4, abs(hand.translation.height) < 4, room.size.width > 0 else { return }
                    go(min(max(hand.location.x / room.size.width, 0), 1))
                })
        }
        .help("Click to jump")
    }
}

/// Behind a row: chosen, playing, or both. The bar on the left is only for the one that plays.
struct DJRowGround: View {
    let selected: Bool
    let playing: Bool

    var body: some View {
        Color.accentColor.opacity(selected ? 0.19 : playing ? 0.10 : 0)
            .overlay(alignment: .leading) { if playing { Color.accentColor.frame(width: 3) } }
    }
}
