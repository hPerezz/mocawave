import SwiftUI
import UniformTypeIdentifiers

/// Puts a copy of a song in a folder of the Mac. The song stays where it was, and nothing in the folder is ever replaced.
nonisolated enum DJFolderCopy {
    struct Problem: LocalizedError { let errorDescription: String? }

    /// nil when the folder already has this very file, under any name.
    static func copy(_ song: URL, into folder: URL, beside tracks: [URL]) throws -> URL? {
        let copies = DJCopies.find(in: Set(tracks + [song])), first = copies[song] ?? song
        guard !tracks.contains(where: { (copies[$0] ?? $0) == first }) else { return nil }
        let files = FileManager.default
        // Under a hidden name until it is whole, so half a song never shows up as one.
        let part = folder.appendingPathComponent(".mocawave-" + UUID().uuidString, isDirectory: false)
        do {
            try files.copyItem(at: song, to: part)
            let name = song.deletingPathExtension().lastPathComponent, kind = song.pathExtension
            for count in 1...999 {
                let target = folder.appendingPathComponent((count == 1 ? name : "\(name) \(count)") + (kind.isEmpty ? "" : "." + kind), isDirectory: false)
                if files.fileExists(atPath: target.path) { continue }
                try files.moveItem(at: part, to: target)
                return target.standardizedFileURL
            }
            throw CocoaError(.fileWriteFileExists)
        } catch {
            try? files.removeItem(at: part)
            throw plain(error, folder)
        }
    }

    static func make(_ name: String, in place: URL) throws -> URL {
        let folder = place.appendingPathComponent(name, isDirectory: true), files = FileManager.default
        guard !files.fileExists(atPath: folder.path) else { throw Problem(errorDescription: String(localized: "There is already a folder called “\(name)”.")) }
        do { try files.createDirectory(at: folder, withIntermediateDirectories: true) } catch { throw plain(error, place) }
        return folder.standardizedFileURL
    }

    /// The Mac lets the app write in Music, and only read everywhere else.
    private static func plain(_ error: Error, _ folder: URL) -> Error {
        guard let code = (error as? CocoaError)?.code, code == .fileWriteNoPermission || code == .fileWriteVolumeReadOnly else { return error }
        return Problem(errorDescription: String(localized: "The Mac does not let Mocawave write in “\(folder.lastPathComponent)”. Folders inside Music work."))
    }
}

extension DJBrowserSession {
    /// The folders of the Mac in the library, by name.
    var diskFolders: [URL] {
        folders.keys.filter { !playlistURLs.contains($0) }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// Any copy of the song counts.
    func holds(_ track: URL, in folder: URL) -> Bool { folders[folder]?.contains { shown($0) == shown(track) } == true }

    /// Where a new folder goes: beside most of the others.
    var newFolderPlace: URL {
        let parents = Dictionary(grouping: diskFolders) { $0.deletingLastPathComponent().standardizedFileURL }.mapValues(\.count)
        return parents.max { ($0.value, $1.key.path) < ($1.value, $0.key.path) }?.key
            ?? FileManager.default.urls(for: .musicDirectory, in: .userDomainMask)[0].resolvingSymlinksInPath()
    }

    @discardableResult func add(_ track: URL, toFolder folder: URL) -> Task<Void, Never> {
        let name = folder.lastPathComponent, tracks = folders[folder] ?? []
        importsInProgress += 1
        return Task {
            defer { importsInProgress -= 1 }
            do {
                let copy = try await Task.detached(priority: .userInitiated) { try DJFolderCopy.copy(track, into: folder, beside: tracks) }.value
                if let copy { gained(copy, of: track, in: folder) }
                importFeedback = copy == nil ? String(localized: "Already in “\(name)”") : String(localized: "Copied to “\(name)”")
            } catch { importFeedback = error.localizedDescription }
        }
    }

    func makeFolder(_ name: String, _ track: URL?) throws {
        let clean = DJPlaylist.clean(name)
        guard !clean.isEmpty else { throw DJFolderCopy.Problem(errorDescription: String(localized: "Give it a name.")) }
        let folder = try DJFolderCopy.make(clean, in: newFolderPlace)
        do { try folderStore.remember(folder) } catch { bookmarkError = true }
        finishScan(folder: folder, tracks: [], playlists: [])
        if let track { add(track, toFolder: folder) } else { open(.folder(folder)) }
    }
}

/// A track being dragged inside the app.
enum DJCarried {
    static let type = UTType(exportedAs: "com.mocawave.playlist-reorder")

    /// Other apps get the file where it is, nothing is copied or read for it. This app only sees the mark.
    static func provider(file: URL?) -> NSItemProvider {
        DJCopyOnly.install()
        let file = file.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        let provider = file.map { NSItemProvider(object: $0 as NSURL) } ?? NSItemProvider()
        provider.suggestedName = file?.lastPathComponent
        provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .ownProcess) { completion in
            completion(Data([1]), nil)
            return nil
        }
        return provider
    }
}

/// Files let go on a page. A song dragged from the app's own lists is a file too, and is not for the page.
struct DJFilesDrop: DropDelegate {
    @Binding var over: Bool
    let take: ([NSItemProvider]) -> Bool

    func validateDrop(info: DropInfo) -> Bool { !info.hasItemsConforming(to: [DJCarried.type]) && info.hasItemsConforming(to: [.fileURL]) }
    func dropEntered(info: DropInfo) { over = validateDrop(info: info) }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: validateDrop(info: info) ? .copy : .cancel) }
    func dropExited(info: DropInfo) { over = false }
    func performDrop(info: DropInfo) -> Bool {
        over = false
        return validateDrop(info: info) && take(info.itemProviders(for: [.fileURL]))
    }
}

extension View {
    /// Takes the track being dragged over this line of the left menu. `moves` says whether it leaves where it was, for the
    /// sign beside the mouse. `opens` is what a closed folder does when something waits over it, on its way to a list inside.
    /// `files` takes what is dragged from the Finder.
    func takesTrack(_ dragged: Binding<URL?>, moves: @escaping (URL) -> Bool = { _ in false }, opens: @escaping (_ files: Bool) -> (() -> Void)? = { _ in nil },
                    files: (([URL]) -> Void)? = nil, _ take: @escaping (URL) -> Void) -> some View {
        modifier(DJTakesTrack(dragged: dragged, moves: moves, opens: opens, files: files, take: take))
    }
}

private struct DJTakesTrack: ViewModifier {
    @Binding var dragged: URL?
    let moves: (URL) -> Bool
    let opens: (Bool) -> (() -> Void)?
    let files: (([URL]) -> Void)?
    let take: (URL) -> Void
    @State private var over = false
    @State private var waiting: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .overlay { if over { RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor, lineWidth: 2).background(Color.accentColor.opacity(0.15), in: RoundedRectangle(cornerRadius: 6)).allowsHitTesting(false) } }
            .onDrop(of: [DJCarried.type, .fileURL], delegate: Taker(dragged: $dragged, over: $over, waiting: $waiting, moves: moves, opens: opens, files: files, take: take))
    }

    struct Taker: DropDelegate {
        @Binding var dragged: URL?
        @Binding var over: Bool
        @Binding var waiting: Task<Void, Never>?
        let moves: (URL) -> Bool
        let opens: (Bool) -> (() -> Void)?
        let files: (([URL]) -> Void)?
        let take: (URL) -> Void

        /// A drag that was let go outside leaves its track behind, so what is over the line now decides.
        private func fromFinder(_ info: DropInfo) -> Bool { !info.hasItemsConforming(to: [DJCarried.type]) }
        private func takes(_ info: DropInfo) -> Bool { fromFinder(info) ? files != nil : dragged != nil }

        func validateDrop(info: DropInfo) -> Bool { takes(info) || opens(fromFinder(info)) != nil }
        func dropEntered(info: DropInfo) {
            over = takes(info)
            guard !over, let open = opens(fromFinder(info)) else { return }
            waiting?.cancel()
            waiting = Task {
                try? await Task.sleep(nanoseconds: 500_000_000)
                if !Task.isCancelled { open() }
            }
        }
        func dropUpdated(info: DropInfo) -> DropProposal? {
            guard takes(info) else { return DropProposal(operation: .cancel) }
            guard !fromFinder(info), let dragged else { return DropProposal(operation: .copy) }
            return DropProposal(operation: moves(dragged) ? .move : .copy)
        }
        func dropExited(info: DropInfo) { leave() }
        func performDrop(info: DropInfo) -> Bool {
            defer { dragged = nil; leave() }
            guard takes(info) else { return false }
            if fromFinder(info) {
                DJLibraryImport.collect(info.itemProviders(for: [.fileURL])) { [files] in files?($0.compactMap { $0 }) }
                return true
            }
            guard let dragged else { return false }
            take(dragged)
            return true
        }
        private func leave() {
            over = false
            waiting?.cancel()
            waiting = nil
        }
    }
}

/// What follows the mouse.
struct DJCarriedLabel: View {
    let title: String
    var icon = "music.note"

    var body: some View {
        Label { Text(verbatim: title).lineLimit(1) } icon: { Image(systemName: icon) }
            .font(.system(size: 12, weight: .medium)).foregroundStyle(.white)
            .padding(.horizontal, 10).frame(height: 26).frame(maxWidth: 240).fixedSize(horizontal: true, vertical: false)
            .background(Color.accentColor, in: Capsule())
    }
}
