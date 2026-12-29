import AppKit
import SwiftUI

/// Writes the set or playlist for rekordbox and says how to bring it in: rekordbox never picks a file up by itself.
struct DJExportFilesView: View {
    let session: DJBrowserSession
    let store: TabStore
    @ObservedObject var library: DJLiveSetStore
    @ObservedObject var signals: DJSignalQueue
    let item: DJSetExport.Item
    @State private var result: DJSetExport.Saved?
    @State private var problem: String?
    @State private var copied: (done: Int, total: Int)?
    @State private var reading: (done: Int, total: Int)?
    @State private var round = 0
    @State private var open: DJSetExportReady.Part?
    @AppStorage(DJLevelCopy.key) private var level = false

    private var isList: Bool { if case .set = item { return false } else { return true } }
    private var isGroup: Bool { if case .group = item { return true } else { return false } }
    private var tracks: [URL] {
        switch item {
        case .set(let id): return library.sets.first { $0.id == id }?.order ?? []
        case .list(let list): return session.folders[list] ?? []
        case .group(let group): return session.tracks(in: group)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let result {
                DJSetExportReady(result: result, cues: DJTimedSetExport.Cues.chosen, isList: isList, isGroup: isGroup, open: $open)
            } else {
                Text("Export to rekordbox").font(.headline)
                if let problem {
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
                    ProgressView(isGroup ? "Writing the playlists…" : isList ? "Writing the playlist…" : "Writing the set…").controlSize(.small)
                }
            }
            if DJTimedSetExport.Cues.chosen == .all, open == .cues || signals.parting != nil {
                DJPartsButton(session: session, signals: signals, tracks: tracks)
            }
            Divider()
            HStack(spacing: 8) {
                Text("Same volume")
                Spacer(minLength: 8)
                Text(verbatim: "+" + ByteCountFormatter.string(fromByteCount: Int64(tracks.count) * 100_000_000, countStyle: .file))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Toggle("Same volume on every track", isOn: $level).labelsHidden().toggleStyle(.switch).controlSize(.mini)
            }
            .frame(minHeight: 20)
            .tip("Makes copies in Music › Mocawave › Same volume, around 100 MB a track, and mends cut peaks. Your files stay as they are. rekordbox shows the copies as new tracks.")
        }
        .font(.system(size: 12))

        // Again when the volume option changes, and once the voices are found.
        .task(id: "\(level) \(round)") { await export() }
        .onChange(of: signals.parting == nil) { if $0 { round += 1 } }
    }

    private func export() async {
        (problem, result, copied, reading) = (nil, nil, nil, nil)
        do {
            result = try await DJSetExport.run(item, session: session, store: store, library: library, level: level) { step in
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

/// The set or playlist is written. How to bring it in and what the pads mean open with a click.
struct DJSetExportReady: View {
    enum Part { case steps, cues }

    let result: DJSetExport.Saved
    let cues: DJTimedSetExport.Cues
    var isList = false
    var isGroup = false
    @Binding var open: Part?
    @State private var first = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 18)).foregroundStyle(.green).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("Ready for rekordbox").font(.headline)
                Text(isGroup ? "\(result.lists) playlists, \(result.tracks) tracks, \(result.cues) cues" : "\(result.tracks) tracks, \(result.cues) cues").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            more
        }
        if cues != .none {
            Text("Import the XML for cues. M3U8 only saves track order.").font(.caption).foregroundStyle(.secondary)
        }
        if result.left > 0 {
            Label("\(result.left) left out, their files were not found", systemImage: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(.orange)
        }
        Divider()
        row(.steps, "How to import") { EmptyView() }
        if open == .steps {
            VStack(alignment: .leading, spacing: 7) {
                step(1, "Refresh **rekordbox xml** and open Playlists › Mocawave")
                // Import Playlist alone leaves the cues of tracks already in the collection as they were.
                if isGroup {
                    step(2, "Right-click the folder › **Import Playlist**. All its playlists come in")
                    if cues != .none {
                        step(3, "Tracks rekordbox already had: open each playlist, select all, right-click › **Import To Collection**", "Replaces the cues these tracks had")
                    }
                } else {
                    step(2, "Select all, right-click › **Import To Collection**", cues == .none ? nil : "Replaces the cues these tracks had")
                    step(3, isList ? "Right-click the playlist › **Import Playlist**" : "Right-click the set › **Import Playlist**")
                }
                DisclosureGroup("First time? Turn on rekordbox xml", isExpanded: $first) {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("Preferences › View › Layout: **rekordbox xml**")
                        Text("Advanced › Database: choose this file")
                        Button("Copy Path") { copy(result.library) }.controlSize(.small)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
                }
            }
        }
        if cues != .none {
            Divider()
            row(.cues, "Cues") {
                if open != .cues { HStack(spacing: 3) { ForEach(pads, id: \.self) { pad($0) } }.accessibilityHidden(true) }
            }
            if open == .cues {
                if !result.confidence.isEmpty {
                    Text(verbatim: result.confidence).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(pads, id: \.self) { code in
                        HStack(spacing: 7) {
                            pad(code)
                            Text(verbatim: code.name).font(.system(size: 11, weight: .medium)).frame(width: 62, alignment: .leading)
                            Text(verbatim: code.meaning).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .accessibilityElement(children: .ignore).accessibilityLabel(Text(verbatim: "\(code.letter), \(code.meaning)"))
                    }
                }
            }
        }
        if isList {
            Divider()
            HStack(spacing: 8) {
                Text("For other apps, .m3u8")
                Spacer(minLength: 8)
                Button("Show file", action: showOrder).controlSize(.small)
            }
            .frame(minHeight: 20)
        }
    }

    private func showOrder() { NSWorkspace.shared.activateFileViewerSelecting([(isGroup ? nil : DJTimedSetExport.playlistFile(in: result.folder)) ?? result.folder]) }

    /// The pads read the same on every track. A playlist has no mixes yet, so no way out either.
    private var pads: [DJCueCode] { (cues == .all ? DJCueCode.allCases : [.enter, .leave]).filter { !isList || $0 != .leave } }

    private func pad(_ code: DJCueCode) -> some View {
        Text(code.letter).font(.system(size: 10, weight: .medium)).foregroundColor(.ink.opacity(0.93)).padding(.leading, 2).frame(width: 18, height: 15)
            .background(MocaTint(color: Color(red: Double(code.colour.red) / 255, green: Double(code.colour.green) / 255, blue: Double(code.colour.blue) / 255)))
    }

    private func row<Extra: View>(_ part: Part, _ title: LocalizedStringKey, @ViewBuilder extra: () -> Extra) -> some View {
        Button { open = open == part ? nil : part } label: {
            HStack(spacing: 8) {
                Text(title)
                Spacer(minLength: 8)
                extra()
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                    .rotationEffect(.degrees(open == part ? 90 : 0))
            }
            .frame(minHeight: 20).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title).accessibilityValue(open == part ? "Expanded" : "Collapsed")
    }

    private var more: some View {
        Menu {
            Button("Show file") { NSWorkspace.shared.activateFileViewerSelecting([result.library]) }
            Button("Copy file path") { copy(result.library) }
            if !isList { Button("Show .m3u8, only the order", action: showOrder) }
            Divider()
            Button("Choose which cues go") { TabStore.shared.openSettings(.rekordbox) }
        } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .tip("More").accessibilityLabel("More")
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
}
