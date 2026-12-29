import Combine
import AppKit
import SwiftUI

/// Lives with the browser. Closing the popover during a long copy must not start another one.
@MainActor
final class DJDestinationExport: ObservableObject {
    nonisolated deinit {}
    @Published private(set) var running = false
    @Published private(set) var problem: String?
    @Published private(set) var receipt: DJExportReply?
    @Published private(set) var showNotice = false
    @Published private(set) var step = DJExportReply.Step(phase: "prepare")
    private(set) var started = Date()
    private(set) var playlistNames = ""
    @Published private(set) var item: DJSetExport.Item?
    private(set) var destination = "local"

    func dismissNotice() {
        if !running { showNotice = false }
    }

    // Reset the picker independently. The window keeps the result until dismissed.
    func clear() {
        if !running { item = nil }
    }

    func reading(_ done: Int, of total: Int) {
        step = .init(phase: "markers", current: done, total: total)
    }

    private(set) var jobID = ""

    func start(_ item: DJSetExport.Item, destination: String, compatible: Bool, lists: [[String: Any]], session: DJBrowserSession,
               prepare: (@MainActor (DJDestinationExport) async throws -> [[String: Any]])? = nil) {
        guard !running else { return }
        problem = nil
        receipt = nil
        playlistNames = lists.compactMap { $0["name"] as? String }.joined(separator: ", ")
        self.item = item
        self.destination = destination
        jobID = UUID().uuidString
        started = Date()
        step = .init(phase: "prepare")
        running = true
        showNotice = true
        Task {
            defer {
                running = false
                if NSApp?.isActive == false { NSApp.requestUserAttention(.informationalRequest) }
            }
            do {
                let payload = try await prepare?(self) ?? lists
                let answer = try await DJSetAgent.exportDestination(["destination": destination, "lists": payload, "compatible": compatible]) { [weak self] update in
                    self?.step = update
                }
                guard answer.saved == true else {
                    problem = String(localized: "Export not verified. Check the destination before retrying.")
                    return
                }
                receipt = answer
                if destination == "local" { session.rekordbox.refresh() }
            } catch let issue as DJSetAgent.Problem {
                problem = issue.message
            } catch { problem = error.localizedDescription }
        }
    }
}

extension DJExportReply.Step {
    var title: String {
        switch phase {
        case "markers": String(localized: "Preparing cues")
        case "confirm": String(localized: "Waiting for confirmation…")
        case "wav": String(localized: "Converting to WAV")
        case "rehearse": String(localized: "Checking the collection")
        case "library": String(localized: "Adding to rekordbox")
        case "analyze": String(localized: "Analyzing audio")
        case "export": String(localized: "Preparing track data")
        case "copy": String(localized: "Copying tracks")
        case "database": String(localized: "Updating DJ libraries")
        case "verify": String(localized: "Verifying export")
        case "backup": String(localized: "Saving backup")
        case "publish": String(localized: "Saving to destination")
        default: String(localized: "Preparing export")
        }
    }
}

struct DJActivityMeter: View {
    let done, total: Int
    var body: some View {
        HStack(spacing: 8) {
            if total > 0 {
                let fraction = Double(min(total, max(0, done))) / Double(total)
                GeometryReader { space in
                    Capsule().fill(.primary.opacity(0.13))
                        .overlay(alignment: .leading) {
                            Capsule().fill(Color.accentColor).frame(width: space.size.width * fraction)
                        }
                }
                .frame(height: 5)
                .animation(.easeOut(duration: 0.18), value: fraction)
                .accessibilityHidden(true)
                Text(verbatim: "\(done)/\(total)").monospacedDigit().fixedSize()
            } else {
                ProgressView()
            }
        }
        .progressViewStyle(.linear).controlSize(.small)
    }
}

/// The popover and the player use the same information as the library footer.
struct DJExportNotice: View {
    @ObservedObject var job: DJDestinationExport

    var body: some View {
        if job.showNotice {
            HStack(alignment: .top, spacing: 10) {
                if job.running {
                    Image(systemName: "square.and.arrow.up").foregroundStyle(Color.accentColor)
                } else if job.receipt != nil {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                } else {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                VStack(alignment: .leading, spacing: 5) {
                    if job.running {
                        HStack {
                            Text(verbatim: job.step.title).font(.headline)
                            Spacer()
                            Text(job.started, style: .timer).monospacedDigit().fixedSize()
                        }
                    } else if job.receipt != nil {
                        Text("Export verified").font(.headline)
                    } else {
                        Text("Export not completed").font(.headline)
                    }
                    Text(verbatim: job.playlistNames).lineLimit(2).help(job.playlistNames)
                    if job.running {
                        DJActivityMeter(done: job.step.current, total: job.step.total)
                        if job.destination.hasPrefix("usb") {
                            Text("Keep rekordbox closed and the drive connected.").foregroundStyle(.secondary)
                        } else {
                            Text("Keep rekordbox closed until the export finishes.").foregroundStyle(.secondary)
                        }
                    } else if let result = job.receipt {
                        HStack {
                            Text(verbatim: result.destination ?? "").lineLimit(1).truncationMode(.middle)
                            Text("\(result.count ?? 0) tracks, \(result.cues ?? 0) cues").fixedSize()
                        }
                        if job.destination.hasPrefix("usb") {
                            Text("Eject in Finder before unplugging.").foregroundStyle(.secondary)
                        }
                    } else if let problem = job.problem {
                        Text(verbatim: problem).textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !job.running {
                    Button(action: job.dismissNotice) { Image(systemName: "xmark") }
                        .buttonStyle(.plain).help("Dismiss").accessibilityLabel("Dismiss")
                }
            }
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            .padding(14).frame(width: 360)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(.secondary.opacity(0.3)))
            .shadow(color: .black.opacity(0.2), radius: 10, y: 4)
        }
    }
}

struct DJSetExportView: View {
    let session: DJBrowserSession
    let store: TabStore
    @ObservedObject var library: DJLiveSetStore
    @ObservedObject var signals: DJSignalQueue
    let item: DJSetExport.Item

    var body: some View {
        let program = DJProgramChoice.shared.program
        if program == .rekordbox {
            DJDestinationPicker(session: session, store: store, library: library, signals: signals, item: item,
                                job: session.destinationExport)
        } else {
            DJProgramExportView(session: session, store: store, library: library, item: item, program: program)
        }
    }
}

private struct DJDestinationPicker: View {
    let session: DJBrowserSession
    let store: TabStore
    @ObservedObject var library: DJLiveSetStore
    @ObservedObject var signals: DJSignalQueue
    let item: DJSetExport.Item
    @ObservedObject var job: DJDestinationExport
    @State private var destination = "local"
    @State private var devices: [DJExportReply.Device] = []
    @State private var scanIssue: String?
    @State private var installed = true
    @State private var scan = 0
    @State private var name = ""
    @State private var compatible = true
    @State private var files = false
    @State private var scanning = true

    private var sources: [(String, [URL])] {
        switch item {
        case .set(let id):
            guard let set = library.sets.first(where: { $0.id == id }) else { return [] }
            return [(set.name, set.order)]
        case .list(let url): return [(session.listName(url), session.folders[url] ?? [])]
        case .group(let group):
            return session.playlists(in: group).map { (session.listName($0), session.folders[$0] ?? []) }
        }
    }

    private var selected: DJExportReply.Device? { devices.first { $0.id == destination } }
    private var local: Bool { destination == "local" }
    private var needsFAT: Bool {
        compatible && selected != nil && selected?.format?.uppercased().contains("FAT32") != true
    }
    private var blocked: Bool {
        sources.isEmpty || sources.contains { $0.1.isEmpty } ||
        (sources.count == 1 && name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) ||
        (!local && (!installed || needsFAT || (destination != "mac" && (selected?.can_export != true || scanning))))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if files {
                Button { files = false } label: { Label("Destinations", systemImage: "chevron.left") }.buttonStyle(.plain)
                DJExportFilesView(session: session, store: store, library: library, signals: signals, item: item)
            } else if job.running {
                Text(verbatim: job.step.title).font(.headline)
                DJActivityMeter(done: job.step.current, total: job.step.total)
                if job.destination.hasPrefix("usb") {
                    Text("Keep rekordbox closed and the drive connected.").foregroundStyle(.secondary)
                } else {
                    Text("Keep rekordbox closed until the export finishes.").foregroundStyle(.secondary)
                }
            } else if job.item == item, let result = job.receipt {
                Label("Export verified", systemImage: "checkmark.circle.fill").font(.headline).foregroundStyle(.green)
                Text(verbatim: result.destination ?? "")
                Text("\(result.count ?? 0) tracks, \(result.cues ?? 0) cues").foregroundStyle(.secondary)
                if job.destination == "local" {
                    Text("Open rekordbox to see the playlists. Analyze newly added tracks there.")
                } else {
                    Text("Device Library + OneLibrary").foregroundStyle(.secondary)
                    if let folder = result.folder, let music = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first {
                        Button("Show in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([music.appendingPathComponent("Mocawave/USB Exports").appendingPathComponent(folder)])
                        }
                    } else { Text("Eject in Finder before unplugging.") }
                }
                Button("Export again") { job.clear() }
            } else {
                selection
            }
        }
        .font(.system(size: 12))
        .fixedSize(horizontal: false, vertical: true)
        .padding(16).frame(width: 350, alignment: .leading)
        .solidPopover()
        .onAppear { name = sources.first?.0 ?? "" }
        .task(id: scan) { await refresh() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in scan += 1 }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in scan += 1 }
    }

    @ViewBuilder private var selection: some View {
        HStack {
            Text("Export to rekordbox").font(.headline)
            Spacer()
            Button { scan += 1 } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.plain).disabled(scanning).help("Refresh USB drives")
        }
        if sources.count == 1 {
            TextField("Playlist name", text: $name).onChange(of: name) { _ in job.clear() }
        }
        Text("\(Set(sources.flatMap { $0.1 }).count) tracks").foregroundStyle(.secondary)
        Picker("Destination", selection: $destination) {
            Label("Local · rekordbox", systemImage: "desktopcomputer").tag("local")
            ForEach(devices) { device in
                Label(device.name, systemImage: "externaldrive").tag(device.id)
            }
            if destination.hasPrefix("usb") && selected == nil {
                Text("Drive disconnected").tag(destination)
            }
            Label("USB folder on this Mac", systemImage: "folder").tag("mac")
        }
        .onChange(of: destination) { _ in job.clear() }
        if DJTimedSetExport.Cues.chosen == .none {
            Button("Cues off · Change settings") { TabStore.shared.openSettings(.rekordbox) }.buttonStyle(.link)
        } else {
            Text("Includes memory cues and hot cues from analysis.").foregroundStyle(.secondary)
        }
        if local {
            Text("Creates playlists and adds missing tracks to rekordbox. A backup is saved first. Existing cues stay unchanged.")
            if !scanning && devices.isEmpty && scanIssue == nil { Text("No USB drive connected").foregroundStyle(.secondary) }
        } else {
            Text("Device Library + OneLibrary").fontWeight(.medium)
            if let device = selected {
                Text("\(device.format ?? "USB") · \(ByteCountFormatter.string(fromByteCount: device.free ?? 0, countStyle: .file)) free")
                    .foregroundStyle(.secondary)
                if !device.can_export {
                    Text("Check write access, FAT32 or exFAT format, and the existing DJ library.").foregroundStyle(.orange)
                } else if device.existing == true {
                    Text("Adds new playlists without replacing existing ones. Backs up both indexes on this Mac.")
                        .foregroundStyle(.secondary)
                }
            }
            if !installed { Text("USB exporter unavailable. Run scripts/setup-rekordbox-usb.zsh.").foregroundStyle(.orange) }
            Toggle("XDJ-RR / CDJ-3000 · FAT32 + WAV", isOn: $compatible).toggleStyle(.checkbox)
            if needsFAT {
                Text("Choose a FAT32 drive for the XDJ-RR.").foregroundStyle(.orange)
            } else if compatible {
                Text("Stereo WAV copies at 44.1 kHz, 16-bit. About 10.6 MB per minute.").foregroundStyle(.secondary)
            } else {
                Text("Keeps original formats. Check your player’s audio support.").foregroundStyle(.secondary)
            }
        }
        if let issue = scanIssue { Text(issue).foregroundStyle(.orange) }
        if job.item == item, let issue = job.problem {
            Label(issue, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
        Divider()
        HStack {
            Text("Quit rekordbox first").foregroundStyle(.secondary)
            Spacer()
            Button("Export") { send() }.buttonStyle(.borderedProminent).disabled(blocked)
        }
        Button("Save XML and .m3u8 instead") { files = true }.buttonStyle(.link)
    }

    private func refresh() async {
        scanning = true
        do {
            let reply = try await DJSetAgent.exportDestination(["destination": "devices"])
            guard !Task.isCancelled else { return }
            devices = reply.devices ?? []
            installed = reply.exporter_installed == true
            scanIssue = nil
        } catch {
            guard !Task.isCancelled else { return }
            devices = []
            scanIssue = String(localized: "Could not scan USB drives. Check Moca and try again.")
        }
        scanning = false
    }

    private func send() {
        job.export(item, sources: sources, name: name, destination: destination, compatible: compatible,
                   session: session, store: store)
    }
}

extension DJDestinationExport {
    /// The app and chat share the same scheduled markers and the same device confirmation.
    func export(_ item: DJSetExport.Item, sources: [(String, [URL])], name: String, destination: String,
                compatible: Bool, session: DJBrowserSession, store: TabStore) {
        let lists = sources.map { (sources.count == 1 ? name : $0.0, $0.1) }
        let include = DJTimedSetExport.Cues.chosen
        let set: DJLiveSet?
        if case .set(let id) = item { set = session.sets.sets.first { $0.id == id } } else { set = nil }
        start(item, destination: destination, compatible: compatible, lists: lists.map { ["name": $0.0] }, session: session) { job in
            let urls = Array(Set(lists.flatMap { $0.1 }))
            job.reading(0, of: urls.count)
            let (bars, sources, durations) = try await DJSetExport.read(urls, session: session, store: store) { action in
                if case .reading(let done, let total) = action { job.reading(done, of: total) }
            }
            job.reading(0, of: 0)
            let metadata = session.queue.results
            let parts = Dictionary(uniqueKeysWithValues: urls.compactMap { url in
                session.signals.timeline(url, bars: bars).map { (url, $0) }
            })
            let schedule = set.map { DJSetSchedule($0, durations: durations, bars: bars) }
            return try lists.map { title, order in
                let entries = schedule?.entries ?? order.map { url in
                    DJTimedSet.Entry(url: url, start: 0, duration: durations[url] ?? 0, overlap: 0,
                                     cueIn: bars[url]?.time(0) ?? 0, sureIn: bars[url]?.sure ?? false)
                }
                let result = try DJTimedSetExport.prepare(entries: entries, metadata: metadata, cues: sources.mapValues(\.cues),
                    parts: parts, anchor: set?.anchor, impact: schedule?.landing ?? 0, include: include, timed: set != nil)
                let rows = result.tracks.map { track -> [String: Any] in
                    let info = metadata[track.url]
                    var row: [String: Any] = ["path": track.url.path, "title": track.title, "artist": track.artist]
                    row["duration"] = track.duration
                    row["key"] = info?.key
                    row["genre"] = session.signals.style(track.url, info)
                    row["bpm"] = info?.bpm
                    let offset = compatible && destination != "local" ? 0 : DJRekordboxClock.offset(track.url)
                    let points = track.deviceCues(offset: offset)
                    if !points.isEmpty { row["cues"] = points }
                    return row
                }
                return ["name": title, "tracks": rows]
            }
        }
    }
}
