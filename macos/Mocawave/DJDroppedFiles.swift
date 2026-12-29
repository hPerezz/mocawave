import Foundation

/// Files dragged from the Finder onto a playlist, a set or a folder, on screen or in the left menu.
extension DJBrowserSession {
    /// Whether files dropped on this page go into it. On the others they go to the library.
    func takesFiles(_ place: Source) -> Bool {
        switch place {
        case .liveSet(let id): return sets.sets.contains { $0.id == id }
        case .folder(let list): return folders[list] != nil
        default: return false
        }
    }

    /// Beside which song of a playlist the files were let go.
    struct Spot { let track: URL, after: Bool }

    func take(_ files: [URL], into place: Source, beside spot: Spot? = nil) async {
        importsInProgress += 1
        defer { importsInProgress -= 1 }
        let songs = await songs(in: files)
        guard !songs.isEmpty else { importFeedback = String(localized: "Could not be added: \(files.count)"); return }
        switch place {
        case .liveSet(let id):
            keep(all: songs)
            add(songs.map(\.standardizedFileURL), toSet: id)
        case .folder(let list) where playlistURLs.contains(list):
            keep(all: songs)
            let new = songs.map(\.standardizedFileURL).filter { !holds($0, in: list) }
            guard !new.isEmpty else { importFeedback = String(localized: "Already in “\(listName(list))”"); return }
            add(new, toPlaylist: list)
            var spot = spot
            for song in new {
                guard let beside = spot, moveTrack(folder: list, source: song, target: beside.track, after: beside.after) else { break }
                spot = .init(track: song, after: true)
            }
        case .folder(let folder):
            for song in songs { await add(song.standardizedFileURL, toFolder: folder).value }
        default: break
        }
    }

    /// The songs themselves, the ones inside folders, and the ones of playlist files, each once.
    private func songs(in files: [URL]) async -> [URL] {
        var found: [URL] = []
        for file in files {
            switch DJLibraryImport.kind(of: file) {
            case .audio: found.append(file)
            case .folder: found += (try? await Task.detached(priority: .userInitiated) { try DJBrowserView.audioFiles(in: file) }.value) ?? []
            case .playlist:
                _ = try? importPlaylist(file)
                refreshPlaylists()
                found += folders[file.standardizedFileURL] ?? []
            case .unsupported: break
            }
        }
        var seen = Set<URL>()
        return found.filter { seen.insert($0.standardizedFileURL).inserted }
    }
}
