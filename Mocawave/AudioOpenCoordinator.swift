import AppKit
import Foundation

/// Finder "Open With", double-clicks and dock drops: songs open in the player of the single window.
@MainActor
final class AudioOpenCoordinator {
    static let shared = AudioOpenCoordinator()

    private init() {}

    func handleExternalOpen(urls: [URL]) {
        guard !urls.isEmpty else { return }
        // Folders and playlists belong in the library; songs open in the player.
        let songs = urls.filter { DJLibraryImport.kind(of: $0) == .audio }
        let packs = urls.filter { [.folder, .playlist].contains(DJLibraryImport.kind(of: $0)) }
        if !songs.isEmpty || packs.isEmpty { TabStore.shared.open(urls: songs.isEmpty ? urls : songs) }
        if !packs.isEmpty {
            TabStore.shared.incoming += packs
            TabStore.shared.showingDJBrowser = true
        }
        NSApp.activate(ignoringOtherApps: true)
    }
}
