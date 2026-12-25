import AppKit
import SwiftUI

/// Writes the set for rekordbox and says how to bring it in: rekordbox never picks a file up by itself.
struct DJSetExportView: View {
    let session: DJBrowserSession
    let store: TabStore
    @ObservedObject var library: DJLiveSetStore
    @ObservedObject var signals: DJSignalQueue
    let id: UUID
    @State private var result: DJSetExport.Saved?
    @State private var problem: String?
    @State private var copied: (done: Int, total: Int)?
    @State private var reading: (done: Int, total: Int)?
    @State private var round = 0
    @State private var first = false
    @AppStorage(DJLevelCopy.key) private var level = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Export to rekordbox").font(.headline)
                    if let result {
                        Label("\(result.tracks) tracks, \(result.cues) cues", systemImage: "checkmark.circle.fill")
                            .font(.system(size: 11)).foregroundStyle(.green)
                    }
                }
                Spacer(minLength: 8)
                if let result { more(result) }
            }
            if let result {
                VStack(alignment: .leading, spacing: 7) {
                    step(1, "Refresh **rekordbox xml** and open Playlists › Mocawave")
                    // Import Playlist alone leaves the cues of tracks already in the collection as they were.
                    step(2, "Select all, right-click › **Import To Collection**",
                         DJTimedSetExport.Cues.chosen == .none ? nil : "Replaces the cues these tracks had")
                    step(3, "Right-click the set › **Import Playlist**")
                }
                DisclosureGroup("First time? Turn on rekordbox xml", isExpanded: $first) {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("Preferences › View › Layout: **rekordbox xml**")
                        HStack {
                            Text("Advanced › Database: choose this file").fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            Button("Copy Path") { copy(result.library) }.controlSize(.small)
                        }
                    }
                    .padding(.top, 6)
                }
                if DJTimedSetExport.Cues.chosen != .none { Divider(); legend }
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
            if DJTimedSetExport.Cues.chosen == .all, let set = library.sets.first(where: { $0.id == id }) {
                DJPartsButton(session: session, signals: signals, tracks: set.order)
            }
            Divider()
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Same volume on every track")
                    Text("Makes copies, about 100 MB each").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Toggle("Same volume on every track", isOn: $level).labelsHidden().toggleStyle(.switch).controlSize(.small)
            }
            .help("Makes copies in Music › Mocawave › Same volume, around 100 MB a track, and mends cut peaks. Your files stay as they are. rekordbox shows the copies as new tracks.")
        }
        .font(.system(size: 12))
        .padding(16).frame(width: 372, alignment: .leading)
        .solidPopover()
        // Again when the volume option changes, and once the voices are found.
        .task(id: "\(level) \(round)") { await export() }
        .onChange(of: signals.parting == nil) { if $0 { round += 1 } }
    }

    /// The pads read the same on every track, with the names a player shows.
    private var legend: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4), alignment: .leading, spacing: 5) {
            ForEach(DJTimedSetExport.Cues.chosen == .all ? DJCueCode.allCases : [.enter, .leave], id: \.self) { code in
                HStack(spacing: 5) {
                    Text(code.letter).font(.system(size: 10, weight: .bold)).foregroundColor(.black).frame(width: 16, height: 15)
                        .background(RoundedRectangle(cornerRadius: 3).fill(Color(red: Double(code.colour.red) / 255, green: Double(code.colour.green) / 255, blue: Double(code.colour.blue) / 255)))
                    Text(verbatim: code.name).font(.system(size: 10)).lineLimit(1).fixedSize()
                }
                .help(code.meaning)
                .accessibilityElement(children: .ignore).accessibilityLabel(Text(verbatim: "\(code.letter), \(code.meaning)"))
            }
        }
    }

    private func more(_ result: DJSetExport.Saved) -> some View {
        Menu {
            Button("Show file") { NSWorkspace.shared.activateFileViewerSelecting([result.library]) }
            Button("Copy file path") { copy(result.library) }
            Button("Show .m3u8, only the order") {
                NSWorkspace.shared.activateFileViewerSelecting([DJTimedSetExport.playlistFile(in: result.folder) ?? result.folder])
            }
            Divider()
            Button("Choose which cues go") { TabStore.shared.openSettings(.rekordbox) }
        } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("More").accessibilityLabel("More")
    }

    private func step(_ number: Int, _ text: LocalizedStringKey, _ warning: LocalizedStringKey? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(number)").monospacedDigit().foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(text).fixedSize(horizontal: false, vertical: true)
                if let warning { Text(warning).font(.system(size: 11)).foregroundStyle(.orange) }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func copy(_ file: URL) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(file.path, forType: .string)
    }

    private func export() async {
        (problem, result, copied, reading) = (nil, nil, nil, nil)
        do {
            result = try await DJSetExport.run(id, session: session, store: store, library: library, level: level) { step in
                switch step {
                case .reading(let done, let total): (reading, copied) = ((done, total), nil)
                case .copying(let done, let total): (reading, copied) = (nil, (done, total))
                case .writing: (reading, copied) = (nil, nil)
                }
            }
        } catch where !Task.isCancelled {
            (reading, copied, problem) = (nil, nil, error.localizedDescription)
        } catch {}
    }
}
