import AppKit
import SwiftUI

/// Writes the set for rekordbox and says how to bring it in: rekordbox never picks a file up by itself.
struct DJSetExportView: View {
    let session: DJBrowserSession
    let store: TabStore
    @ObservedObject var library: DJLiveSetStore
    @ObservedObject var signals: DJSignalQueue
    let id: UUID
    @State private var result: (folder: URL, library: URL, tracks: Int, cues: Int)?
    @State private var problem: String?
    @State private var copied: (done: Int, total: Int)?
    @State private var reading: (done: Int, total: Int)?
    @State private var round = 0
    @AppStorage(DJLevelCopy.key) private var level = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Export to rekordbox").font(.headline)
            if let result {
                Label("Saved \(result.tracks) tracks with \(result.cues) cues", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                option("Only the first time, in rekordbox Preferences", [
                    "View › Layout: turn on rekordbox xml.",
                    "Advanced › Database › rekordbox xml: set Imported Library to this file."
                ])
                HStack {
                    Button("Copy file path") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(result.library.path, forType: .string)
                    }
                    Button("Show file") { NSWorkspace.shared.activateFileViewerSelecting([result.library]) }
                }
                // Import Playlist alone leaves the cues of tracks already in the collection as they were.
                option("Every time", [
                    "In the rekordbox sidebar open rekordbox xml, refresh it, and click your set under Playlists › Mocawave.",
                    "Select all its tracks (⌘A), right-click and choose Import To Collection. This brings the cues, and replaces the ones those tracks had.",
                    "Right-click the set and choose Import Playlist."
                ])
                if DJTimedSetExport.Cues.chosen != .none { legend }
                Button("Choose which cues go") { TabStore.shared.openSettings(.rekordbox) }.buttonStyle(.link)
                Divider()
                HStack {
                    Text("The .m3u8 file brings only the order, without cues.").foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button("Show .m3u8") {
                        NSWorkspace.shared.activateFileViewerSelecting([DJTimedSetExport.playlistFile(in: result.folder) ?? result.folder])
                    }
                }
            } else if let problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Try again") { Task { await export() } }
            } else if let copied {
                ProgressView(value: Double(copied.done), total: Double(max(1, copied.total))) { Text("Evening the volume · \(copied.done) of \(copied.total)") }
                    .controlSize(.small)
            } else if let reading {
                ProgressView(value: Double(reading.done), total: Double(max(1, reading.total))) { Text("Reading the tracks · \(reading.done) of \(reading.total)") }
                    .controlSize(.small)
            } else {
                ProgressView("Writing the set…").controlSize(.small)
            }
            Divider()
            if DJTimedSetExport.Cues.chosen == .all, let set = library.sets.first(where: { $0.id == id }) {
                DJPartsButton(session: session, signals: signals, tracks: set.order)
            }
            VStack(alignment: .leading, spacing: 3) {
                Toggle("Same volume on every track", isOn: $level).toggleStyle(.switch).controlSize(.small)
                Text("Makes copies in Music › Mocawave › Same volume, around 100 MB a track, and mends cut peaks. Your files stay as they are. rekordbox shows the copies as new tracks.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.system(size: 12))
        .padding(16).frame(width: 380, alignment: .leading)
        .solidPopover()
        // Again when the volume option changes, and once the voices are found.
        .task(id: "\(level) \(round)") { await export() }
        .onChange(of: signals.parting == nil) { if $0 { round += 1 } }
    }

    /// The pads read the same on every track.
    private var legend: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("On the hot cue pads").fontWeight(.semibold)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 4) {
                ForEach(DJTimedSetExport.Cues.chosen == .all ? DJCueCode.allCases : [.enter, .leave], id: \.self) { code in
                    HStack(spacing: 6) {
                        Text(code.letter).font(.system(size: 11, weight: .bold)).foregroundColor(.black).frame(width: 18, height: 16)
                            .background(RoundedRectangle(cornerRadius: 3).fill(Color(red: Double(code.colour.red) / 255, green: Double(code.colour.green) / 255, blue: Double(code.colour.blue) / 255)))
                        Text(code.meaning)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func option(_ title: LocalizedStringKey, _ steps: [LocalizedStringKey]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).fontWeight(.semibold)
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if steps.count > 1 { Text("\(index + 1).").monospacedDigit().foregroundStyle(.secondary) }
                    Text(step).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private struct Job: Sendable {
        let name: String
        let entries: [DJTimedSet.Entry]
        let anchor: URL?
        let impact: Double
    }

    private func export() async {
        problem = nil
        result = nil
        copied = nil
        reading = nil
        guard let current = library.sets.first(where: { $0.id == id }),
              let music = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first?.resolvingSymlinksInPath() else {
            problem = String(localized: "The Music folder is unavailable.")
            return
        }
        // Sets exported before stay in the shared file, so opening it in rekordbox never loses one.
        let sets = [current] + library.sets.filter { $0.id != id && $0.exported == true }
        var open: [URL: DJRekordboxPlan.Source] = [:]
        for tab in store.tabs {
            guard let url = tab.viewModel.loadedURL?.standardizedFileURL else { continue }
            open[url] = .init(duration: tab.viewModel.duration, cues: tab.viewModel.cues)
        }
        let tracks = Set(sets.flatMap(\.order)).filter { open[$0] == nil }
        // The cues for each mix belong on the beat, also in sets that were not opened today. Measured first, so the
        // sections of tracks last read by an older detector go along too.
        let bars = await session.signals.bars(for: Array(Set(sets.flatMap(\.order)))) { url in session.queue.results[url]?.bpm } progress: { done, total in
            if !Task.isCancelled { reading = (done, total) }
        }
        guard !Task.isCancelled else { return }
        reading = nil
        let closed = await DJClosedAnalysis.lookupForExport(Array(tracks), metadataDirectory: session.queue.cacheDirectory)
        let sources = open.merging(closed) { first, _ in first }
        let metadata = session.queue.results
        let durations = metadata.compactMapValues(\.duration).merging(sources.compactMapValues(\.duration)) { first, _ in first }
        let jobs = sets.map { set -> Job in
            let schedule = DJSetSchedule(set, durations: durations, bars: bars)
            return Job(name: set.name, entries: schedule.entries, anchor: set.anchor, impact: schedule.landing ?? 0)
        }
        let cues = sources.mapValues(\.cues), include = DJTimedSetExport.Cues.chosen
        let everything = Array(Set(sets.flatMap(\.order)))
        let loudness = await signals.loudness(for: everything)
        let parts = Dictionary(everything.compactMap { url in signals.timeline(url, bars: bars).map { (url.standardizedFileURL, $0) } }) { first, _ in first }
        guard !Task.isCancelled else { return }
        var copies: [URL: URL] = [:]
        if level {
            let needs = DJLevelCopy.room(current.order, loudness, durations: durations, music: music)
            let free = (try? music.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
            if let free, needs > 0, Double(free) < needs + 2e9 {
                problem = String(localized: "The copies need \(ByteCountFormatter.string(fromByteCount: Int64(needs), countStyle: .file)) and this Mac is almost full.")
                return
            }
            // Other sets keep the copies they already have.
            for url in everything {
                if let known = loudness[url], case let copy = DJLevelCopy.place(url, known, music: music), FileManager.default.fileExists(atPath: copy.path) { copies[url.standardizedFileURL] = copy }
            }
            let missing = current.order.filter { copies[$0.standardizedFileURL] == nil }
            copied = (0, missing.count)
            do {
                // Two at a time: a whole track is in memory while it is written.
                try await withThrowingTaskGroup(of: (URL, URL).self) { group in
                    var next = missing.makeIterator()
                    func start() throws {
                        guard let url = next.next() else { return }
                        guard let known = loudness[url] else { throw DJTimedSetExport.ExportError.invalidTrack(url) }
                        group.addTask(priority: .userInitiated) { (url, try DJLevelCopy.make(url, known, music: music)) }
                    }
                    try start()
                    try start()
                    for try await (url, copy) in group {
                        copies[url.standardizedFileURL] = copy
                        copied?.done += 1
                        try Task.checkCancellation()
                        try start()
                    }
                }
            } catch {
                copied = nil
                if !Task.isCancelled { problem = error.localizedDescription }
                return
            }
            copied = nil
        }
        let files = copies
        do {
            let saved = try await Task.detached(priority: .userInitiated) { () -> (URL, URL, Int, Int) in
                let first = jobs[0]
                let folder = try DJTimedSetExport.save(name: first.name, entries: first.entries, metadata: metadata, cues: cues, parts: parts,
                                                       anchor: first.anchor, impact: first.impact, musicRoot: music, include: include, copies: files)
                let playlists = try jobs.enumerated().compactMap { index, job -> DJRekordboxXML.Playlist? in
                    do {
                        let tracks = try DJTimedSetExport.prepare(entries: job.entries, metadata: metadata, cues: cues, parts: parts,
                                                                  anchor: job.anchor, impact: job.impact, include: include, copies: files).tracks
                        return .init(name: job.name, tracks: tracks)
                    } catch where index > 0 { return nil }   // an older set with a moved file must not block this one
                }
                return (folder, try DJTimedSetExport.saveLibrary(playlists, musicRoot: music),
                        playlists[0].tracks.count, playlists[0].tracks.reduce(0) { $0 + $1.cues.count })
            }.value
            guard !Task.isCancelled else { return }
            result = saved
            if current.exported != true { library.markExported(id) }
        } catch { problem = error.localizedDescription }
    }
}
