import Foundation

/// The tags of a song and the playlists of the catalog say the same: changing one by hand changes the other.
extension DJBrowserSession {
    /// The playlists the app fills, and those beside them in the same folder.
    var catalog: [URL] {
        let own = playlistURLs.filter(shelf.owns), filled = own.filter { organizer.placed[$0.path] != nil }
        let groups = Set(filled.compactMap { shelf.group(of: $0) })
        return own.filter { list in filled.contains(list) || shelf.group(of: list).map(groups.contains) == true }
    }

    /// The fullest one, when two are named after the same tag.
    func catalogList(_ tag: String) -> URL? {
        catalog.filter { DJOrganizer.stands(listName($0), for: tag) }.max { (shelf.entries($0).count, $1.path) < (shelf.entries($1).count, $0.path) }
    }

    private func tag(of list: URL) -> String? {
        guard catalog.contains(list) else { return nil }
        let name = listName(list)
        return DJOrganizer.genre(named: name) ?? (DJTag.moods + DJTag.moments).first { DJOrganizer.stands(name, for: $0) }
    }

    private func edits(_ tracks: [URL]) -> [String: DJTagEdit?] {
        Dictionary(uniqueKeysWithValues: Set(tracks.map(\.path)).map { ($0, signals.book.edits[$0]) })
    }

    /// Puts tags on songs or takes them off. The playlist named after a tag gains or loses the songs with it.
    func setTags(_ tags: [String], _ on: Bool, on tracks: [URL]) {
        let files = Array(Set(tracks + tracks.map(shown))), before = edits(files), songs = Set(tracks.map(shown)).filter(inLibrary)
        files.forEach { signals.set(tags, on, on: $0) }
        var back: [() -> Void] = [], changed: [URL] = []
        for list in tags.compactMap(catalogList) {
            // A playlist may have another copy of the same song.
            let there = shelf.entries(list).map { URL(fileURLWithPath: $0) }.filter { songs.contains(shown($0)) }
            if on {
                let new = songs.subtracting(there.map(shown)).sorted { $0.path < $1.path }
                guard !new.isEmpty else { continue }
                shelf.add(new, to: list)
                organizer.place(new, in: list)
                back.append { [weak self] in
                    new.forEach { _ = self?.shelf.remove($0, from: list) }
                    self?.organizer.unplace(new, in: list)
                }
            } else {
                guard !there.isEmpty else { continue }
                back += there.map { shelf.remove($0, from: list) }
            }
            changed.append(list)
        }
        guard !changed.isEmpty else { return }
        refreshPlaylists()
        let names = changed.map(listName).joined(separator: ", ")
        importFeedback = on ? String(localized: "Added to “\(names)”") : String(localized: "Removed from “\(names)”")
        takeBack = { [weak self] in
            back.reversed().forEach { $0() }
            self?.signals.putBack(before)
            self?.refreshPlaylists()
            self?.importFeedback = nil
        }
    }

    /// Songs put in a playlist of the catalog, or taken out of it, by hand: their tags say so too.
    func followList(_ list: URL, _ on: Bool, _ tracks: [URL]) {
        guard let tag = tag(of: list) else { return }
        // Never put back by itself, whoever put it there first.
        organizer.place(tracks, in: list)
        for track in Set(tracks + tracks.map(shown)) {
            let has = signals.tags(track, queue.results[track])
            // Out of a playlist, a song still is of some genre.
            guard has.all.contains(tag) != on, on || has.genres != [tag] else { continue }
            signals.set([tag], on, on: track)
        }
    }

    /// The playlist on screen, when a track dragged out of it to another one leaves it. The catalog keeps its songs
    /// when they go to a list of something else: only between two genres, or two moods, does a song change places.
    func leaves(_ track: URL, for list: URL) -> URL? {
        guard playlistURLs.contains(list), let here = playlist(holding: track), here != list else { return nil }
        return catalog.contains(here) && shelf.group(of: here) != shelf.group(of: list) ? nil : here
    }

    /// Out of one playlist and into another, with one way back for both.
    func move(_ tracks: [URL], from old: URL, to list: URL) {
        let before = edits(tracks + tracks.map(shown)), there = Set(folders[list] ?? []), known = organizer.placed[list.path] ?? []
        let new = tracks.filter { !there.contains($0) }
        addToPlaylist(tracks, list)
        followList(list, true, tracks)
        let back = tracks.map { shelf.remove($0, from: old) }
        followList(old, false, tracks)
        refreshPlaylists()
        importFeedback = String(localized: "Moved to “\(listName(list))”")
        takeBack = { [weak self] in
            guard let self else { return }
            new.forEach { _ = self.shelf.remove($0, from: list) }
            self.organizer.unplace(new.filter { !known.contains($0.path) }, in: list)
            back.reversed().forEach { $0() }
            self.signals.putBack(before)
            self.refreshPlaylists()
            self.importFeedback = nil
        }
    }

    func take(_ tracks: [URL], outOf list: URL) {
        let before = edits(tracks + tracks.map(shown))
        removeFromPlaylist(tracks, list)
        let back = takeBack
        followList(list, false, tracks)
        takeBack = { [weak self] in
            back?()
            self?.signals.putBack(before)
        }
    }
}
