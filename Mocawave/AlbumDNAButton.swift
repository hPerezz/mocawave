#if MOCA_LIVE_DEV
import SwiftUI

extension AlbumDNAIndex {
    static func readLocal() throws -> Self {
        let folder = StemExport.root.deletingLastPathComponent()
        let file = folder.appendingPathComponent("DNA/rufus-surrender/browser-1.5.json")
        let index = try JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
        guard !index.tracks.isEmpty, Set(index.tracks.map(\.id)).count == index.tracks.count,
              index.tracks.allSatisfy({ $0.duration > 0 && $0.duration < 86400 }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return index
    }

    static func loop(start: Double, end: Double, reference: Double, decoded: Double) -> Range<Double>? {
        guard start.isFinite, end.isFinite, reference.isFinite, decoded.isFinite,
              start >= 0, end <= reference, abs(decoded - reference) < 0.5,
              min(decoded, end) - start >= 0.25 else { return nil }
        return start..<min(decoded, end)
    }

    static func audioURL(_ source: String, under music: URL) -> URL? {
        let url = URL(fileURLWithPath: source).standardizedFileURL.resolvingSymlinksInPath()
        guard source.hasPrefix("/"), url.path.hasPrefix(music.resolvingSymlinksInPath().path + "/"),
              url.pathExtension.lowercased() == "mp3",
              (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
        return url
    }
}

struct AlbumDNAButton: View {
    @Binding var shown: Bool

    var body: some View {
        Button { shown = true } label: {
            Label("DNA", systemImage: "waveform.path.ecg").font(.system(size: 11, weight: .semibold))
        }
        .buttonStyle(.plain).foregroundColor(MocaTheme.Stem.bass)
        .help("Compare tracks on Surrender and loop eight bars")
    }
}

struct AlbumDNAPresenter: View {
    @ObservedObject var tabs: TabStore

    var body: some View {
        Color.clear.popover(isPresented: $tabs.showingAlbumDNA, arrowEdge: .top) {
            AlbumDNAComparison(tabs: tabs)
        }
    }
}

private struct AlbumDNAComparison: View {
    @ObservedObject var tabs: TabStore
    @State private var index: AlbumDNAIndex?
    @State private var failure = false

    var body: some View {
        Group {
            if let index {
                AlbumDNAView(index: index, player: tabs.selected.viewModel, onSelect: play)
            } else {
                Text("Surrender DNA is unavailable. Check the local index in Music/Mocawave/DNA.")
                    .frame(width: 260).padding()
            }
        }
        .onAppear { index = try? AlbumDNAIndex.readLocal() }
        .alert("Could not open this passage", isPresented: $failure) {
            Button("OK", role: .cancel) {}
        } message: { Text("Check the original track in Music and the length of the selection.") }
    }

    private func play(_ id: String, _ start: Double, _ end: Double) {
        let music = StemExport.root.deletingLastPathComponent().deletingLastPathComponent()
        guard let track = index?.tracks.first(where: { $0.id == id }),
              let source = track.source, let url = AlbumDNAIndex.audioURL(source, under: music),
              start >= 0, end - start >= 0.25, end <= track.duration else {
            failure = true
            return
        }
        let target = tabs.open(url, select: false, autoplay: false)
        let player = target.viewModel
        guard player.loadedURL?.standardizedFileURL == url.standardizedFileURL,
              !player.isPreparingAudio,
              let range = AlbumDNAIndex.loop(start: start, end: end, reference: track.duration,
                                             decoded: player.duration) else { failure = true; return }
        let previousID = tabs.selectedID
        tabs.selectedID = target.id
        tabs.prepareAlbumDNAPassage(from: previousID)
        player.setStudioLoop(range)
        if let actualLoop = player.studioLoop, let loadedURL = player.loadedURL {
            target.requestAlbumDNAPassage(actualLoop, source: loadedURL)
        }
        if !player.isPlaying { player.play() }
    }
}
#endif
