import SwiftUI

/// The playlists of rekordbox in the sidebar, apart from the artist's own folders. The section folds, and so does each
/// folder in it.
struct DJRekordboxSection: View {
    @ObservedObject var library: DJRekordboxLibrary
    let selected: String?
    let select: (String) -> Void
    let makeSet: (String) -> Void
    @AppStorage("DJSidebar.rekordbox") private var open = true
    @AppStorage("DJSidebar.rekordboxFolders") private var openFolders = ""

    private var folders: Set<String> { Set(openFolders.split(separator: ",").map(String.init)) }

    private func toggle(_ id: String) {
        withAnimation(MocaMotion.state) { openFolders = folders.symmetricDifference([id]).sorted().joined(separator: ",") }
    }

    var body: some View {
        if library.book != nil || DJRekordboxLibrary.installed {
            HStack {
                DJSectionTitle(title: "rekordbox", open: $open)
                if library.reading {
                    ProgressView().controlSize(.mini).frame(width: 20, height: 18)
                } else if library.book != nil {
                    Button { library.refresh() } label: {
                        Image(systemName: "arrow.clockwise").frame(width: 20, height: 18).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Read the playlists from rekordbox again. Your rekordbox library is never changed.")
                    .accessibilityLabel("Update from rekordbox")
                }
            }
            .padding(.horizontal, 10).padding(.top, 16)
            if open {
                if let problem = library.problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundColor(.orange)
                        .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 10)
                }
                if let book = library.book {
                    let rows = book.rows(open: folders)
                    if rows.isEmpty {
                        Text("No playlists with tracks in rekordbox.").font(.caption).foregroundColor(.secondary).padding(.horizontal, 10)
                    }
                    VStack(alignment: .leading, spacing: 4) { ForEach(rows) { row($0) } }
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("See your rekordbox playlists here. Mocawave only reads a copy.")
                            .foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                        Button("Show Playlists") { library.refresh() }.controlSize(.small).disabled(library.reading)
                    }
                    .font(.caption).padding(.horizontal, 10)
                }
            }
        }
    }

    private func row(_ row: DJRekordboxBook.Row) -> some View {
        let item = row.playlist
        let isOpen = folders.contains(item.id)
        let ready = library.ready(item)
        let known = !library.reach.isEmpty
        return Button { if item.folder { toggle(item.id) } else { select(item.id) } } label: {
            HStack(spacing: 9) {
                Image(systemName: item.folder ? "folder" : item.smart ? "gearshape" : "music.note.list").frame(width: 16)
                Text(verbatim: item.name).lineLimit(1)
                Spacer(minLength: 4)
                if item.folder {
                    Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold))
                        .rotationEffect(.degrees(isOpen ? 90 : 0)).foregroundColor(.secondary)
                } else {
                    Text(verbatim: known && ready < item.tracks.count ? "\(ready)/\(item.tracks.count)" : "\(item.tracks.count)")
                        .monospacedDigit().foregroundColor(.secondary)
                }
            }
            .font(.system(size: 12))
            .opacity(item.folder || !known || ready > 0 ? 1 : 0.5)
            .padding(9).padding(.leading, CGFloat(min(row.depth, 4)) * 14)
            .background(selected == item.id ? Color.primary.opacity(0.11) : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(item.folder || !known || ready == item.tracks.count ? Text(verbatim: item.name)
              : Text("\(item.name): \(ready) of \(item.tracks.count) tracks can be played now"))
        .accessibilityValue(item.folder ? Text(isOpen ? "Expanded" : "Collapsed") : Text(verbatim: "\(ready)/\(item.tracks.count)"))
        .contextMenu {
            if !item.folder {
                Button("Make a Set in This Order") { makeSet(item.id) }.disabled(ready == 0)
            }
        }
    }
}

/// What keeps some tracks of a rekordbox playlist from playing, and the way to fix it.
struct DJRekordboxNotice: View {
    let missing: [(track: DJRekordboxBook.Track, reach: DJRekordboxReach)]
    let addFolder: (URL) -> Void

    private var disks: [String] {
        Set(missing.compactMap { item -> String? in if case .disk(let name) = item.reach { return name } else { return nil } }).sorted()
    }

    var body: some View {
        let closed = missing.filter { $0.reach == .closed }
        let gone = missing.filter { $0.reach == .gone }.count
        let away = missing.count - closed.count - gone
        if !missing.isEmpty {
            HStack(spacing: 14) {
                if away > 0 { Label("Disk not connected (\(disks.joined(separator: ", "))): \(away)", systemImage: "externaldrive.badge.xmark") }
                if gone > 0 { Label("Not found on this Mac: \(gone)", systemImage: "questionmark.folder") }
                if let first = closed.first {
                    Label("In folders Mocawave cannot open yet: \(closed.count)", systemImage: "lock")
                    Button("Add Folder…") { addFolder(URL(fileURLWithPath: first.track.path).deletingLastPathComponent()) }.controlSize(.small)
                }
                Spacer(minLength: 0)
            }
            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            .padding(.horizontal, 18).padding(.vertical, 6)
            Divider()
        }
    }
}

/// A track of a rekordbox playlist whose file is out of reach, with what rekordbox knows about it.
struct DJRekordboxMissingRow: View {
    let track: DJRekordboxBook.Track
    let reach: DJRekordboxReach
    let columns: DJColumns
    let query: String
    @AppStorage(KeyNotation.key) private var notation = KeyNotation.camelot

    private var title: String { track.title ?? URL(fileURLWithPath: track.path).deletingPathExtension().lastPathComponent }
    private var key: String? { track.key.map { notation.text($0) } }
    private var reason: Text {
        switch reach {
        case .disk(let name): return Text("Disk \(name) is not connected")
        case .closed: return Text("Folder not added yet")
        case .gone: return Text("File not found")
        case .ready: return Text(verbatim: "")
        }
    }

    var body: some View {
        if query.isEmpty || [title, track.artist ?? "", track.bpm.map(String.init) ?? "", key ?? ""].contains(where: { $0.localizedCaseInsensitiveContains(query) }) {
            HStack(spacing: 12) {
                HStack(spacing: 9) {
                    Image(systemName: reach == .closed ? "lock" : "externaldrive.badge.xmark").frame(width: 20, height: 20)
                    Text(verbatim: title).lineLimit(1).layoutPriority(1)
                    reason.font(.system(size: 11)).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(verbatim: track.artist ?? "—").lineLimit(1).frame(width: DJColumns.artist, alignment: .leading)
                if columns.genre { Text(verbatim: "—").foregroundColor(.secondary).frame(width: DJColumns.style, alignment: .leading) }
                if columns.waveform { Color.clear.frame(width: 124, height: 20) }
                Text(verbatim: track.seconds.map { String(format: "%d:%02d", Int($0) / 60, Int($0) % 60) } ?? "—").monospacedDigit().frame(width: DJColumns.time, alignment: .trailing)
                Text(verbatim: track.bpm.map(String.init) ?? "—").frame(width: DJColumns.bpm, alignment: .trailing)
                Text(verbatim: key ?? "—").lineLimit(1).frame(width: DJColumns.key, alignment: .trailing)
            }
            .font(.system(size: 12)).foregroundStyle(.secondary).opacity(0.75)
            .padding(.horizontal, 18).frame(height: DJBrowserTrackRow.height)
            .overlay(alignment: .bottom) { Divider().opacity(0.45) }
            .help(Text(verbatim: track.path))
            .accessibilityElement(children: .combine)
        }
    }
}
