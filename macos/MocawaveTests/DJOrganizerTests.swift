import XCTest
@testable import Mocawave

/// Loose music gets a place, and what the artist already put in order stays as it is.
@MainActor
final class DJOrganizerTests: XCTestCase {
    nonisolated deinit {}

    private func url(_ name: String) -> URL { URL(fileURLWithPath: "/tmp/organize/\(name).wav") }
    private func songs(_ genre: String?, _ count: Int, moment: String? = nil) -> [DJOrganizer.Song] {
        (0..<count).map { .init(url: url("\(genre ?? "None") \(moment ?? "") \($0)"), genre: genre, moment: moment) }
    }
    private func have(_ name: String, _ group: String?, _ tracks: [URL] = []) -> DJOrganizer.Have {
        .init(url: URL(fileURLWithPath: "/Mocawave/Playlists/\(name).m3u8"), name: name, group: group, tracks: Set(tracks))
    }

    func testGenresStandOnShelves() {
        let plan = DJOrganizer.plan(songs("House", 5) + songs("Deep House", 9) + songs("Techno", 6) + songs("Trance", 2) + songs(nil, 3), have: [])
        XCTAssertEqual(plan.map(\.name), ["Deep House", "House", "Techno", "To review"])
        XCTAssertEqual(plan.map(\.folder), ["House", "House", nil, nil], "one playlist needs no folder")
        XCTAssertEqual(plan.map(\.tracks.count), [9, 5, 6, 5], "too few songs for a playlist wait to be reviewed")
        XCTAssertEqual(plan.map(\.review), [false, false, false, true])
        XCTAssertTrue(plan.allSatisfy { $0.into == nil })
    }

    func testItFillsWhatIsAlreadyThere() {
        let deep = songs("Deep House", 6), house = songs("House", 5), afro = songs("Afro House", 4), indie = songs("Indie Dance", 4)
        let mine = [have("G · Deep House", "Genres", [deep[0].url, house[0].url]), have("G · House", "Genres"), have("G · Brasilidades", "Genres"), have("Beach · 03 · House for Sam", "Beach")]
        let plan = DJOrganizer.plan(deep + house + afro + indie, have: mine, placed: [mine[0].url: [deep[1].url]])
        let named = Dictionary(uniqueKeysWithValues: plan.map { ($0.name, $0) })
        XCTAssertEqual(named["G · Deep House"]?.tracks, deep.dropFirst(2).map(\.url), "neither what it has nor what was taken out of it")
        XCTAssertEqual(named["G · Deep House"]?.into, mine[0].url)
        XCTAssertEqual(named["G · House"]?.tracks, house.dropFirst().map(\.url), "a song kept in another genre stays there")
        XCTAssertEqual(named["G · Afro House"]?.folder, "Genres", "new ones go beside the others, named like them")
        XCTAssertNil(named["G · Afro House"]?.into)
        XCTAssertEqual(plan.count, 4)
        XCTAssertEqual(DJOrganizer.genre(named: "G · Brasilidades"), "Brasil")
        XCTAssertNil(DJOrganizer.genre(named: "Beach · 03 · House for Sam"))
    }

    func testMomentsAndMoodsCrossTheGenres() {
        let peak = songs("House", 5, moment: "Peak").map { song -> DJOrganizer.Song in var song = song; song.moods = ["Dark", "Groovy"]; return song }
        let plan = DJOrganizer.plan(peak + songs("House", 2, moment: "Opening"), have: [have("G · Peak", "Night", [peak[0].url])])
        XCTAssertEqual(plan.map(\.name), ["House", "G · Peak", "Dark", "Groovy"])
        XCTAssertEqual(plan.map(\.folder), [nil, "Night", "Moods", "Moods"])
        XCTAssertEqual(plan.map(\.tracks.count), [7, 4, 5, 5], "the same song is in more than one, and nowhere twice")
    }

    func testNewMoodsGoBesideTheOthers() {
        let dark = songs("House", 4).map { song -> DJOrganizer.Song in var song = song; song.moods = ["Dark"]; return song }
        let plan = DJOrganizer.plan(dark, have: [have("Sunny", "Climas"), have("Dreamy", "Climas"), have("Groovy", "One night")])
        XCTAssertEqual(plan.first { $0.name == "Dark" }?.folder, "Climas")
    }

    func testWhatItDoesWithoutAsking() {
        let deep = songs("Deep House", 6).map(\.url), mine = url("mine"), yours = url("yours")
        let lists: [DJOrganizer.List] = [.init(name: "Deep House", tracks: deep, into: mine), .init(name: "House", tracks: deep, into: yours), .init(name: "Techno", tracks: deep),
                                         .init(name: "Trance", tracks: Array(deep.suffix(4))), .init(name: "Rock", tracks: deep), .init(name: "To review", tracks: deep, review: true)]
        let made = DJOrganizer.byItself(lists, known: { $0 != deep[5] }, mine: [mine], gone: ["Rock"])
        XCTAssertEqual(made.map(\.name), ["Deep House", "Techno"], "not the artist's own, nor too few, nor what was deleted, nor in doubt")
        XCTAssertEqual(made.map(\.tracks.count), [5, 5], "a song nobody listened to yet waits")
    }

    func testFoldersByShelfStayByShelf() {
        let mine = [have("House", "House"), have("Deep House", "House"), have("Tech House", "House")]
        let plan = DJOrganizer.plan(songs("Afro House", 4) + songs("Trance", 4), have: mine)
        XCTAssertEqual(plan.map(\.folder), ["House", nil])
    }

    func testNewMusicGoesInByItselfAndStaysOutOnceUndone() throws {
        let desk = DJOrganizing(defaults: UserDefaults(suiteName: "DJOrganizerTests." + UUID().uuidString)!), list = url("list")
        desk.place([url("a"), url("b")], in: list)
        desk.renamed(list, url("other"))
        XCTAssertNil(desk.placed[list.path])
        desk.unplace([url("a")], in: url("other"))
        XCTAssertEqual(desk.placed[url("other").path], [url("b").path])
        desk.unplace([url("b")], in: url("other"))
        XCTAssertTrue(desk.placed.isEmpty)
    }

    func testASetCrossesFolders() throws {
        let session = DJBrowserSession(), mark = String(UUID().uuidString.prefix(6)), t = (1...4).map { url("Cross \($0)") }
        // Playlists show what can be read, so the lists are given whole.
        let deep = try session.shelf.make("Deep " + mark, []), indie = try session.shelf.make("Indie " + mark, []), warm = try session.shelf.make("Warm " + mark, [])
        defer { [deep, indie, warm].forEach(session.shelf.discard); ["G " + mark, "M " + mark].forEach(session.shelf.removeGroup) }
        session.shelf.put([deep, indie], in: "G " + mark)
        session.shelf.put([warm], in: "M " + mark)
        func source(_ list: URL, _ tracks: [URL]) -> DJSetSource { .init(id: .folder(list), name: "", tracks: tracks) }
        let crossed = session.crossed([source(deep, [t[0], t[1]]), source(indie, [t[2]]), source(warm, [t[1], t[2], t[3]])])
        XCTAssertEqual(session.music(in: crossed).tracks, [t[1], t[2]])
        XCTAssertEqual(session.crossed([source(deep, [t[0]]), source(indie, [t[2]])]).map(\.tracks), [[t[0]], [t[2]]], "one folder only adds up")
        let renamed = try session.rename(deep, "Deeper " + mark)
        XCTAssertEqual(session.listName(renamed), "Deeper " + mark)
        XCTAssertEqual(session.shelf.group(of: renamed), "G " + mark)
        XCTAssertThrowsError(try session.rename(renamed, "indie " + mark))
        session.shelf.discard(renamed)
    }

    func testRules() {
        let track = DJSearch.Track(url: url("a"), title: "A", artist: nil, genres: ["Deep House", "House"], tags: ["Sunny", "Warm-up"], bpm: 122, energy: 4, stars: 4)
        XCTAssertTrue(DJOrganizer.Rule(genres: ["house", "deep house"], tags: ["sunny"], bpm: 120...123, energy: 3...5, stars: 4).takes(track))
        XCTAssertFalse(DJOrganizer.Rule(genres: ["House"]).takes(track), "only its main genre")
        XCTAssertFalse(DJOrganizer.Rule(tags: ["Sunny", "Peak"]).takes(track))
        XCTAssertFalse(DJOrganizer.Rule(bpm: 100...110).takes(track))
        XCTAssertFalse(DJOrganizer.Rule(stars: 5).takes(track))
    }

    func testMakesListsAndTakesThemBack() throws {
        let session = DJBrowserSession(), tracks = (1...3).map { url("Made \($0)") }
        let old = try session.shelf.make("Organize old " + UUID().uuidString.prefix(6), [tracks[0]])
        session.refreshPlaylists()
        let group = "Organize " + UUID().uuidString.prefix(6), name = "Organize new " + UUID().uuidString.prefix(6)
        defer { session.shelf.discard(old); session.shelf.removeGroup(group) }
        let made = session.organize([.init(name: name, folder: group, tracks: tracks), .init(name: "x", tracks: [tracks[1]], into: old)])
        XCTAssertEqual(made.count, 2)
        XCTAssertEqual(session.shelf.group(of: made[0]), group)
        XCTAssertEqual(session.shelf.entries(old), [tracks[0].path, tracks[1].path])
        XCTAssertEqual(session.organizer.placed[old.path], [tracks[1].path])
        let back = try XCTUnwrap(session.takeBack)
        back()
        XCTAssertFalse(session.shelf.owns(made[0]))
        XCTAssertEqual(session.shelf.entries(old), [tracks[0].path])
        XCTAssertFalse(session.shelf.groups(of: session.playlistURLs).contains(group))
        XCTAssertTrue(session.organizer.placed[old.path]?.isEmpty ?? true)
    }

    func testASongLeavesTheLibraryAndASourceLeavesWhole() throws {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("Source " + UUID().uuidString, isDirectory: true).standardizedFileURL
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let tracks = try (1...3).map { number -> URL in
            let file = folder.appendingPathComponent("\(number).wav", isDirectory: false).standardizedFileURL
            try Data("song \(number)".utf8).write(to: file)
            return file
        }
        let session = DJBrowserSession(), list = try session.shelf.make("Source list " + UUID().uuidString.prefix(6), [tracks[2]])
        defer {
            session.shelf.discard(list)
            session.setHidden(Set(tracks.map(\.path)), false)
            tracks.forEach { session.fileStore.forget($0.path) }
            try? FileManager.default.removeItem(at: folder)
        }
        session.finishScan(folder: folder, tracks: tracks, playlists: [])
        session.hide([tracks[0]])
        XCTAssertEqual(session.folders[folder], [tracks[1], tracks[2]])
        XCTAssertFalse(session.allTracks.contains(tracks[0]))
        XCTAssertEqual(session.hiddenCount(in: folder), 1)
        session.finishScan(folder: folder, tracks: tracks, playlists: [])
        XCTAssertFalse(session.allTracks.contains(tracks[0]), "reading the folder again does not bring it back")
        session.takeBack?()
        XCTAssertEqual(session.folders[folder]?.count, 3)
        session.removeSource(folder)
        XCTAssertNil(session.folders[folder])
        XCTAssertEqual(session.allTracks.filter { $0.path.hasPrefix(folder.path) }, [tracks[2]], "what a playlist uses stays")
        XCTAssertEqual(session.folders[list], [tracks[2]])
        XCTAssertTrue(tracks.allSatisfy { FileManager.default.fileExists(atPath: $0.path) }, "no file is touched")
    }

    func testAChatProposesAndMakesOnlyWhenTold() async {
        let session = DJBrowserSession(), desk = DJToolDesk(session: session, store: TabStore())
        let ids = (1...2).map { session.names.id(of: url("Chat \($0)")) }, name = "Chat list " + UUID().uuidString.prefix(6), group = "Chat folder " + UUID().uuidString.prefix(6)
        let odd = await desk.answer("propose_folders", ["folders": [["name": group, "playlists": [["name": name, "genres": ["Polka"]]]]]])
        XCTAssertTrue(odd.failed)
        XCTAssertTrue(odd.text.contains("Deep House"), odd.text)
        let bare = await desk.answer("propose_folders", ["folders": [["name": group, "playlists": [["name": name]]]]])
        XCTAssertTrue(bare.failed)
        let shown = await desk.answer("propose_folders", ["folders": [["name": group, "playlists": [["name": name, "tracks": ids, "why": "Test"]]]]])
        XCTAssertFalse(shown.failed, shown.text)
        XCTAssertTrue(shown.text.contains("\(group) › \(name): 2 tracks"), shown.text)
        XCTAssertFalse(session.playlistURLs.contains { $0.lastPathComponent.hasPrefix(name) }, "nothing before the yes")
        let made = await desk.answer("propose_folders", ["way": "ideas", "create": true])
        XCTAssertFalse(made.failed, made.text)
        XCTAssertTrue(session.playlistURLs.contains { $0.lastPathComponent.hasPrefix(name) })
        session.takeBack?()
        XCTAssertFalse(session.playlistURLs.contains { $0.lastPathComponent.hasPrefix(name) })
        let all = await desk.answer("library_overview", [:])
        XCTAssertFalse(all.failed, all.text)
    }
}
