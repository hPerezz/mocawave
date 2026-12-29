import CryptoKit
import Foundation

/// Does for the chats outside the app (Claude, ChatGPT, Codex) what they ask through Mocawave's connector. The names,
/// words and arguments of the tools are in api/src/tools.py. The ones about one set are Moca's own, in DJSetTools.
@MainActor
final class DJToolDesk {
    typealias Refusal = DJSetTools.Refusal

    /// Work that takes minutes, told by get_stems and get_midi.
    private enum Work { case going(String), failed(String) }

    private let session: DJBrowserSession
    private let store: TabStore
    private var stems: [URL: Work] = [:]
    private var midi: [URL: Work] = [:]
    private var library: DJLiveSetStore { session.sets }

    // Avoid the back-deployed isolated deinit trampoline on older macOS runtimes.
    nonisolated deinit {}

    init(session: DJBrowserSession, store: TabStore) {
        self.session = session
        self.store = store
    }

    /// Stays while the window is there.
    func wait() async {
        while !Task.isCancelled {
            let came = await DJSetAgent.asked { call, name, input in
                Task {
                    let answer = await self.answer(name, input)
                    try? await DJSetAgent.finish(call, text: answer.text, failed: answer.failed)
                }
            }
            try? await Task.sleep(nanoseconds: came ? 1_000_000_000 : 5_000_000_000)
        }
    }

    func answer(_ name: String, _ input: [String: Any]) async -> (text: String, failed: Bool) {
        do { return (try await run(name, input), false) }
        catch let refusal as Refusal { return (refusal.text, true) }
        catch { return (error.localizedDescription, true) }
    }

    private func run(_ name: String, _ input: [String: Any]) async throws -> String {
        switch name {
        case "mocawave_status": return status
        case "list_sets":
            let sets = library.sets.map { "\(Self.id($0.id)) | \($0.name) | \($0.order.count) tracks | \($0.minutes) minutes\($0.archived == true ? " | archived" : "")" }
            return sets.isEmpty ? "There are no sets yet. create_set makes one." : sets.joined(separator: "\n")
        case "create_set": return try await create(input)
        case "rename_set":
            let set = try set(input), name = try word(input, "name")
            guard library.edit(set.id, { $0.name = name }) else { throw Refusal(text: "That changed nothing.") }
            return "Done. It was called \(set.name)."
        case "archive_set":
            let set = try set(input), archived = input["archived"] as? Bool ?? true
            library.archive(set.id, archived)
            return archived ? "Archived \(set.name). It is still in list_sets, and archive_set brings it back." : "\(set.name) is back among the sets."
        case "copy_set":
            guard let copy = library.duplicate(try set(input).id), let made = library.sets.first(where: { $0.id == copy }) else {
                throw Refusal(text: "The set could not be copied.")
            }
            return "Made \(Self.id(copy)), called \(made.name)."
        case "undo_set":
            let set = try set(input)
            guard library.canUndo(set.id) else { throw Refusal(text: "There is nothing to undo in this set since Mocawave opened.") }
            library.undo(set.id)
            return "Done.\n" + (try await tools(set.id).run("get_set", [:]).text)
        case "export_set": return try await export(set(input))
        case "export_playlist": return try await export(playlist: input)
        case "export_to_device": return try startExport(input)
        case "export_status": return try exportStatus(input)
        case "list_disks": return disks
        case "browse_disk": return try browse(input)
        case "add_to_library": return try await addToLibrary(input)
        case "list_playlists": return playlists
        case "playlist_inventory": return try await inventory(input)
        case "get_playlist": return try playlist(input)
        case "add_to_playlist": return try addToPlaylist(input)
        case "remove_from_playlist": return try removeFromPlaylist(input)
        case "delete_playlist": return try deletePlaylist(input)
        case "organize_playlists": return try organize(input)
        case "edit_playlist_folder": return try editFolder(input)
        case "rename_playlist":
            let id = input["playlist"] as? String ?? ""
            guard let list = session.playlistURLs.first(where: { Self.id(folder: $0) == id }) else { throw Refusal(text: "There is no playlist of Mocawave with this id. See list_playlists.") }
            let old = session.listName(list), new = try session.rename(list, word(input, "name"))
            return "Done. \(old) is called \(session.listName(new)) now, and its id is \(Self.id(folder: new))."
        case "library_overview": return overview
        case "propose_folders": return try propose(input)
        case "track_details": return try await details(track(input))
        case "cue_candidates": return try await cueCandidates(input)
        case "analyze_tracks": return try await analyze(input)
        case "split_stems": return try await split(track(input))
        case "get_stems": return try await stemFiles(track(input))
        case "make_midi": return try await write(track(input))
        case "get_midi": return try midiFiles(track(input))
        case "offer_choices": throw Refusal(text: "Ask the person in your own chat.")
        default:
            // Tools about the library work without a set.
            let free = ["search_tracks", "tag_tracks", "rate_tracks", "rate_mix", "avoid_tracks", "link_tracks", "find_similar", "play"].contains(name)
            if input["not_in_set"] as? Bool == true, input["set"] == nil { throw Refusal(text: "Say which set.") }
            let id = free && input["set"] == nil ? UUID() : try set(input).id
            return try await tools(id).run(name, input.filter { $0.key != "set" }).text
        }
    }

    // MARK: Sets

    static func id(_ set: UUID) -> String { "s" + set.uuidString.prefix(8).lowercased() }

    private func tools(_ id: UUID) -> DJSetTools {
        DJSetTools(id: id, session: session, library: library, names: session.names) { [weak self] url, seconds in self?.play(url, at: seconds) }
    }

    private func set(_ input: [String: Any]) throws -> DJLiveSet {
        guard let text = input["set"] as? String, let set = library.sets.first(where: { Self.id($0.id) == text }) else {
            throw Refusal(text: "There is no set with the id \(input["set"] ?? "nothing"). See list_sets.")
        }
        return set
    }

    private func word(_ input: [String: Any], _ key: String) throws -> String {
        let text = (input[key] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 200 else { throw Refusal(text: "\(key) must have 1 to 200 letters.") }
        return text
    }

    private func create(_ input: [String: Any]) async throws -> String {
        let name = try word(input, "name")
        if let lists = input["playlists"] as? [Any], !lists.isEmpty {
            guard input["tracks"] == nil, input["playlist"] == nil else { throw Refusal(text: "Give playlists alone, without tracks or playlist.") }
            let sources = try lists.map { try source(["playlist": $0]) }
            return try await create(name, from: input["in_common"] as? Bool == true ? session.crossed(sources) : sources, minutes: (input["minutes"] as? NSNumber)?.intValue)
        }
        var tracks: [URL] = []
        if let list = input["tracks"] as? [Any], !list.isEmpty {
            guard input["playlist"] == nil else { throw Refusal(text: "Give tracks or a playlist, not both.") }
            tracks = try list.map { try track(["track": $0]) }
        } else if input["playlist"] != nil {
            tracks = try source(input).tracks
            guard !tracks.isEmpty else { throw Refusal(text: "None of the tracks of this playlist can be played now.") }
        }
        let durations = session.queue.results.compactMapValues(\.duration)
        let set = tracks.isEmpty ? DJLiveSet.make(name: name, tracks: [], durations: [:])
            : DJLiveSet.following(name, tracks: tracks, durations: durations, taken: Set(library.sets.map(\.name)))
        do { try library.save(set) } catch { throw Refusal(text: "The set could not be saved: \(error.localizedDescription)") }
        session.queue.enqueue(set.order.filter { session.queue.results[$0] == nil })
        return "Made \(Self.id(set.id)), called \(set.name), with \(set.order.count) tracks."
    }

    /// One or more playlists to choose from. With a length the app writes the first version, without one the chat plans it.
    private func create(_ name: String, from sources: [DJSetSource], minutes: Int?) async throws -> String {
        let tracks = session.music(in: sources).tracks
        guard !tracks.isEmpty else { throw Refusal(text: "These playlists have no track that can be played now, or none in common.") }
        let id: UUID
        do {
            if let minutes {
                guard (15...480).contains(minutes) else { throw Refusal(text: "minutes must be between 15 and 480.") }
                id = try await session.makeSet(name, from: sources, minutes: minutes)
            } else {
                var set = DJLiveSet.make(name: name, tracks: [], durations: [:])
                set.bench = tracks
                try library.save(set)
                id = set.id
            }
        } catch let refusal as Refusal { throw refusal } catch { throw Refusal(text: "The set could not be saved: \(error.localizedDescription)") }
        let set = library.sets.first { $0.id == id }
        return minutes == nil ? "Made \(Self.id(id)), called \(name). It is empty, with \(tracks.count) tracks to choose from on its bench. Plan it with build_set."
            : "Made \(Self.id(id)), called \(set?.name ?? name): a first version with \(set?.order.count ?? 0) of \(tracks.count) tracks, the rest on its bench. Look at it with get_set and mend what does not work."
    }

    private func startExport(_ input: [String: Any]) throws -> String {
        let job = session.destinationExport
        guard !job.running else { throw Refusal(text: "Export in progress. Use export_status.") }
        let device = try word(input, "device")
        guard device == "mac" || device == "local" || device.hasPrefix("usb") else {
            throw Refusal(text: "Use a device id from rekordbox_usb, mac or local.")
        }
        let item: DJSetExport.Item
        let lists: [(String, [URL])]
        let selected = try source(input)
        switch selected.id {
        case .folder(let url):
            item = .list(url)
            lists = [(selected.name, selected.tracks)]
        case .group(let group):
            item = .group(group)
            lists = session.playlists(in: group).map { (session.listName($0), session.folders[$0] ?? []) }
        default: throw Refusal(text: "For a rekordbox playlist use rekordbox_export_usb.")
        }
        guard !lists.isEmpty, !lists.contains(where: { $0.1.isEmpty }), input["name"] == nil || lists.count == 1 else {
            throw Refusal(text: "Choose nonempty playlists. A custom name needs one playlist.")
        }
        job.export(item, sources: lists, name: input["name"] as? String ?? lists[0].0, destination: device,
                   compatible: input["compatible"] as? Bool ?? true, session: session, store: store)
        return "Started \(job.jobID). Confirm on the Mac. Use export_status to check the result."
    }

    private func exportStatus(_ input: [String: Any]) throws -> String {
        let job = session.destinationExport
        guard !job.jobID.isEmpty else { return "No app export in this session." }
        if let id = input["job"] as? String, id != job.jobID { throw Refusal(text: "Unknown job. Only the latest app export is available.") }
        let heading = "\(job.jobID) | \(job.playlistNames) | \(job.destination)"
        if job.running {
            let count = job.step.total > 0 ? " \(job.step.current)/\(job.step.total)" : ""
            return "\(heading) | \(job.step.title)\(count) | \(Int(-job.started.timeIntervalSinceNow))s"
        }
        if let reply = job.receipt { return "\(heading) | verified | \(reply.destination ?? "") | \(job.tally)" }
        return "\(heading) | not verified | \(job.problem ?? "")"
    }

    private func export(playlist input: [String: Any]) async throws -> String {
        let item: DJSetExport.Item
        switch try source(input).id {
        case .folder(let list): item = .list(list)
        case .group(let group): item = .group(group)
        default: throw Refusal(text: "This playlist is already in rekordbox. Only playlists and folders of Mocawave are exported.")
        }
        let saved = try await DJSetExport.run(item, session: session, store: store, library: library, level: false) { _ in }
        if case .group(let group) = item {
            return """
            Saved the folder \(group): \(saved.lists) playlists, \(saved.tracks) tracks with \(saved.cues) cues in \(Self.short(saved.library)).\(saved.left > 0 ? " \(saved.left) tracks were left out, their files were not found." : "") The plain playlists for other apps are in \(Self.short(saved.folder)).
            The rekordbox library was not touched. In rekordbox, the person opens rekordbox xml in the sidebar, refreshes it, right-clicks the folder under Playlists › Mocawave and chooses Import Playlist. \
            For new cues on tracks rekordbox already had, they also open each playlist there, select its tracks and choose Import To Collection.
            """
        }
        let order = DJTimedSetExport.playlistFile(in: saved.folder).map { " The plain playlist for other apps is \(Self.short($0))." } ?? ""
        return """
        Saved \(saved.tracks) tracks with \(saved.cues) cues in \(Self.short(saved.library)).\(saved.left > 0 ? " \(saved.left) were left out, their files were not found." : "")\(order)
        \(Self.importing("playlist"))
        """
    }

    private static func importing(_ what: String) -> String {
        """
        The rekordbox library was not touched. In rekordbox, the person opens rekordbox xml in the sidebar, refreshes it, picks the \(what) under \
        Playlists › Mocawave, selects its tracks and chooses Import To Collection, then right-clicks the \(what) and chooses Import Playlist.
        """
    }

    private func export(_ set: DJLiveSet) async throws -> String {
        guard !set.order.isEmpty else { throw Refusal(text: "This set is empty.") }
        let saved = try await DJSetExport.run(.set(set.id), session: session, store: store, library: library, level: false) { _ in }
        return """
        Saved \(saved.tracks) tracks with \(saved.cues) cues in \(Self.short(saved.library)).
        \(Self.importing("set"))
        """
    }

    // MARK: Disks

    private var disks: String {
        let lines = session.disks.disks.map { disk in
            let count = session.disks.indexes[disk.root]?.songs.count
            let state = !disk.granted ? "not open yet: the person picks it in Look Through a Disk, in the plus beside Folders & playlists, and allows it" : disk.connected ? "connected" : "not connected, from what was there last time"
            return "\(Self.id(disk: disk)) | \(disk.name) | \(state)" + (count.map { " | \($0) tracks" } ?? "")
        }
        return lines.isEmpty ? "No disk is connected. The person can also add a folder with Look Through a Disk, in the plus beside Folders & playlists." : lines.joined(separator: "\n")
    }

    private func disk(_ input: [String: Any]) throws -> (DJDisk, DJDiskIndex) {
        let id = input["disk"] as? String ?? ""
        guard let disk = session.disks.disks.first(where: { Self.id(disk: $0) == id }) else { throw Refusal(text: "There is no disk with this id. See list_disks.") }
        guard disk.granted else { throw Refusal(text: "The person has not opened \(disk.name) yet. They pick it in Look Through a Disk, in the plus beside Folders & playlists, and allow it.") }
        guard let index = session.disks.indexes[disk.root] else { throw Refusal(text: "\(disk.name) is still being read. Ask again in a moment.") }
        return (disk, index)
    }

    private func folder(_ input: [String: Any], in index: DJDiskIndex) throws -> String {
        let name = (input["folder"] as? String ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/ ")), path = name.isEmpty ? index.root : index.root + "/" + name
        guard index.folders[path] != nil else { throw Refusal(text: "There is no folder with music called \(name). Use the folders browse_disk lists, whole.") }
        return path
    }

    private func browse(_ input: [String: Any]) throws -> String {
        let (disk, index) = try disk(input), path = try folder(input, in: index), limit = min(max((input["limit"] as? NSNumber)?.intValue ?? 100, 1), 500)
        session.compareDisks()
        let query = input["query"] as? String ?? "", whole = !query.isEmpty || input["all"] as? Bool == true
        var songs = query.isEmpty ? whole ? index.all(under: path) : index.songs(in: path) : index.find(query).filter { $0.url.path.hasPrefix(path + "/") }
        if input["only_new"] as? Bool == true { songs = songs.filter { !session.disks.owns($0) } }
        var lines = ["\(disk.name)\(path.dropFirst(index.root.count)): \(index.folders[path]?.count ?? 0) tracks with the folders inside, \(songs.count) listed here"]
        if !whole { lines += (index.folders[path]?.folders ?? []).map { "folder | \($0.dropFirst(index.root.count + 1)) | \(index.folders[$0]?.count ?? 0) tracks" } }
        lines += songs.prefix(limit).map { song in
            let others = session.disks.others(song)
            return ([session.names.id(of: song.url), song.title, song.artist ?? "unknown artist", song.url.pathExtension.lowercased(), session.disks.owns(song) ? "in the library" : "not in the library"]
                + (others.isEmpty ? [] : ["also on " + others.joined(separator: ", ")])).joined(separator: " | ")
        }
        return lines.joined(separator: "\n")
    }

    /// Tracks by their ids, or a whole folder of a disk.
    private func addToLibrary(_ input: [String: Any]) async throws -> String {
        if let ids = input["tracks"] as? [Any], !ids.isEmpty {
            guard input["disk"] == nil else { throw Refusal(text: "Give tracks, or a disk with a folder, not both.") }
            let tracks = try ids.map { try track(["track": $0]) }
            if let away = tracks.lazy.compactMap(session.disks.away).first { throw Refusal(text: "The disk \(away) is not connected.") }
            tracks.forEach(session.keep)
            return "Done. \(tracks.count) tracks are in the library, and are being analyzed."
        }
        let (disk, index) = try disk(input)
        guard disk.connected else { throw Refusal(text: "The disk \(disk.name) is not connected.") }
        guard input["folder"] is String else { throw Refusal(text: "Say which folder. A whole disk is too much to add at once.") }
        let path = try folder(input, in: index)
        guard path != index.root else { throw Refusal(text: "Say which folder. A whole disk is too much to add at once.") }
        return "Done. \(try await session.takeFolder(path)) tracks of this folder are in the library, and are being analyzed."
    }

    static func id(disk: DJDisk) -> String { "k" + DJTrackNames.short(URL(fileURLWithPath: disk.root)) }

    // MARK: Playlists

    private var playlists: String {
        var lines = session.playlistGroups.map { "\(Self.id(group: $0.name)) | Mocawave folder of playlists | \($0.name) | \($0.lists.count) playlists, \(session.tracks(in: $0.name).count) tracks" }
        lines += (session.playlistGroups.flatMap(\.lists) + session.loosePlaylists + session.diskFolders).map { "\(Self.id(folder: $0)) | Mocawave \(session.playlistURLs.contains($0) ? "playlist" : "folder") | \(session.shelf.group(of: $0).map { $0 + " › " } ?? "")\(session.listName($0)) | \(session.folders[$0]?.count ?? 0) tracks" }
        if let book = session.rekordbox.book {
            let names = Dictionary(book.playlists.map { ($0.id, $0.name) }) { first, _ in first }
            lines += book.rows(open: Set(book.playlists.map(\.id))).map(\.playlist).filter { !$0.folder }.map { item in
                "r\(item.id) | \(DJProgramChoice.shared.program.name) | \(item.parent.flatMap { names[$0] }.map { $0 + " › " } ?? "")\(item.name) | \(item.tracks.count) tracks, \(session.rekordbox.ready(item)) can be played now"
            }
        } else {
            lines.append("\(DJProgramChoice.shared.program.name) was not read yet. The person does it once, in the sidebar of Mocawave.")
        }
        return lines.joined(separator: "\n")
    }

    private func addToPlaylist(_ input: [String: Any]) throws -> String {
        guard let ids = input["tracks"] as? [Any], !ids.isEmpty else { throw Refusal(text: "Give at least one track id.") }
        let tracks = try ids.map { try track(["track": $0]) }
        if input["playlist"] == nil {
            let list = try session.makePlaylist(word(input, "new_name"), tracks)
            return "Made \(Self.id(folder: list)), called \(list.deletingPathExtension().lastPathComponent), with \(tracks.count) tracks."
        }
        let id = input["playlist"] as? String ?? ""
        guard let list = session.playlistURLs.first(where: { Self.id(folder: $0) == id }) else {
            throw Refusal(text: "Only playlists of Mocawave take tracks, not folders and not rekordbox. See list_playlists, or give new_name to make one.")
        }
        session.add(tracks, toPlaylist: list)
        return "Done. \(list.deletingPathExtension().lastPathComponent) has \(session.folders[list]?.count ?? 0) tracks."
    }

    private func removeFromPlaylist(_ input: [String: Any]) throws -> String {
        let id = input["playlist"] as? String ?? ""
        guard let list = session.playlistURLs.first(where: { Self.id(folder: $0) == id }) else {
            throw Refusal(text: "Tracks only leave playlists of Mocawave, not folders and not rekordbox. See list_playlists.")
        }
        guard let ids = input["tracks"] as? [Any], !ids.isEmpty else { throw Refusal(text: "Give at least one track id.") }
        let inside = Set(session.folders[list] ?? []), tracks = try ids.map { try track(["track": $0]) }
        guard tracks.allSatisfy(inside.contains) else { throw Refusal(text: "Not every one of these tracks is in \(session.listName(list)). Nothing changed. See get_playlist.") }
        session.take(tracks, outOf: list)
        return "Done. \(session.listName(list)) has \(session.folders[list]?.count ?? 0) tracks. The songs stay in the library."
    }

    private func deletePlaylist(_ input: [String: Any]) throws -> String {
        let id = input["playlist"] as? String ?? ""
        guard let list = session.playlistURLs.first(where: { Self.id(folder: $0) == id }), session.shelf.owns(list) else {
            throw Refusal(text: "Only a playlist made in Mocawave can go, not a folder, a file of the person's or rekordbox. See list_playlists.")
        }
        let name = session.listName(list), songs = session.folders[list] ?? []
        session.discardPlaylist(list)
        let library = Set(session.allTracks), kept = songs.filter { library.contains(session.shown($0)) }.count
        return "Done. The playlist \(name) is gone. \(kept) of its \(songs.count) tracks are in the library, and no file was deleted."
    }

    /// A folder of playlists, by its id or its name.
    private func group(_ name: String) -> String? {
        session.playlistGroups.map(\.name).first { Self.id(group: $0) == name || $0.caseInsensitiveCompare(DJPlaylist.clean(name)) == .orderedSame }
    }

    /// Puts playlists in a folder, which is made when there is none with this name, or takes them out. Without playlists it only makes the folder.
    private func organize(_ input: [String: Any]) throws -> String {
        let ids = input["playlists"] as? [Any] ?? []
        guard !ids.isEmpty || input["folder"] != nil else { throw Refusal(text: "Give playlist ids, the name of a folder, or both.") }
        let lists = try ids.map { id -> URL in
            guard let id = id as? String, let list = session.playlistURLs.first(where: { Self.id(folder: $0) == id }) else {
                throw Refusal(text: "There is no playlist of Mocawave with the id \(id). Folders of the Mac and rekordbox stay as they are. See list_playlists.")
            }
            return list
        }
        guard input["folder"] != nil else {
            session.put(lists, in: nil)
            return "Done. \(lists.count) playlists are in no folder now."
        }
        let name = try word(input, "folder"), group = try group(name) ?? session.shelf.makeGroup(name)
        session.put(lists, in: group)
        return "Done. The folder \(group) is \(Self.id(group: group)) and has \(session.playlists(in: group).count) playlists."
    }

    private func editFolder(_ input: [String: Any]) throws -> String {
        guard let old = group(try word(input, "folder")) else { throw Refusal(text: "There is no folder of playlists with this name or id. See list_playlists.") }
        let remove = input["remove"] as? Bool == true
        guard remove != (input["new_name"] != nil) else { throw Refusal(text: "Give new_name or remove, one of them.") }
        if remove {
            let count = session.playlists(in: old).count
            session.removeGroup(old)
            return "Done. The folder \(old) is gone and its \(count) playlists are in the list, in no folder."
        }
        let name = try session.renameGroup(old, word(input, "new_name"))
        return "Done. \(old) is called \(name) now, and its id is \(Self.id(group: name))."
    }

    /// What the person has, in few lines, and where Mocawave would put it.
    private var overview: String {
        session.lookAtLibrary()
        let desk = session.organizer, library = session.searchable(session.allTracks.filter { session.queue.results[$0] != nil })
        func counted(_ names: [String]) -> String { DJSearch.counts(names).map { "\($0.name) \($0.count)" }.joined(separator: ", ") }
        let bpm = Dictionary(grouping: library.compactMap(\.bpm)) { $0 / 5 * 5 }.sorted { $0.key < $1.key }.map { "\($0.key)-\($0.key + 4): \($0.value.count)" }
        var lines = ["\(session.allTracks.count) tracks from \(session.diskFolders.count) sources, \(session.playlistURLs.count) playlists. \(session.allTracks.count - library.count) are still being read.",
                     "Main genre: " + counted(library.compactMap(\.genres.first)), "Moment: " + counted(library.flatMap { $0.tags.filter(DJTag.moments.contains) }),
                     "Mood: " + counted(library.flatMap { $0.tags.filter(DJTag.moods.contains) }), "Sound: " + counted(library.flatMap { $0.tags.filter(DJTag.sounds.contains) }),
                     "Tempo: " + bpm.joined(separator: ", "), "Energy, of 10: " + counted(library.compactMap(\.energy).sorted().map(String.init)), "Stars: " + counted(library.compactMap(\.stars).sorted(by: >).map(String.init))]
        lines += desk.insights.map { insight in
            let count = insight.tracks.count
            switch insight.kind {
            case .loose: return "In no playlist or set: \(count)"
            case .few(let moment): return "Little music for \(moment): \(count)"
            case .noGenre: return "Without a genre: \(count)"
            case .low: return "Low quality files: \(count)"
            case .repeated: return "Songs with repeated files: \(count)"
            }
        }
        lines += ["", "Not in the catalog yet. Mocawave puts new music there by itself once it is analyzed:"] + told(desk.plans[.catalog] ?? [])
        return lines.joined(separator: "\n")
    }

    private func told(_ lists: [DJOrganizer.List]) -> [String] {
        lists.isEmpty ? ["Nothing: everything is in its place."] : lists.map {
            "\($0.folder.map { $0 + " › " } ?? "")\($0.name): \($0.into == nil ? "" : "+")\($0.tracks.count) tracks\($0.into.map { " to the playlist \(Self.id(folder: $0))" } ?? "")\($0.review ? ", to review" : "")"
        }
    }

    /// Says what folders and playlists would hold, and makes them only when the person agreed.
    private func propose(_ input: [String: Any]) throws -> String {
        let desk = session.organizer, way: DJOrganizer.Way
        if let folders = input["folders"] as? [[String: Any]], !folders.isEmpty {
            guard input["way"] == nil else { throw Refusal(text: "Give folders or way, not both.") }
            let library = session.searchable(session.allTracks.filter { session.queue.results[$0] != nil })
            let asked = try folders.flatMap { folder in
                try (folder["playlists"] as? [[String: Any]] ?? []).map { try list($0, in: (folder["name"] as? String).map(DJPlaylist.clean).flatMap { $0.isEmpty ? nil : $0 }, library) }
            }
            guard !asked.isEmpty else { throw Refusal(text: "Each folder needs its playlists.") }
            desk.asked = asked
            way = .ideas
        } else {
            guard let named = (input["way"] as? String).flatMap(DJOrganizer.Way.init) else { throw Refusal(text: "Give folders, or way: catalog, or ideas for the last ones you proposed.") }
            way = named
        }
        session.lookAtLibrary()
        let lists = desk.plans[way] ?? []
        if input["create"] as? Bool == true {
            let picked = lists.filter { !$0.review }
            guard !picked.isEmpty else { throw Refusal(text: "There is nothing to make: every song is already there.") }
            let made = session.organize(picked)
            return "Done. The person can undo it in Mocawave.\n" + made.map { "\(Self.id(folder: $0)) | \(session.shelf.group(of: $0).map { $0 + " › " } ?? "")\(session.listName($0)) | \(session.folders[$0]?.count ?? 0) tracks" }.joined(separator: "\n")
        }
        let empty = (desk.asked ?? []).filter { list in way == .ideas && list.tracks.isEmpty }.map(\.name)
        let taken = Set(lists.flatMap(\.tracks)), left = session.allTracks.filter { !taken.contains($0) }.count
        return (told(lists) + (empty.isEmpty ? [] : ["No song fits: " + empty.joined(separator: ", ")])
            + ["\(taken.count) songs have a place here and \(left) do not. Nothing was made yet: show this to the person and ask before create."]).joined(separator: "\n")
    }

    private func list(_ input: [String: Any], in folder: String?, _ library: [DJSearch.Track]) throws -> DJOrganizer.List {
        func number(_ key: String) -> Int? { (input[key] as? NSNumber)?.intValue }
        func range(_ key: String, _ all: ClosedRange<Int>) throws -> ClosedRange<Int>? {
            guard number(key + "_from") != nil || number(key + "_to") != nil else { return nil }
            let low = number(key + "_from") ?? all.lowerBound, high = number(key + "_to") ?? all.upperBound
            guard low <= high, all.contains(low), all.contains(high) else { throw Refusal(text: "\(key)_from and \(key)_to go from \(all.lowerBound) to \(all.upperBound), the lower one first.") }
            return low...high
        }
        let name = try word(input, "name"), known = DJTag.moods + DJTag.moments + DJTag.sounds
        let rule = DJOrganizer.Rule(genres: input["genres"] as? [String] ?? [], tags: input["tags"] as? [String] ?? [], bpm: try range("bpm", 40...220), energy: try range("energy", 1...10), stars: number("stars"))
        func unknown(_ names: [String], _ all: [String]) -> String? { names.first { name in !all.contains { $0.caseInsensitiveCompare(name) == .orderedSame } } }
        if let odd = unknown(rule.genres, DJTag.genres) { throw Refusal(text: "\(odd) is not a genre of Mocawave. They are: \(DJTag.genres.joined(separator: ", ")).") }
        if let odd = unknown(rule.tags, known) { throw Refusal(text: "\(odd) is not a tag of Mocawave. They are: \(known.joined(separator: ", ")).") }
        let ids = input["tracks"] as? [Any] ?? []
        guard !ids.isEmpty || !rule.isEmpty else { throw Refusal(text: "\(name) needs tracks, or a rule: genres, tags, bpm, energy or stars.") }
        let tracks = try ids.map { session.shown(try track(["track": $0])) } + (rule.isEmpty ? [] : library.filter(rule.takes).map(\.url))
        return .init(name: DJPlaylist.clean(name), folder: folder, tracks: tracks, why: input["why"] as? String)
    }

    static func id(group: String) -> String { "g" + DJTrackNames.short(URL(fileURLWithPath: "/Mocawave/Folders/" + group)) }
    static func id(folder: URL) -> String { "f" + DJTrackNames.short(folder) }

    private func source(_ input: [String: Any]) throws -> DJSetSource {
        let id = input["playlist"] as? String ?? ""
        if let folder = session.folders.keys.first(where: { Self.id(folder: $0) == id }) {
            return DJSetSource(id: .folder(folder), name: session.listName(folder), tracks: session.folders[folder] ?? [])
        }
        if let group = session.playlistGroups.map(\.name).first(where: { Self.id(group: $0) == id }) {
            return DJSetSource(id: .group(group), name: group, tracks: session.tracks(in: group))
        }
        if id.hasPrefix("r"), let item = session.rekordbox.playlist(String(id.dropFirst())), !item.folder {
            return DJSetSource(id: .rekordbox(item.id), name: item.name, tracks: session.rekordboxTracks(item.id))
        }
        throw Refusal(text: "There is no playlist with the id \(id.isEmpty ? "nothing" : id). See list_playlists.")
    }

    private func inventory(_ input: [String: Any]) async throws -> String {
        let groups = session.playlistGroups
        let lists = groups.flatMap(\.lists) + session.loosePlaylists
        let ids = Set((input["playlists"] as? [String]) ?? [])
        let known = Set(lists.map { Self.id(folder: $0) } + groups.map { Self.id(group: $0.name) })
        guard input["playlists"] == nil || !ids.isEmpty && ids.isSubset(of: known) else {
            throw Refusal(text: "Choose Mocawave playlist or group ids from list_playlists.")
        }
        let offset = input["offset"] as? Int ?? 0, limit = input["limit"] as? Int ?? 50
        guard offset >= 0, (1...100).contains(limit) else { throw Refusal(text: "Use a nonnegative offset and limit 1 to 100.") }
        var rows: [[String: Any]] = [], paths: [String: URL] = [:]
        for url in lists {
            let id = Self.id(folder: url), folder = session.shelf.group(of: url)
            let parent = folder.map { Self.id(group: $0) }
            guard ids.isEmpty || ids.contains(id) || parent.map(ids.contains) == true else { continue }
            let tracks = (session.folders[url] ?? []).map { track in
                let key = session.names.id(of: track)
                paths[key] = track
                return key
            }
            var row: [String: Any] = ["id": id, "name": session.listName(url), "tracks": tracks]
            row["folder"] = folder
            row["parent"] = parent
            row["status"] = session.playlistStatus[url]
            rows.append(row)
        }
        let missing = await Task.detached(priority: .utility) { [paths] in
            paths.keys.filter { !FileManager.default.isReadableFile(atPath: paths[$0]!.path) }.sorted()
        }.value
        let snapshot = try JSONSerialization.data(withJSONObject: [rows, missing] as [Any], options: .sortedKeys)
        let version = SHA256.hash(data: snapshot).map { String(format: "%02x", $0) }.joined()
        guard input["version"] == nil || input["version"] as? String == version else {
            throw Refusal(text: "The playlist selection changed. Start again with the first page.")
        }
        let page = Array(rows.dropFirst(offset).prefix(limit))
        let visible = Set(page.flatMap { $0["tracks"] as? [String] ?? [] })
        let response: [String: Any] = ["source": "mocawave", "version": version, "offset": offset, "total": rows.count,
                                       "items": page, "missing": missing.filter(visible.contains), "uniqueTracks": paths.count]
        return String(decoding: try JSONSerialization.data(withJSONObject: response, options: .sortedKeys), as: UTF8.self)
    }

    private func playlist(_ input: [String: Any]) throws -> String {
        let found = try source(input), left = session.outOfReach([found]), limit = min(500, max(1, (input["limit"] as? NSNumber)?.intValue ?? 100))
        session.queue.enqueue(found.tracks.prefix(limit).filter { session.queue.results[$0] == nil })
        let tools = tools(UUID())
        var lines = ["\(found.name): \(found.tracks.count) tracks" + (left > 0 ? ", and \(left) that cannot be played now" : "")] + found.tracks.prefix(limit).map(tools.line)
        if case .rekordbox(let id) = found.id { lines += Self.unplayable(session.rekordbox.missing(id), limit: limit - min(limit, found.tracks.count)) }
        return lines.joined(separator: "\n")
    }

    /// What rekordbox knows of the tracks that are not here. They say what the person likes even when they cannot be played.
    static func unplayable(_ missing: [(track: DJRekordboxBook.Track, reach: DJRekordboxReach)], limit: Int) -> [String] {
        guard !missing.isEmpty, limit > 0 else { return [] }
        return ["", "Cannot be played now. The person has or had them, but they have no id, so they cannot go in a set:"] + missing.prefix(limit).map { track, reach in
            let name = track.title ?? URL(fileURLWithPath: track.path).deletingPathExtension().lastPathComponent
            let why: String
            switch reach {
            case .disk(let disk): why = "on the disk \(disk), which is not connected"
            case .closed: why = "in a folder Mocawave was not given"
            case .gone, .ready: why = "the file was not found"
            }
            return [[track.artist, name].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " - "), track.bpm.map { "\($0) BPM" }, track.key, why].compactMap { $0 }.joined(separator: " | ")
        }
    }

    // MARK: One track

    private func track(_ input: [String: Any]) throws -> URL {
        guard let id = input["track"] as? String else { throw Refusal(text: "Give a track id.") }
        if let url = session.names.track(id) { return url }
        // Nobody asked for it since the app opened.
        for url in session.allTracks + session.copies.keys + library.sets.flatMap({ $0.order + ($0.bench ?? []) }) { _ = session.names.id(of: url) }
        guard let url = session.names.track(id) else { throw Refusal(text: "There is no track with the id \(id). Look it up with search_tracks or get_playlist.") }
        return url
    }

    // Reuse the playlist export's timing and MP3 offset. Never start an analysis or expose a local path.
    private func cueCandidates(_ input: [String: Any]) async throws -> String {
        let signals = session.signals
        func encode(_ value: Any) throws -> String {
            String(decoding: try JSONSerialization.data(withJSONObject: value, options: .sortedKeys), as: UTF8.self)
        }
        if let since = input["since"] as? String {
            let iso = ISO8601DateFormatter()
            let precise = ISO8601DateFormatter()
            precise.formatOptions.insert(.withFractionalSeconds)
            func date(_ text: String) -> Date? { iso.date(from: text) ?? precise.date(from: text) }
            guard input["tracks"] == nil, let start = date(since) else {
                throw Refusal(text: "Give only since as an ISO 8601 timestamp with time zone.")
            }
            let ids = Set(session.allTracks).compactMap { url -> String? in
                let dates = [signals.parts[url]?.at, signals.heard[url]?.at].compactMap { $0.flatMap(date) }
                guard dates.contains(where: { $0 >= start }) else { return nil }
                return session.names.id(of: url)
            }
            return try encode(["tracks": ids.sorted()])
        }
        guard let ids = input["tracks"] as? [String], (1...20).contains(ids.count),
              Set(ids).count == ids.count else { throw Refusal(text: "Choose 1 to 20 distinct Mocawave tracks.") }
        let urls = try ids.map { try track(["track": $0]) }
        let closed = await DJClosedAnalysis.lookupForExport(urls, metadataDirectory: session.queue.cacheDirectory)
        await signals.readStemTimes(urls)
        var rows: [[String: Any]] = []
        for (id, url) in zip(ids, urls) {
            var row: [String: Any] = ["track": id]
            defer { rows.append(row) }
            let grid = await CueStore.shared.analysis(for: url).flatMap { $0.isCurrent ? DJBars($0.analysis) : nil }
            let open = store.tabs.first { $0.viewModel.loadedURL?.standardizedFileURL == url.standardizedFileURL }?.viewModel
            let cues = open?.cues.isEmpty == false ? open?.cues : closed[url]?.cues
            let duration = session.queue.results[url]?.duration ?? closed[url]?.duration ?? open?.duration ?? 0
            guard duration > 0, FileManager.default.isReadableFile(atPath: url.path) else {
                row["skipped"] = "Missing file or duration"
                continue
            }
            guard let grid else { row["skipped"] = "No current beatgrid"; continue }
            let entry = DJTimedSet.Entry(url: url, start: 0, duration: duration, overlap: 0,
                                         cueIn: grid.time(0), sureIn: grid.sure)
            var parts: [URL: DJTrackParts] = [:]
            parts[url] = signals.timeline(url, bars: [url: grid])
            let prepared = try DJTimedSetExport.prepare(entries: [entry], metadata: session.queue.results,
                cues: [url: cues ?? []], parts: parts, anchor: nil, impact: 0, include: .all, timed: false)
            guard let item = prepared.tracks.first, let bytes = item.bytes,
                  let digest = await Task.detached(priority: .utility, operation: { Self.audioDigest(url) }).value else {
                row["skipped"] = "Cannot verify audio"
                continue
            }
            row["sha256"] = digest
            row["bytes"] = bytes
            row["title"] = item.title
            row["cues"] = item.deviceCues(offset: DJRekordboxClock.offset(url))
            row["analyzed"] = parts[url]?.at ?? signals.heard[url]?.at
        }
        return try encode(["items": rows])
    }

    private nonisolated static func audioDigest(_ url: URL) -> String? {
        do {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            var hash = SHA256()
            while let chunk = try file.read(upToCount: 1024 * 1024), !chunk.isEmpty { hash.update(data: chunk) }
            return hash.finalize().map { String(format: "%02x", $0) }.joined()
        } catch { return nil }
    }

    private func details(_ url: URL) async throws -> String {
        let signals = session.signals
        session.queue.enqueue(session.queue.results[url] == nil ? [url] : [])
        var lines = [tools(UUID()).line(url)]
        if let quality = signals.files[url] { lines.append("File: \(quality.format)\(quality.kbps.map { " \($0) kbps" } ?? "")\(quality.cut.map { ", nothing above \(Int($0)) kHz" } ?? "")") }
        if let loud = signals.loudness[url] { lines.append(String(format: "Loudness: %.1f LUFS", loud.lufs)) }
        let cues = await DJClosedAnalysis.lookupForExport([url], metadataDirectory: session.queue.cacheDirectory)[url]?.cues ?? []
        lines.append(cues.isEmpty ? "Sections: open it in the player to find them."
                     : "Sections: " + cues.sorted { $0.time < $1.time }.map { "\(DJSetClock.length($0.time)) \($0.kind.rawValue)\($0.label.map { " (\($0))" } ?? "")" }.joined(separator: ", "))
        await signals.readStemTimes([url])
        let grid = await CueStore.shared.analysis(for: url).flatMap { $0.isCurrent ? DJBars($0.analysis) : nil }
        if let parts = signals.timeline(url, bars: grid.map { [url: $0] }) {
            func said(_ spans: [DJTrackParts.Span]) -> String { spans.isEmpty ? "none" : spans.map { "\(DJSetClock.length($0.from))–\(DJSetClock.length($0.to))" }.joined(separator: ", ") }
            if parts.found { lines.append("Voices: \(said(parts.voice)). Solos: \(said(parts.solo)).") }
            if let kick = parts.drumKick ?? parts.kick { lines.append("Kick from \(DJSetClock.length(kick))") }
            let pads = parts.passageCues(duration: session.queue.results[url]?.duration ?? .infinity).filter(\.hot)
            if !pads.isEmpty {
                lines.append("Downbeat: \(parts.grid == nil ? "unknown" : parts.grid?.sure == true ? "confident" : "review"). Vocal stem: \(parts.stemVoice == nil ? "unavailable" : "measured").")
                for point in pads {
                    let cue = point.cue
                    let time = cue.confidence == .low ? "skipped" : String(format: "%.3fs", cue.time)
                    lines.append("\(cue.code.letter) \(cue.code.name) · \(time) · \(cue.confidence.rawValue)")
                }
            }
        }
        lines.append("Stems: " + (await StemStore.shared.cached(for: url) != nil ? "ready" : Self.said(stems[url]) ?? "not made on this Mac"))
        lines.append("MIDI: " + (written(url) != nil ? "ready" : Self.said(midi[url]) ?? "not made on this Mac"))
        return lines.joined(separator: "\n")
    }

    /// Astra on a key is paid, so the first answer is only the price. 20 audio tokens a second, and three cents of thinking and writing.
    private func analyze(_ input: [String: Any]) async throws -> String {
        guard let ids = input["tracks"] as? [Any], !ids.isEmpty, ids.count <= 200 else { throw Refusal(text: "Give 1 to 200 track ids.") }
        let tracks = try ids.map { try track(["track": $0]) }, signals = session.signals, metadata = session.queue.results
        guard let state = await DJSetAgent.look() else { throw Refusal(text: "Moca is off.") }
        let missing = tracks.filter { signals.heard[$0] == nil }, ready = missing.filter { metadata[$0] != nil }
        session.queue.enqueue(missing.filter { metadata[$0] == nil })
        guard !missing.isEmpty else { return "All \(tracks.count) were listened to before. See track_details." }
        guard !ready.isEmpty else { return "Mocawave is still reading the tempo and key of these files. Ask again in a minute." }
        if state.onPlan, input["accept_cost"] as? Bool != true {
            throw Refusal(text: "Nothing started. Listening to \(ready.count) tracks uses the person's ChatGPT plan, and costs nothing else. Ask them, and only then call again with accept_cost true.")
        }
        if state.astra, input["accept_cost"] as? Bool != true {
            let price = ready.reduce(0) { $0 + (metadata[$1]?.duration ?? 360) } * 20 * 8 / 1e6 + Double(ready.count) * 0.03
            throw Refusal(text: String(format: "Nothing started. Listening to %d tracks costs about US$ %.2f on the person's OpenAI key. Ask them, and only then call again with accept_cost true.", ready.count, max(0.01, price)))
        }
        signals.retryHearing(ready, metadata: metadata)
        return "Listening to \(ready.count) tracks, eight at a time, about a minute each round. track_details shows the notes as they come."
            + (missing.count > ready.count ? " \(missing.count - ready.count) more are still being read: ask for them again later." : "")
    }

    private func play(_ url: URL, at seconds: Double?) {
        for tab in store.tabs where tab.viewModel.isPlaying { tab.viewModel.pause() }
        let player = store.open(url, autoplay: false).viewModel
        Task {
            for _ in 0..<200 where player.isPreparingAudio || player.duration <= 0 { try? await Task.sleep(nanoseconds: 50_000_000) }
            guard player.loadedURL?.standardizedFileURL == url.standardizedFileURL, player.duration > 0 else { return }
            if let seconds { player.seek(to: min(max(0, seconds), player.duration)) }
            if !player.isPlaying { player.play() }
        }
    }

    // MARK: Stems and MIDI

    private static func said(_ work: Work?) -> String? {
        switch work {
        case .going(let text): return "being made, \(text)"
        case .failed(let text): return "failed: \(text)"
        case nil: return nil
        }
    }

    private static func isGoing(_ work: Work?) -> Bool { if case .going = work { return true } else { return false } }

    private func split(_ url: URL) async throws -> String {
        if await StemStore.shared.cached(for: url) != nil { return try await stemFiles(url) }
        if !Self.isGoing(stems[url]) {
            stems[url] = .going("starting")
            Task {
                switch await makeStems(url) {
                case .success: stems[url] = nil; DJCloudCopy.shared.soon()
                case .failure(.offline): stems[url] = .failed("the program that separates stems is not on this Mac or did not start")
                case .failure(let error): stems[url] = .failed(error.message)
                }
            }
        }
        return "Started. It takes a few minutes. get_stems tells how it goes."
    }

    /// As in the player: what somebody already made comes from the cloud, Studio goes first, the older engine after it.
    private func makeStems(_ url: URL) async -> Result<StemSet, StemError> {
        let tell: @Sendable (StemsState) async -> Void = { [weak self] state in await self?.tell(url, state) }
        if DJSetAgent.usesCloud, let set = await StemClient.cloud.existing(url, agentPath: url.path, progress: tell) { return .success(set) }
        #if MOCA_LIVE_DEV
        if await StudioStartup.shared.route(for: url.path) == .studio { return await StemClient(base: AgentAPI.studio).separate(url, agentPath: url.path, progress: tell) }
        #endif
        let first = await StemClient.shared.separate(url, agentPath: url.path, progress: tell)
        guard case .failure(.offline) = first, LocalEngine.isInstalled, LocalEngine.requestStart(), await LocalEngine.waitUntilUp() else { return first }
        return await StemClient.shared.separate(url, agentPath: url.path, progress: tell)
    }

    private func tell(_ url: URL, _ state: StemsState) {
        guard Self.isGoing(stems[url]) else { return }
        switch state {
        case .separating(let progress, _, _): stems[url] = .going("\(Int(progress * 100))% separated")
        case .downloading(let progress): stems[url] = .going("\(Int(progress * 100))% copied")
        case .queued: stems[url] = .going("waiting its turn")
        default: break
        }
    }

    private func stemFiles(_ url: URL) async throws -> String {
        guard let set = await StemStore.shared.cached(for: url) else {
            return "Stems " + (Self.said(stems[url]) ?? "not made on this Mac. split_stems makes them, or brings them from the cloud.")
        }
        let offset = await StemStore.shared.alignment(for: set, source: url), bpm = session.queue.results[url]?.bpm.map(Double.init)
        let name = url.deletingPathExtension().lastPathComponent
        let requests = set.files.map { StemExport.Request(source: $0.url, kind: $0.kind, trackName: name, bpm: bpm, offsetFrames: offset) }
        let files = try await Task.detached(priority: .userInitiated) { try requests.map { try StemExport.file(for: $0) } }.value
        return "Ready, lined up with the track:\n" + files.map(Self.short).joined(separator: "\n")
    }

    private func write(_ url: URL) async throws -> String {
        if written(url) != nil { return try midiFiles(url) }
        if !Self.isGoing(midi[url]) {
            midi[url] = .going("starting")
            Task {
                switch await makeMidi(url) {
                case .success: midi[url] = nil; DJCloudCopy.shared.soon()
                case .failure(.offline): midi[url] = .failed("the program that writes MIDI is not running on this Mac")
                case .failure(.needsStems): midi[url] = .failed("it needs the stems first, see split_stems")
                case .failure(let error): midi[url] = .failed(error.message)
                }
            }
        }
        return "Started. It takes a few minutes. get_midi tells how it goes."
    }

    private func makeMidi(_ url: URL) async -> Result<MidiSet, MidiError> {
        let path = url.path
        let tell: @Sendable (MidiState) async -> Void = { [weak self] state in await self?.tell(url, state) }
        #if MOCA_LIVE_DEV
        if AgentAPI.isStudioPath(path) {
            guard let tempo = session.queue.results[url]?.bpm.map(Double.init) else { return .failure(.agent("its tempo is not known yet, try again in a minute")) }
            if DJSetAgent.usesCloud, let set = await MidiClient(api: .cloud(tempo: tempo)).existing(sourcePath: path, progress: tell) {
                StudioSelection.local.remember(set, for: url)
                return .success(set)
            }
            if await StudioStartup.shared.route(for: path) == .studio {
                let studio = MidiClient(api: AgentAPI(midiBase: AgentAPI.studio, studioTempo: tempo))
                var made = await studio.make(sourcePath: path, progress: tell)
                // Studio writes only from the stems it separated. The ones here may have come from the cloud or the older engine.
                if case .failure(.needsStems) = made {
                    midi[url] = .going("separating the stems first")
                    if case .failure(let error) = await StemClient(base: AgentAPI.studio).separate(url, agentPath: path, progress: { _ in }) { return .failure(.agent(error.message)) }
                    made = await studio.make(sourcePath: path, progress: tell)
                }
                if case .success(let set) = made { StudioSelection.local.remember(set, for: url) }
                return made
            }
        }
        #endif
        if DJSetAgent.usesCloud, let set = await MidiClient(api: .cloud()).existing(sourcePath: path, progress: tell) { return .success(set) }
        return await MidiClient.shared.make(sourcePath: path, progress: tell)
    }

    private func tell(_ url: URL, _ state: MidiState) {
        guard Self.isGoing(midi[url]) else { return }
        switch state {
        case .working(let progress, _): midi[url] = .going("\(Int(progress * 100))% written")
        case .downloading(let progress): midi[url] = .going("\(Int(progress * 100))% copied")
        case .queued: midi[url] = .going("waiting its turn")
        default: break
        }
    }

    /// The MIDI of a track, whichever engine wrote it. The last one Studio made for this file goes first, as in the player.
    private func written(_ url: URL) -> MidiSet? {
        #if MOCA_LIVE_DEV
        if let set = StudioSelection.local.restored(for: url) { return set }
        #endif
        return MidiClient.installed(sourcePath: url.path)
    }

    private func midiFiles(_ url: URL) throws -> String {
        guard let set = written(url) else {
            return "MIDI " + (Self.said(midi[url]) ?? "not made on this Mac. make_midi writes it, from the stems.")
        }
        let files = (FileManager.default.enumerator(at: set.directory, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "mid" }
        return "Ready in \(Self.short(set.directory)):\n" + files.map(\.lastPathComponent).sorted().joined(separator: "\n")
    }

    // MARK: Words

    private var status: String {
        let read = session.allTracks.filter { session.queue.results[$0]?.bpm != nil }.count
        return ["\(session.allTracks.count) tracks in the library, \(read) with tempo and key, \(session.signals.heard.count) listened to.",
                "\(library.sets.count) sets.",
                "\(DJProgramChoice.shared.program.name): " + (session.rekordbox.book.map { "\($0.playlists.filter { !$0.folder }.count) playlists read" } ?? "not read yet")].joined(separator: "\n")
    }

    /// Files as the person finds them, without the name of their account.
    static func short(_ url: URL) -> String {
        let path = url.path
        guard let range = path.range(of: "/Music/") else { return url.lastPathComponent }
        return "~/Music/" + path[range.upperBound...]
    }
}
