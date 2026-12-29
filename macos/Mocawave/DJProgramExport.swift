import AppKit
import SwiftUI

/// Sends a set or playlists to Serato DJ, Traktor or Engine DJ, each the safest way it has: new crates for Serato, and a file
/// that Traktor or Engine imports. rekordbox keeps its own export.
@MainActor
enum DJProgramExport {
    struct Saved: Equatable, Sendable {
        let folder: URL
        /// What the program imports. Serato has nothing to import: its crates are already in place.
        var files: [URL] = []
        var orders: [URL] = []
        var lists = 0, tracks = 0, cues = 0
        /// Files that were not found, and tracks on a disk the program looks at apart.
        var left = 0, away = 0
    }

    struct List: Sendable {
        let name: String
        let group: String?
        let tracks: [DJRekordboxXML.Track]
        let order: [String]
    }

    static func run(_ item: DJSetExport.Item, to program: DJProgram, session: DJBrowserSession, store: TabStore, music: URL? = nil, running: Bool? = nil,
                    step: (DJSetExport.Step) -> Void) async throws -> Saved {
        guard let music = music ?? DJProgram.music else { throw DJSetExport.Problem(errorDescription: String(localized: "The Music folder is unavailable.")) }
        let running = running ?? program.isRunning
        // Said before the tracks are read, which takes a while.
        if program == .serato, running { throw DJSeratoCrates.Refusal.open }
        var set: DJLiveSet?, sources: [(url: URL, name: String, group: String?)] = [], group: String?
        switch item {
        case .set(let id): set = session.sets.sets.first { $0.id == id }
        case .list(let list): sources = [(list, session.listName(list), nil)]
        case .group(let name): (sources, group) = (session.playlists(in: name).map { ($0, session.listName($0), nil) }, name)
        }
        // A set needs all its files. A playlist goes without the ones that are away.
        let names = DJSetExport.names(sources, sets: [])
        let lists = sources.map { source in (name: names[source.url]?.list ?? source.name, tracks: (session.folders[source.url] ?? []).filter { FileManager.default.isReadableFile(atPath: $0.path) }) }
            .filter { !$0.tracks.isEmpty }
        let all = set?.order ?? lists.flatMap(\.tracks), everything = Array(Set(all))
        guard !all.isEmpty else { throw DJSetExport.Problem(errorDescription: String(localized: "There is nothing to export here yet.")) }

        let (bars, sourcesOf, durations) = try await DJSetExport.read(everything, session: session, store: store, step: step)
        let metadata = session.queue.results, cues = sourcesOf.mapValues(\.cues), include = DJTimedSetExport.Cues.chosen
        let parts = Dictionary(everything.compactMap { url in session.signals.timeline(url, bars: bars).map { (url.standardizedFileURL, $0) } }) { first, _ in first }
        let schedule = set.map { DJSetSchedule($0, durations: durations, bars: bars) }
        let left = sources.reduce(0) { $0 + (session.folders[$1.url]?.count ?? 0) } - lists.reduce(0) { $0 + $1.tracks.count }
        let title = set?.name, anchor = set?.anchor
        try Task.checkCancellation()
        return try await Task.detached(priority: .userInitiated) {
            func list(_ name: String, _ entries: [DJTimedSet.Entry], timed: Bool) throws -> List {
                let made = try DJTimedSetExport.prepare(entries: entries, metadata: metadata, cues: cues, parts: parts, anchor: timed ? anchor : nil,
                                                        impact: timed ? schedule?.landing ?? 0 : 0, include: include, timed: timed)
                let tracks = made.tracks.map { track -> DJRekordboxXML.Track in
                    var track = track
                    track.bpm = metadata[track.url]?.bpm
                    return track
                }
                return List(name: name, group: group, tracks: tracks, order: made.playlist)
            }
            let ready = try schedule.map { [try list(title ?? "", $0.entries, timed: true)] } ?? lists.map { item in
                try list(item.name, item.tracks.map { url in
                    .init(url: url, start: 0, duration: max(0, durations[url] ?? 0), overlap: 0, cueIn: bars[url]?.time(0) ?? 0, sureIn: bars[url]?.sure ?? false)
                }, timed: false)
            }
            var saved = try write(ready, to: program, folder: group ?? title.map { "\($0) (set)" }, music: music, running: running)
            saved.left = left
            return saved
        }.value
    }

    /// Everything goes in Mocawave's own folder. Only Serato gets something in its library: crates that were not there.
    nonisolated static func write(_ lists: [List], to program: DJProgram, folder name: String? = nil, music: URL, running: Bool = false) throws -> Saved {
        let folder = music.appendingPathComponent("Mocawave/Exports/\(DJTimedSetExport.safeName(name ?? lists.first?.name ?? ""))", isDirectory: true)
        var saved = Saved(folder: folder), used = Set<String>(), files: [(URL, Data)] = []
        saved.lists = lists.count
        saved.tracks = lists.reduce(0) { $0 + $1.tracks.count }
        // One name a file, also when only what a file name cannot have told them apart.
        let bases = lists.map { list -> String in
            let base = DJTimedSetExport.safeName(list.name)
            let free = ([base] + (2...9999).map { "\(base) (\($0))" }).first { !used.contains($0.lowercased()) } ?? base
            used.insert(free.lowercased())
            return free
        }
        for (list, base) in zip(lists, bases) {
            files.append((folder.appendingPathComponent("\(base).m3u8"), Data((list.order.joined(separator: "\n") + "\n").utf8)))
            saved.orders.append(files.last!.0)
        }
        switch program {
        case .traktor:
            let disk = DJProgramFile.startDisk
            for (list, base) in zip(lists, bases) {
                files.append((folder.appendingPathComponent("\(base).nml"), try DJTraktorNML.write(name: list.name, tracks: list.tracks, startDisk: disk)))
                saved.files.append(files.last!.0)
                saved.cues += list.tracks.reduce(0) { $0 + DJTraktorNML.cues($1).count }
            }
        case .engine, .rekordbox:
            let document = try DJRekordboxXML.encode(playlists: lists.map { .init(name: $0.name, tracks: $0.tracks, folder: $0.group) }, folder: nil)
            files.append((folder.appendingPathComponent("\(lists.count == 1 ? bases[0] : folder.lastPathComponent) (\(program.name)).xml"), document.data))
            saved.files = [files.last!.0]
            saved.cues = document.marks
        case .serato:
            let added = try DJSeratoCrates.add(lists.map { ($0.name, $0.group, $0.tracks.map(\.url)) }, music: music, running: running)
            (saved.tracks, saved.away) = (added.tracks, added.away)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (file, data) in files { try data.write(to: file, options: .atomic) }
        return saved
    }
}

/// The export of the other programs: one button, and then the step or two the program needs.
struct DJProgramExportView: View {
    let session: DJBrowserSession
    let store: TabStore
    @ObservedObject var library: DJLiveSetStore
    let item: DJSetExport.Item
    let program: DJProgram
    @State var saved: DJProgramExport.Saved?
    @State var problem: String?
    @State private var working: Task<Void, Never>?
    @State private var reading: (done: Int, total: Int)?

    private var isSet: Bool { if case .set = item { return true } else { return false } }
    private var lists: [[URL]] {
        switch item {
        case .set(let id): return library.sets.first { $0.id == id }.map { [$0.order] } ?? []
        case .list(let list): return [session.folders[list] ?? []]
        case .group(let group): return session.playlists(in: group).map { session.folders[$0] ?? [] }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let saved { ready(saved) } else { start }
        }
        .font(.system(size: 12))
        .fixedSize(horizontal: false, vertical: true)
        .padding(16).frame(width: 350, alignment: .leading)
        .solidPopover()
        .onDisappear { working?.cancel() }
    }

    @ViewBuilder private var start: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Export to \(program.name)").font(.headline)
            Text("\(lists.reduce(0) { $0 + $1.count }) tracks").foregroundStyle(.secondary)
        }
        if program == .serato {
            Text("Makes a new crate with the order. Cues stay out: Serato DJ keeps them inside the music files, which Mocawave never changes.").foregroundStyle(.secondary)
        } else if DJTimedSetExport.Cues.chosen == .none {
            Button("Cues off · Change settings") { TabStore.shared.openSettings(.rekordbox) }.buttonStyle(.link)
        } else {
            Text("Goes with the order, the key and the cues.").foregroundStyle(.secondary)
        }
        if let problem { Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
        HStack(spacing: 8) {
            if working != nil {
                if let reading {
                    ProgressView(value: Double(reading.done), total: Double(max(1, reading.total))) { Text("Reading the tracks · \(reading.done) of \(reading.total)") }.controlSize(.small)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            Spacer(minLength: 0)
            Button(problem == nil ? "Export" : "Try again", action: send).buttonStyle(.borderedProminent)
                .disabled(working != nil || lists.allSatisfy(\.isEmpty))
        }
    }

    @ViewBuilder private func ready(_ saved: DJProgramExport.Saved) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 18)).foregroundStyle(.green).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("Ready for \(program.name)").font(.headline)
                Group {
                    if program == .serato { Text("\(saved.tracks) tracks") }
                    else if saved.lists > 1 { Text("\(saved.lists) playlists, \(saved.tracks) tracks, \(saved.cues) cues") }
                    else { Text("\(saved.tracks) tracks, \(saved.cues) cues") }
                }
                .font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        if saved.left > 0 { warning("\(saved.left) left out, their files were not found") }
        if saved.away > 0 { warning("\(saved.away) left out: Serato DJ keeps the crates of another disk on that disk") }
        Divider()
        VStack(alignment: .leading, spacing: 7) {
            switch program {
            case .serato:
                Text("Open Serato DJ and look inside the crate **Mocawave**")
            case .traktor:
                step(1, "In Traktor, right-click **Playlists** › **Import Playlist**")
                step(2, saved.files.count > 1 ? "Choose each file of this folder, one at a time" : "Choose this file") { show(saved.files) }
            case .engine, .rekordbox:
                step(1, "In Engine DJ, click **Import** › **Rekordbox** › **Select XML**")
                step(2, "Choose this file, then **Import All**") { show(saved.files) }
                Text("Is Rekordbox not there? Turn it on in Preferences › Library.").font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        if !isSet {
            Divider()
            HStack(spacing: 8) {
                Text("For other apps, .m3u8")
                Spacer(minLength: 8)
                show(saved.orders)
            }
            .frame(minHeight: 20)
        }
    }

    private func show(_ files: [URL]) -> some View {
        Button("Show file") { NSWorkspace.shared.activateFileViewerSelecting(files) }.controlSize(.small)
    }

    private func warning(_ text: LocalizedStringKey) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(.orange)
    }

    private func step(_ number: Int, _ text: LocalizedStringKey) -> some View { step(number, text) { EmptyView() } }

    private func step<Extra: View>(_ number: Int, _ text: LocalizedStringKey, @ViewBuilder extra: () -> Extra) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(number)").monospacedDigit().foregroundStyle(.secondary)
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            extra()
        }
    }

    private func send() {
        (problem, reading) = (nil, nil)
        working = Task {
            defer { (working, reading) = (nil, nil) }
            do {
                saved = try await DJProgramExport.run(item, to: program, session: session, store: store) { step in
                    if case .reading(let done, let total) = step { reading = (done, total) } else { reading = nil }
                }
            } catch where !Task.isCancelled { problem = error.localizedDescription } catch {}
        }
    }
}
