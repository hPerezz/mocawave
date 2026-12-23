import AppKit
import SwiftUI

/// Writes the set for rekordbox and says how to bring it in: rekordbox never picks a file up by itself.
struct DJSetExportView: View {
    let session: DJBrowserSession
    let store: TabStore
    @ObservedObject var library: DJLiveSetStore
    let id: UUID
    @State private var result: (folder: URL, library: URL, tracks: Int, cues: Int)?
    @State private var problem: String?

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
            } else {
                ProgressView("Writing the set…").controlSize(.small)
            }
        }
        .font(.system(size: 12))
        .padding(16).frame(width: 380, alignment: .leading)
        .solidPopover()
        .task { await export() }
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
        let bars = await session.signals.bars(for: Array(Set(sets.flatMap(\.order)))) { url in session.queue.results[url]?.bpm }
        let closed = await DJClosedAnalysis.lookupForExport(Array(tracks), metadataDirectory: session.queue.cacheDirectory)
        let sources = open.merging(closed) { first, _ in first }
        let metadata = session.queue.results
        let durations = metadata.compactMapValues(\.duration).merging(sources.compactMapValues(\.duration)) { first, _ in first }
        let jobs = sets.map { set -> Job in
            let schedule = DJSetSchedule(set, durations: durations, bars: bars)
            return Job(name: set.name, entries: schedule.entries, anchor: set.anchor, impact: schedule.landing ?? 0)
        }
        let cues = sources.mapValues(\.cues), include = DJTimedSetExport.Cues.chosen
        let parts = DJTrackParts.saved(in: session.queue.cacheDirectory.deletingLastPathComponent())
        do {
            let saved = try await Task.detached(priority: .userInitiated) { () -> (URL, URL, Int, Int) in
                let first = jobs[0]
                let folder = try DJTimedSetExport.save(name: first.name, entries: first.entries, metadata: metadata, cues: cues, parts: parts,
                                                       anchor: first.anchor, impact: first.impact, musicRoot: music, include: include)
                let playlists = try jobs.enumerated().compactMap { index, job -> DJRekordboxXML.Playlist? in
                    do {
                        let tracks = try DJTimedSetExport.prepare(entries: job.entries, metadata: metadata, cues: cues, parts: parts,
                                                                  anchor: job.anchor, impact: job.impact, include: include).tracks
                        return .init(name: job.name, tracks: tracks)
                    } catch where index > 0 { return nil }   // an older set with a moved file must not block this one
                }
                return (folder, try DJTimedSetExport.saveLibrary(playlists, musicRoot: music),
                        playlists[0].tracks.count, playlists[0].tracks.reduce(0) { $0 + $1.cues.count })
            }.value
            result = saved
            if current.exported != true { library.markExported(id) }
        } catch { problem = error.localizedDescription }
    }
}
