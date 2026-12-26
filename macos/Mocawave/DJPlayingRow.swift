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

/// The waveform of a row. In the row that is playing it has its "now" line.
struct DJRowWaveform: View {
    let queue: DJWaveformQueue
    let url: URL
    let player: AudioPlayerViewModel?

    var body: some View {
        if let player { Moving(vm: player, queue: queue, url: url) } else { DJWaveformThumbnail(queue: queue, url: url) }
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

/// Behind a row: chosen, playing, or both. The bar on the left is only for the one that plays.
struct DJRowGround: View {
    let selected: Bool
    let playing: Bool

    var body: some View {
        Color.accentColor.opacity(selected ? 0.19 : playing ? 0.10 : 0)
            .overlay(alignment: .leading) { if playing { Color.accentColor.frame(width: 3) } }
    }
}
