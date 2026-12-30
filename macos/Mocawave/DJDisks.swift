import AppKit
import Combine
import CryptoKit
import Foundation

/// What makes two files the same song, wherever they are and whatever the format.
nonisolated enum DJSongKey {
    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    private static func plain(_ text: String) -> String {
        var text = fold(text)
        for extra in ["(original mix)", "[original mix]", "(original)"] { text = text.replacingOccurrences(of: extra, with: "") }
        return String(text.map { $0.isLetter || $0.isNumber ? $0 : " " }).split(separator: " ").joined(separator: " ")
    }

    /// Artist with title, and the name of the file. A title alone says little: many songs share one.
    static func of(path: String, title: String?, artist: String?) -> [String] {
        let url = URL(fileURLWithPath: path), name = DJTrackName(url, title: title, artist: artist)
        let file = plain(url.deletingPathExtension().lastPathComponent)
        let song = name.artist.map { plain($0) + " | " + plain(name.title) }
        return [song, file.count >= 8 ? "file " + file : nil].compactMap { $0 }
    }

    /// The disk a file is on, by name.
    static func place(_ path: String) -> String {
        let parts = path.split(separator: "/", maxSplits: 2).map(String.init)
        return parts.count > 1 && parts[0] == "Volumes" ? parts[1] : "Mac"
    }
}

/// The names of all the music on a disk, by folder. No file is opened to make it, and it still tells what is there with the disk away.
nonisolated struct DJDiskIndex: Sendable {
    struct File: Codable, Equatable, Sendable {
        let path: String
        let size: Int
    }

    struct Song: Identifiable, Sendable {
        let url: URL
        let size: Int
        let title: String
        let artist: String?
        let keys: [String]
        fileprivate let text: String
        /// rekordbox knows it, and no disk that was read has it.
        var inRekordbox = false
        var id: URL { url }
    }

    struct Folder: Sendable {
        var folders: [String] = []
        var songs: [Int] = []
        /// With what is in the folders inside.
        var count = 0
    }

    let root: String
    let songs: [Song]
    /// Only folders with music somewhere inside.
    let folders: [String: Folder]

    init(root: String, files: [File]) {
        self.root = root
        let known = files.filter { $0.path.hasPrefix(root + "/") }
        // Reading a name takes a moment, and there can be tens of thousands.
        var songs = [Song?](repeating: nil, count: known.count)
        let part = 512
        songs.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let out = buffer
            DispatchQueue.concurrentPerform(iterations: (known.count + part - 1) / part) { at in
                for index in at * part..<min((at + 1) * part, known.count) {
                    let file = known[index], url = URL(fileURLWithPath: file.path, isDirectory: false), name = DJTrackName(url, title: nil, artist: nil)
                    out[index] = Song(url: url, size: file.size, title: name.title, artist: name.artist, keys: DJSongKey.of(path: file.path, title: nil, artist: nil),
                                      text: DJSongKey.fold(String(file.path.dropFirst(root.count + 1))))
                }
            }
        }
        self.songs = songs.compactMap { $0 }
        var folders: [String: Folder] = [root: Folder()]
        for (index, file) in known.enumerated() {
            var folder = (file.path as NSString).deletingLastPathComponent
            folders[folder, default: Folder()].songs.append(index)
            while true {
                let new = folders[folder]!.count == 0
                folders[folder]!.count += 1
                guard folder != root else { break }
                let parent = (folder as NSString).deletingLastPathComponent
                if new { folders[parent, default: Folder()].folders.append(folder) }
                folder = parent
            }
        }
        for key in folders.keys {
            folders[key]!.folders.sort { ($0 as NSString).lastPathComponent.localizedStandardCompare(($1 as NSString).lastPathComponent) == .orderedAscending }
            folders[key]!.songs.sort { known[$0].path.localizedStandardCompare(known[$1].path) == .orderedAscending }
        }
        self.folders = folders
    }

    func songs(in folder: String) -> [Song] { folders[folder]?.songs.map { songs[$0] } ?? [] }

    /// Everything under a folder, each song once.
    func all(under folder: String) -> [Song] {
        guard let here = folders[folder] else { return [] }
        var seen = Set<String>()
        func gather(_ folder: Folder) -> [Song] {
            folder.songs.map { songs[$0] }.filter { song in
                guard !song.keys.contains(where: seen.contains) else { return false }
                seen.formUnion(song.keys)
                return true
            } + folder.folders.flatMap { folders[$0].map(gather) ?? [] }
        }
        return gather(here)
    }

    func find(_ query: String) -> [Song] {
        let words = DJSongKey.fold(query).split(separator: " ")
        return words.isEmpty ? [] : songs.filter { song in words.allSatisfy { song.text.contains($0) } }
    }

    /// Samples, stems and what comes with Live are music files too, but nobody looks for them here.
    static func isSong(_ song: Song) -> Bool {
        let parts = song.url.pathComponents
        return (song.size == 0 || song.size >= 1_000_000) && !parts.contains("Samples") && !parts.contains("Ableton") && !parts.contains("Mocawave")
    }

    /// Hidden files, packages and what the system keeps for itself are left out. It asks the disk for the names of each folder and
    /// only then about the music: asking about every file takes half a minute on a big exFAT disk.
    static func list(_ root: URL) throws -> [File] {
        let skipped: Set<String> = ["Library", "node_modules", "System Volume Information", "$RECYCLE.BIN"]
        let packages: Set<String> = ["app", "bundle", "framework", "photoslibrary", "musiclibrary", "tvlibrary", "logicx", "band", "component", "vst", "vst3", "aaxplugin", "plugin", "pkg",
                                     "backupdb", "backup", "previous", "inprogress", "interrupted"]
        var found: [File] = [], waiting = [root.path], first = true
        while let folder = waiting.popLast() {
            if Task.isCancelled { throw CancellationError() }
            guard let open = opendir(folder) else {
                // One closed folder does not hide the others. The disk itself going away does.
                if first || access(root.path, R_OK) != 0 { throw CocoaError(.fileReadUnknown) }
                continue
            }
            first = false
            defer { closedir(open) }
            while let entry = readdir(open) {
                let name = withUnsafePointer(to: &entry.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) { String(cString: $0) } }
                guard !name.hasPrefix(".") else { continue }
                let path = folder + "/" + name, type = (name as NSString).pathExtension.lowercased(), isMusic = DJLibraryImport.audioExtensions.contains(type)
                var kind = Int32(entry.pointee.d_type), about = stat()
                // Some servers do not say what an entry is.
                if kind == DT_UNKNOWN || kind == DT_REG && isMusic {
                    guard lstat(path, &about) == 0 else { continue }
                    kind = about.st_mode & S_IFMT == S_IFDIR ? DT_DIR : about.st_mode & S_IFMT == S_IFREG ? DT_REG : DT_LNK
                }
                if kind == DT_DIR, !skipped.contains(name), !packages.contains(type) { waiting.append(path) }
                else if kind == DT_REG, isMusic { found.append(File(path: path, size: Int(about.st_size))) }
            }
        }
        guard access(root.path, R_OK) == 0 else { throw CocoaError(.fileReadNoSuchFile) }
        return found.sorted { $0.path < $1.path }
    }
}

/// A disk, a pen drive, a server or a folder of this Mac, to look through without bringing it into the library.
nonisolated struct DJDisk: Identifiable, Equatable, Sendable {
    let root: String
    let name: String
    var isVolume = true
    var isNetwork = false
    var connected = true
    /// The artist let the app read it.
    var granted = false
    /// The Music folder of this Mac: always looked through.
    var always = false
    var free: Int?
    var id: String { root }

    var icon: String {
        !connected ? "externaldrive.badge.xmark" : !isVolume ? "folder" : isNetwork ? "externaldrive.connected.to.line.below" : "externaldrive"
    }
}

/// The disks connected to this Mac, and the ones that were. They are only read, never changed.
@MainActor
final class DJDisks: ObservableObject {
    nonisolated deinit {}

    @Published private(set) var disks: [DJDisk] = []
    @Published private(set) var indexes: [String: DJDiskIndex] = [:]
    @Published private(set) var reading: Set<String> = []
    @Published private(set) var failed: Set<String> = []
    /// Grows each time a disk is plugged in, so what the library had on it comes back.
    @Published private(set) var arrivals = 0
    /// The songs of the library, and where else each song is.
    @Published private(set) var owned: Set<String> = []
    @Published private(set) var places: [String: [String]] = [:]
    /// The songs of rekordbox, wherever their files are.
    @Published private(set) var rekordbox: [DJDiskIndex.Song] = []
    /// The name of the DJ program they are from.
    private var program = "rekordbox"
    var onChange: () -> Void = {}

    private let store: DJFolderStore
    private let directory: URL
    private let volumes: () -> [DJDisk]
    /// Whether macOS lets the app read a disk nobody picked. It may ask the artist first, so never on the main thread.
    private let opens: @Sendable (String) -> Bool
    private let defaults: UserDefaults
    private var trying: Set<String> = []
    private var lastLook: [String: Date] = [:]
    private static let leftKey = "DJDisks.left.v1"
    private var tasks: [String: Task<Void, Never>] = [:]
    private var comparing: Task<Void, Never>?
    private var watch: [AnyCancellable] = []

    init(directory: URL, store: DJFolderStore? = nil, volumes: @escaping () -> [DJDisk] = { DJDisks.music + DJDisks.mounted() },
         defaults: UserDefaults = .standard, opens: @escaping @Sendable (String) -> Bool = DJDisks.opens) {
        (self.directory, self.store, self.volumes) = (directory, store ?? DJFolderStore(storageKey: "DJDiskStore.bookmarks.v1"), volumes)
        (self.defaults, self.opens) = (defaults, opens)
        let center = NSWorkspace.shared.notificationCenter
        watch = [center.publisher(for: NSWorkspace.didMountNotification).sink { [weak self] _ in MainActor.assumeIsolated { self?.refresh(); self?.arrivals += 1 } },
                 center.publisher(for: NSWorkspace.didUnmountNotification).sink { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } },
                 center.publisher(for: NSWorkspace.didRenameVolumeNotification).sink { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }]
        refresh()
    }

    /// Disk images of installers are read only, and are not where music is kept.
    nonisolated static func mounted() -> [DJDisk] {
        let keys: Set<URLResourceKey> = [.volumeLocalizedNameKey, .volumeIsLocalKey, .volumeIsReadOnlyKey, .volumeIsBrowsableKey, .volumeAvailableCapacityKey]
        return (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: Array(keys), options: [.skipHiddenVolumes]) ?? []).compactMap { url in
            guard url.path.hasPrefix("/Volumes/") else { return nil }
            let values = try? url.resourceValues(forKeys: keys)
            guard values?.volumeIsReadOnly != true, values?.volumeIsBrowsable != false else { return nil }
            return DJDisk(root: url.standardizedFileURL.path, name: values?.volumeLocalizedName ?? url.lastPathComponent, isNetwork: values?.volumeIsLocal == false, free: values?.volumeAvailableCapacity)
        }
    }

    /// The app may read the whole Music folder, so what is loose in it is found too.
    nonisolated static var music: [DJDisk] {
        guard !AppDelegate.hosting, let url = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first?.resolvingSymlinksInPath().standardizedFileURL else { return [] }
        return [DJDisk(root: url.path, name: FileManager.default.displayName(atPath: url.path), isVolume: false, granted: true, always: true)]
    }

    nonisolated static func opens(_ root: String) -> Bool {
        guard !AppDelegate.hosting, let folder = opendir(root) else { return false }
        closedir(folder)
        return true
    }

    /// A disk plugged in is looked through without asking, unless the artist said to stop.
    private func open(_ disk: DJDisk) {
        guard disk.isVolume, disk.connected, !disk.granted, !disk.isNetwork, !(defaults.stringArray(forKey: Self.leftKey) ?? []).contains(disk.root),
              trying.insert(disk.root).inserted else { return }
        let root = disk.root, opens = opens
        Task { [weak self] in
            let can = await Task.detached(priority: .utility) { opens(root) }.value
            self?.trying.remove(root)
            if can { try? self?.grant(URL(fileURLWithPath: root, isDirectory: true)) }
        }
    }

    /// Music copied to a disk while it is plugged in: a new search looks at it again.
    func lookAgain() {
        for disk in disks where disk.connected && disk.granted && !disk.isNetwork && (lastLook[disk.root].map { $0.timeIntervalSinceNow < -60 } ?? true) { read(disk) }
    }

    func refresh() {
        let open = Set(store.restore().map(\.standardizedFileURL.path))
        var found = volumes()
        for index in found.indices { found[index].granted = found[index].always || open.contains(found[index].root) }
        for path in store.paths where !found.contains(where: { $0.root == path }) {
            let isVolume = path.hasPrefix("/Volumes/") && path.split(separator: "/").count == 2
            found.append(DJDisk(root: path, name: (path as NSString).lastPathComponent, isVolume: isVolume, connected: open.contains(path), granted: true))
        }
        disks = found.sorted { ($0.isVolume ? 0 : 1, $0.name.lowercased(), $0.root) < ($1.isVolume ? 0 : 1, $1.name.lowercased(), $1.root) }
        for disk in disks where disk.granted { read(disk) }
        disks.forEach(self.open)
        onChange()
    }

    /// Remembers what the artist picked in the panel.
    func grant(_ url: URL) throws {
        try store.remember(url)
        setLeft(url.standardizedFileURL.path, false)
        tasks[url.standardizedFileURL.path]?.cancel()
        tasks[url.standardizedFileURL.path] = nil
        refresh()
    }

    /// The app looks at it no more. Nothing on it changes, and what is in the library stays there.
    func forget(_ disk: DJDisk) {
        tasks.removeValue(forKey: disk.root)?.cancel()
        store.forget(disk.root)
        // One that is away and forgotten is a new disk when it comes back.
        if disk.connected { setLeft(disk.root, true) }
        indexes[disk.root] = nil
        reading.remove(disk.root)
        try? FileManager.default.removeItem(at: file(disk.root))
        refresh()
    }

    private func setLeft(_ root: String, _ on: Bool) {
        let left = Set(defaults.stringArray(forKey: Self.leftKey) ?? [])
        defaults.set((on ? left.union([root]) : left.subtracting([root])).sorted(), forKey: Self.leftKey)
    }

    func readAgain(_ disk: DJDisk) { read(disk) }

    private func file(_ root: String) -> URL {
        directory.appendingPathComponent(SHA256.hash(data: Data(root.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined() + ".json")
    }

    private func read(_ disk: DJDisk) {
        guard tasks[disk.root] == nil, disk.connected || indexes[disk.root] == nil else { return }
        let root = disk.root, file = file(root), known = indexes[root] != nil, connected = disk.connected
        if connected { reading.insert(root); lastLook[root] = Date() }
        tasks[root] = Task { [weak self] in
            // What was there last time shows at once.
            var before: [DJDiskIndex.File]?
            if !known {
                let saved = await Task.detached(priority: .userInitiated) { () -> ([DJDiskIndex.File], DJDiskIndex)? in
                    guard let files = (try? Data(contentsOf: file)).flatMap({ try? JSONDecoder().decode([DJDiskIndex.File].self, from: $0) }) else { return nil }
                    return (files, DJDiskIndex(root: root, files: files))
                }.value
                guard !Task.isCancelled else { return }
                if let saved { before = saved.0; self?.indexes[root] = saved.1 }
            }
            if connected {
                let old = before, search = Task.detached(priority: .utility) { () -> DJDiskIndex? in
                    let files = try DJDiskIndex.list(URL(fileURLWithPath: root, isDirectory: true))
                    guard files != old else { return nil }
                    try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? JSONEncoder().encode(files).write(to: file, options: .atomic)
                    return DJDiskIndex(root: root, files: files)
                }
                do {
                    let index = try await withTaskCancellationHandler { try await search.value } onCancel: { search.cancel() }
                    guard !Task.isCancelled else { return }
                    if let index { self?.indexes[root] = index }
                    self?.failed.remove(root)
                } catch {
                    guard !Task.isCancelled else { return }
                    self?.failed.insert(root)
                }
            }
            self?.reading.remove(root)
            self?.tasks[root] = nil
        }
    }

    // MARK: Looking

    /// The disk or folder this path is in, the nearest one first.
    func disk(holding path: String) -> DJDisk? {
        disks.filter { path == $0.root || path.hasPrefix($0.root + "/") }.max { ($0.granted ? 1 : 0, $0.root.count) < ($1.granted ? 1 : 0, $1.root.count) }
    }

    func index(holding path: String) -> DJDiskIndex? { disk(holding: path).flatMap { indexes[$0.root] } }

    /// The name of the disk to plug in before this file can play.
    func away(_ url: URL) -> String? {
        let name = DJSongKey.place(url.path)
        return name == "Mac" || disks.contains { $0.connected && url.path.hasPrefix($0.root + "/") } || FileManager.default.fileExists(atPath: "/Volumes/" + name) ? nil : name
    }

    /// Songs the library does not have, on this Mac, on the disks and in rekordbox, each once. What can play now comes first.
    func find(_ query: String, limit: Int = 60) -> [DJDiskIndex.Song] {
        var seen = owned, found: [DJDiskIndex.Song] = []
        let words = DJSongKey.fold(query).split(separator: " ")
        guard !words.isEmpty else { return [] }
        let known = rekordbox.filter { song in words.allSatisfy { song.text.contains($0) } }
        func look(_ disks: [DJDisk]) -> [[DJDiskIndex.Song]] { disks.map { indexes[$0.root]?.find(query) ?? [] } }
        var lists = look(disks.filter(\.connected))
        lists.append(known.filter(isHere))
        lists += look(disks.filter { !$0.connected })
        lists.append(known)
        for list in lists {
            for song in list where DJDiskIndex.isSong(song) && !song.keys.contains(where: seen.contains) {
                seen.formUnion(song.keys)
                found.append(song)
                if found.count == limit { return found }
            }
        }
        return found
    }

    /// Whether it can play now.
    func isHere(_ song: DJDiskIndex.Song) -> Bool { FileManager.default.isReadableFile(atPath: song.url.path) }

    /// Where it was found, by name.
    func label(_ song: DJDiskIndex.Song) -> String { disk(holding: song.url.path).flatMap { $0.isVolume ? $0.name : nil } ?? DJSongKey.place(song.url.path) }

    func owns(_ song: DJDiskIndex.Song) -> Bool { song.keys.contains(where: owned.contains) }

    /// Where else this song is, by name.
    func others(_ song: DJDiskIndex.Song) -> [String] {
        let here = DJSongKey.place(song.url.path)
        return Set(song.keys.flatMap { places[$0] ?? [] } + (song.inRekordbox ? [program] : [])).subtracting([here]).sorted()
    }

    struct Known: Sendable {
        let path: String
        let title, artist: String?
    }

    /// Puts the library, rekordbox and every disk side by side.
    func compare(library: [Known], rekordbox: [Known], program: String = "rekordbox") {
        self.program = program
        let disks = Array(indexes.values)
        comparing?.cancel()
        comparing = Task { [weak self] in
            let (owned, places, songs) = await Task.detached(priority: .userInitiated) { () -> (Set<String>, [String: [String]], [DJDiskIndex.Song]) in
                var owned = Set<String>(), places: [String: Set<String>] = [:]
                for track in library {
                    let keys = DJSongKey.of(path: track.path, title: track.title, artist: track.artist)
                    owned.formUnion(keys)
                    for key in keys { places[key, default: []].insert(DJSongKey.place(track.path)) }
                }
                for track in rekordbox { for key in DJSongKey.of(path: track.path, title: track.title, artist: track.artist) { places[key, default: []].insert(program) } }
                for song in disks.flatMap(\.songs) { for key in song.keys { places[key, default: []].insert(DJSongKey.place(song.url.path)) } }
                // Being in one place only is not worth a word.
                let songs = rekordbox.map { track -> DJDiskIndex.Song in
                    let url = URL(fileURLWithPath: track.path, isDirectory: false), name = DJTrackName(url, title: track.title, artist: track.artist)
                    return .init(url: url, size: 0, title: name.title, artist: name.artist, keys: DJSongKey.of(path: track.path, title: track.title, artist: track.artist),
                                 text: DJSongKey.fold([name.title, name.artist ?? "", track.path].joined(separator: " ")), inRekordbox: true)
                }
                return (owned, places.filter { $0.value.count > 1 }.mapValues { $0.sorted() }, songs)
            }.value
            guard !Task.isCancelled, let self else { return }
            if self.owned != owned { self.owned = owned }
            if self.places != places { self.places = places }
            if self.rekordbox.map(\.url) != songs.map(\.url) { self.rekordbox = songs }
        }
    }
}
