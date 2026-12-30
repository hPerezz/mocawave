import Foundation

@main struct Fixture {
    static func list(_ id: String, in parent: String? = nil, folder: Bool = false, _ tracks: [String] = []) -> DJRekordboxBook.Playlist {
        .init(id: id, parent: parent, name: id, folder: folder, smart: false, tracks: tracks)
    }

    static func main() throws {
        let song = DJRekordboxBook.Track(path: "/Users/a/Music/One.mp3", title: "One", artist: nil, seconds: 300, bpm: 122, key: "Am", exists: true)
        let book = DJRekordboxBook(playlists: [
            list("nights", folder: true), list("beach", in: "nights", ["1"]), list("deeper", in: "nights", folder: true),
            list("sunrise", in: "deeper", ["1", "2"]), list("empty folder", folder: true), list("nothing", in: "empty folder"),
            list("loose", ["2"]), list("lost", in: "not here", ["1"]), list("loop a", in: "loop b", folder: true), list("loop b", in: "loop a", folder: true),
        ], tracks: ["1": song])
        func shown(_ open: Set<String>) -> [String] { book.rows(open: open).map { String(repeating: ">", count: $0.depth) + $0.id } }
        // Folded by default, nothing empty, an orphan at the top level and no endless loop.
        precondition(shown([]) == ["nights", "loose", "lost"], "\(shown([]))")
        precondition(shown(["nights"]) == ["nights", ">beach", ">deeper", "loose", "lost"], "\(shown(["nights"]))")
        precondition(shown(["nights", "deeper"]) == ["nights", ">beach", ">deeper", ">>sunrise", "loose", "lost"])
        precondition(shown(["deeper"]) == shown([]), "A folder inside a closed one stays hidden")

        func reach(_ path: String, exists: Bool, readable: Bool = false) -> DJRekordboxReach {
            .of(.init(path: path, title: nil, artist: nil, seconds: nil, bpm: nil, key: nil, exists: exists), readable: { _ in readable }, disks: ["Here"])
        }
        precondition(reach("/Users/a/Music/One.mp3", exists: true, readable: true) == .ready)
        precondition(reach("/Volumes/Away/One.mp3", exists: false) == .disk("Away"))
        precondition(reach("/Volumes/Here/One.mp3", exists: false) == .gone)
        precondition(reach("/Volumes/Here/One.mp3", exists: true) == .closed)
        precondition(reach("/Users/a/Downloads/One.mp3", exists: true) == .closed)

        // What the helper sends, with everything a track may lack.
        let sent = #"{"playlists":[{"id":"9","parent":null,"name":"Night","folder":false,"smart":true,"tracks":["1"]}],"tracks":{"1":{"path":"/a.mp3","title":null,"artist":null,"seconds":null,"bpm":null,"key":null,"exists":false}}}"#
        let read = try JSONDecoder().decode(DJRekordboxBook.self, from: Data(sent.utf8))
        precondition(read.playlists[0].smart && read.tracks["1"]?.exists == false)
        let again = try JSONDecoder().decode(DJRekordboxBook.self, from: JSONEncoder().encode(read))
        precondition(again == read)

        // A playlist becomes a set with the same order and about the same length.
        let tracks = (1...24).map { URL(fileURLWithPath: "/Music/\($0).mp3") }
        let lengths = Dictionary(uniqueKeysWithValues: tracks.map { ($0, 360.0) })
        let set = DJLiveSet.following(" Night ", tracks: tracks, durations: lengths, taken: ["Night", "Night 2"])
        precondition(set.order == tracks && set.bench == [] && set.name == "Night 3" && set.minutes == 135, "\(set.minutes)")
        let store = DJLiveSetStore(defaults: UserDefaults(suiteName: "DJRekordboxLibraryFixture." + UUID().uuidString)!)
        try store.save(set)
        try store.save(.following("", tracks: [tracks[0]], durations: lengths))
        precondition(store.sets.map(\.name) == ["Night 3", "New set"] && store.sets[1].minutes == 15)
        print("rekordbox library fixture passed")
    }
}
