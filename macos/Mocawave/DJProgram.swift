import AppKit
import Combine

/// The DJ programs whose playlists show in the left menu and that Export sends to. All of them come in as the same kind of
/// library, so the rest of the app never asks which one it is.
nonisolated enum DJProgram: String, CaseIterable, Identifiable, Sendable {
    case rekordbox, serato, traktor, engine
    var id: String { rawValue }

    var name: String {
        switch self {
        case .rekordbox: return "rekordbox"
        case .serato: return "Serato DJ"
        case .traktor: return "Traktor"
        case .engine: return "Engine DJ"
        }
    }

    /// Each version of Traktor has a name of its own.
    private var bundles: [String] {
        switch self {
        case .rekordbox: return ["com.pioneerdj.rekordboxdj"]
        case .serato: return ["com.serato.seratodj", "com.serato.seratodjlite"]
        case .traktor: return ["com.native-instruments.Traktor Pro 4", "com.native-instruments.Traktor Pro 3", "com.native-instruments.Traktor"]
        case .engine: return ["com.air-music-technology.EnginePrime"]
        }
    }

    var isInstalled: Bool { bundles.contains { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil } }

    /// Serato keeps its library in memory and writes it again on closing.
    var isRunning: Bool {
        NSWorkspace.shared.runningApplications.contains { app in
            bundles.contains(app.bundleIdentifier ?? "") || self == .serato && app.localizedName?.lowercased().hasPrefix("serato dj") == true
        }
    }

    /// What was read last time. rekordbox keeps the file it always had.
    var bookFile: String { self == .rekordbox ? "DJRekordbox.json" : "DJProgram-\(rawValue).json" }

    /// The programs on this Mac: the app, or the library it leaves in the Music folder.
    static func found(music: URL?) -> Set<DJProgram> {
        Set(allCases.filter { program in
            if program.isInstalled { return true }
            guard let music else { return false }
            switch program {
            case .serato: return FileManager.default.fileExists(atPath: DJSeratoCrates.library(in: music).path)
            case .engine: return FileManager.default.fileExists(atPath: DJEngineLibrary.database(in: music).path)
            case .rekordbox, .traktor: return false
            }
        })
    }

    /// The Music folder itself, not the one inside the app's container.
    static var music: URL? { FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first?.resolvingSymlinksInPath() }
}

/// The program the artist plays with. Until they pick one, it is the one they seem to use.
@MainActor
final class DJProgramChoice: ObservableObject {
    nonisolated deinit {}
    static let key = "DJProgram"
    static let shared: DJProgramChoice = {
        // Unit tests never look at what this Mac has.
        guard !AppDelegate.hosting else { return DJProgramChoice(defaults: UserDefaults(suiteName: "DJProgramChoice.tests")!, usesRekordbox: true, found: []) }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first, music = DJProgram.music
        let traces = [support?.appendingPathComponent("Mocawave-1.6/\(DJProgram.rekordbox.bookFile)"), music.map { DJTimedSetExport.libraryFile(musicRoot: $0) }]
        let found = DJProgram.found(music: music)
        return DJProgramChoice(usesRekordbox: found.contains(.rekordbox) || traces.contains { $0.map { FileManager.default.fileExists(atPath: $0.path) } == true }, found: found)
    }()

    @Published private(set) var program: DJProgram
    /// Picked by the artist, not guessed.
    private(set) var isChosen: Bool
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard, usesRekordbox: Bool, found: Set<DJProgram>) {
        let saved = defaults.string(forKey: Self.key).flatMap(DJProgram.init)
        self.defaults = defaults
        (program, isChosen) = (saved ?? Self.guess(usesRekordbox: usesRekordbox, found: found), saved != nil)
    }

    /// Who has rekordbox keeps it. Otherwise the program on this Mac, and rekordbox when there is none.
    nonisolated static func guess(usesRekordbox: Bool, found: Set<DJProgram>) -> DJProgram {
        usesRekordbox ? .rekordbox : DJProgram.allCases.first(where: found.contains) ?? .rekordbox
    }

    func choose(_ program: DJProgram) {
        defaults.set(program.rawValue, forKey: Self.key)
        isChosen = true
        if program != self.program { self.program = program }
    }
}

/// What keeps a library from being read, in one line with the way to fix it.
nonisolated enum DJProgramProblem: LocalizedError, Equatable {
    case noLibrary(DJProgram), unreadable(DJProgram), noFolder

    var errorDescription: String? {
        switch self {
        case .noLibrary(let program): return String(localized: "There is no \(program.name) library in the Music folder. Open \(program.name) once and try again.")
        case .unreadable(let program): return String(localized: "Mocawave could not read this \(program.name) library. Close \(program.name) and try again.")
        case .noFolder: return String(localized: "There is no Traktor collection in this folder. Choose Native Instruments, in Documents.")
        }
    }
}

/// Paths and names that every library needs.
nonisolated enum DJProgramFile {
    /// A file the app may not open is still there: only a missing one is gone.
    static func exists(_ path: String) -> Bool {
        var about = stat()
        return stat(path, &about) == 0 || errno != ENOENT && errno != ENOTDIR
    }

    /// The name of the disk macOS starts from. The libraries write it where a path has nothing.
    static var startDisk: String {
        (try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeNameKey]))?.volumeName ?? "Macintosh HD"
    }

    /// The disk a path is on, nil for the one macOS starts from.
    static func disk(_ path: String) -> String? {
        let parts = path.split(separator: "/", maxSplits: 2).map(String.init)
        return parts.count > 1 && parts[0] == "Volumes" ? parts[1] : nil
    }

    /// The same list gets the same id every time, so an open folder stays open.
    static func id(_ kind: String, _ path: [String]) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in path.joined(separator: "\u{1F}").precomposedStringWithCanonicalMapping.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
        return kind + String(hash, radix: 16)
    }

    /// "5:32", "05:32.22" or "1:02:03" in seconds.
    static func seconds(_ text: String) -> Double? {
        let parts = text.split(separator: ":").map { Double($0) }
        guard !parts.isEmpty, !parts.contains(where: { $0 == nil }) else { return nil }
        return parts.reduce(0) { $0 * 60 + ($1 ?? 0) }
    }

    static func bpm(_ value: Double?) -> Int? { value.flatMap { $0.isFinite && $0 > 0 && $0 < 1000 ? Int($0.rounded()) : nil } }
    static func text(_ value: String?) -> String? { value.flatMap { $0.isEmpty ? nil : $0 } }
}

extension DJBrowserSession {
    /// The left menu follows the program. Its first reading waits for the artist, unless they just picked it.
    func use(_ program: DJProgram, picked: Bool) {
        if picked, case .rekordbox = source { source = .all }
        rekordbox.use(file: program.bookFile) { [weak self] in
            try await DJProgramReader.read(program, disks: self?.disks.disks.filter { $0.isVolume && $0.connected && $0.granted }.map(\.root) ?? [])
        }
        // The helper reads rekordbox, and Traktor needs its folder: those wait for the first click.
        if picked, program == .serato || program == .engine { rekordbox.refresh() } else if picked { rekordbox.refreshOnce() }
    }
}

extension DJRekordboxLibrary {
    /// The first time. Only Traktor asks for something before.
    func show(_ program: DJProgram) {
        // With the wrong folder the reading fails, and says which one to choose.
        if program == .traktor, DJTraktorFolder.shared.url == nil, (try? DJTraktorFolder.shared.ask()) == false { return }
        refresh()
    }
}

@MainActor
enum DJProgramReader {
    static func read(_ program: DJProgram, disks: [String]) async throws -> DJRekordboxBook {
        if program == .rekordbox { return try await DJSetAgent.rekordbox() }
        let music = DJProgram.music, folder = program == .traktor ? DJTraktorFolder.shared.url : nil
        return try await Task.detached(priority: .userInitiated) {
            switch program {
            case .rekordbox, .traktor:
                guard let folder, let file = DJTraktorNML.collection(in: folder) else { throw DJProgramProblem.noFolder }
                return try DJTraktorNML.read(file).book(startDisk: DJProgramFile.startDisk)
            case .serato:
                guard let music else { throw DJProgramProblem.noLibrary(.serato) }
                return try DJSeratoCrates.read([DJSeratoCrates.Place(folder: DJSeratoCrates.folder(in: music), root: "")]
                    + disks.map { .init(folder: DJSeratoCrates.folder(in: URL(fileURLWithPath: $0, isDirectory: true)), root: $0) })
            case .engine:
                guard let music else { throw DJProgramProblem.noLibrary(.engine) }
                return try DJEngineLibrary.read(music: music, drives: disks)
            }
        }.value
    }
}

/// Traktor keeps its collection in Documents, which the app only opens after the artist picks the folder, once.
@MainActor
final class DJTraktorFolder: ObservableObject {
    nonisolated deinit {}
    static let shared = DJTraktorFolder()
    @Published private(set) var url: URL?
    private let store: DJFolderStore

    init(store: DJFolderStore? = nil) {
        let store = store ?? DJFolderStore(storageKey: "DJTraktorStore.bookmarks.v1")
        self.store = store
        url = store.restore().last
    }

    /// The folder, once it has a collection in it.
    func take(_ folder: URL) throws {
        let before = store.paths
        try store.remember(folder)
        guard DJTraktorNML.collection(in: folder) != nil else {
            if !before.contains(folder.standardizedFileURL.resolvingSymlinksInPath().path) { store.forget(folder.standardizedFileURL.resolvingSymlinksInPath().path) }
            throw DJProgramProblem.noFolder
        }
        for path in before where path != folder.standardizedFileURL.resolvingSymlinksInPath().path { store.forget(path) }
        url = folder
    }

    /// Asks for it, already standing in the right place. False when the artist gave up.
    func ask() throws -> Bool {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.message = String(localized: "Choose the Native Instruments folder")
        panel.directoryURL = DJProgram.music?.deletingLastPathComponent().appendingPathComponent("Documents/Native Instruments", isDirectory: true)
        guard panel.runModal() == .OK, let folder = panel.url else { return false }
        try take(folder)
        return true
    }
}
