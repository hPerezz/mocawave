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
    @Published private(set) var progress = DJExportProgress()
    private(set) var started = Date()
    private(set) var playlistNames = ""
    @Published private(set) var item: DJSetExport.Item?
    private(set) var destination = "local"
    /// Where it goes, as a person calls it.
    private(set) var place = "rekordbox"
    private(set) var listCount = 1
    /// The same export once more, with what was chosen.
    fileprivate(set) var again: (() -> Void)?
    /// The person said no in the confirmation. Nothing went wrong.
    var cancelled: Bool { problem?.localizedCaseInsensitiveContains("cancelled") == true }

    func dismissNotice() {
        if !running { showNotice = false }
    }

    // Reset the picker independently. The window keeps the result until dismissed.
    func clear() {
        if !running { item = nil }
    }

    func reading(_ done: Int, of total: Int) {
        advance(.init(phase: "markers", current: done, total: total))
    }

    private func advance(_ step: DJExportReply.Step) {
        self.step = step
        progress.take(step)
    }

    func finish(_ answer: DJExportReply) { receipt = answer }

    private(set) var jobID = ""
    private(set) var confidence = ""

    func start(_ item: DJSetExport.Item, destination: String, compatible: Bool, lists: [[String: Any]], place: String? = nil, session: DJBrowserSession,
               prepare: (@MainActor (DJDestinationExport) async throws -> [[String: Any]])? = nil) {
        guard !running else { return }
        problem = nil
        receipt = nil
        confidence = ""
        playlistNames = lists.compactMap { $0["name"] as? String }.joined(separator: ", ")
        listCount = lists.count
        self.place = place ?? (destination == "local" ? "rekordbox" : "USB")
        self.item = item
        self.destination = destination
        jobID = UUID().uuidString
        started = Date()
        step = .init(phase: "prepare")
        progress = .init(destination: destination, compatible: compatible)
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
                    self?.advance(update)
                }
                guard answer.saved == true else {
                    problem = String(localized: "Export not verified. Check the destination before retrying.")
                    return
                }
                finish(answer)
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
        case "confirm": String(localized: "Confirm in the window that opened")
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
    /// nil while there is no way to know.
    let fraction: Double?
    var count: String?
    @Environment(\.accessibilityReduceMotion) private var still

    init(done: Int, total: Int) {
        fraction = total > 0 ? Double(min(total, max(0, done))) / Double(total) : nil
        count = total > 0 ? "\(done)/\(total)" : nil
    }

    init(fraction: Double) { (self.fraction, count) = (fraction, nil) }

    var body: some View {
        HStack(spacing: 8) {
            if let fraction {
                GeometryReader { space in
                    Capsule().fill(.primary.opacity(0.13))
                        .overlay(alignment: .leading) {
                            Capsule().fill(Color.accentColor).frame(width: max(5, space.size.width * fraction))
                        }
                }
                .frame(height: 5)
                .animation(still ? nil : .easeOut(duration: 0.25), value: fraction)
                .accessibilityElement().accessibilityLabel("Progress").accessibilityValue(Text(verbatim: "\(Int(fraction * 100))%"))
                if let count { Text(verbatim: count).monospacedDigit().fixedSize() }
            } else {
                ProgressView()
            }
        }
        .progressViewStyle(.linear).controlSize(.small)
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

extension DJDestinationExport {
    /// The step, and which track of how many it is on.
    var doing: String { step.total > 0 ? "\(step.title) · " + String(localized: "\(min(step.current, step.total)) of \(step.total)") : step.title }
    var waits: Bool { running && step.phase == "confirm" }

    /// What there is now that was not there before, in one line.
    var outcome: String {
        let what = listCount == 1 ? "“\(playlistNames)”" : String(localized: "\(listCount) playlists")
        if destination == "mac" { return String(localized: "\(what) ready to copy to a USB drive") }
        return String(localized: "\(what) saved to \(destination == "local" ? "rekordbox" : receipt?.destination ?? place)")
    }
    var tally: String {
        let total = String(localized: "\(receipt?.count ?? 0) tracks, \(receipt?.cues ?? 0) cues")
        return confidence.isEmpty ? total : total + " · " + String(localized: "Prepared") + " " + confidence
    }
    /// What is left to do, which is not in this app.
    var next: String {
        destination == "local" ? String(localized: "New tracks still need to be analyzed in rekordbox.")
            : destination == "mac" ? String(localized: "Copy what is inside the folder to the drive.") : String(localized: "Eject in Finder before unplugging.")
    }

    /// The place the export went to, when it can be opened from here.
    var arrival: (title: LocalizedStringKey, open: () -> Void)? {
        guard receipt != nil else { return nil }
        if destination == "local" {
            guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.pioneerdj.rekordboxdj") else { return nil }
            return ("Open rekordbox", { NSWorkspace.shared.openApplication(at: app, configuration: .init()) })
        }
        let file: URL?
        if destination == "mac" {
            file = receipt?.folder.flatMap { folder in DJProgram.music?.appendingPathComponent("Mocawave/USB Exports").appendingPathComponent(folder) }
        } else {
            let name = receipt?.destination
            file = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeNameKey])?
                .first { name != nil && (try? $0.resourceValues(forKeys: [.volumeNameKey]).volumeName) == name }
        }
        return file.map { file in ("Show in Finder", { NSWorkspace.shared.activateFileViewerSelecting([file]) }) }
    }
}

/// The popover and the player use the same information as the library footer.
struct DJExportNotice: View {
    @ObservedObject var job: DJDestinationExport

    var body: some View {
        if job.showNotice {
            HStack(alignment: .top, spacing: 10) {
                DJExportMark(job: job)
                VStack(alignment: .leading, spacing: 5) {
                    if job.running {
                        Text(verbatim: job.doing).fontWeight(.semibold).monospacedDigit()
                        DJActivityMeter(fraction: job.progress.fraction)
                        Text("Keep rekordbox closed until the export finishes.").foregroundStyle(.secondary)
                    } else if job.receipt != nil {
                        Text(verbatim: job.outcome).fontWeight(.semibold).lineLimit(2)
                        Text(verbatim: "\(job.tally). \(job.next)").foregroundStyle(.secondary)
                    } else {
                        Text(job.cancelled ? "Export cancelled" : "Export not completed").fontWeight(.semibold)
                        if !job.cancelled, let problem = job.problem { Text(verbatim: problem).textSelection(.enabled) }
                    }
                    DJExportFollowUp(job: job)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !job.running {
                    Button(action: job.dismissNotice) { Image(systemName: "xmark").frame(width: 22, height: 22).contentShape(Rectangle()) }
                        .buttonStyle(.plain).tip("Dismiss").accessibilityLabel("Dismiss")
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

struct DJExportMark: View {
    @ObservedObject var job: DJDestinationExport

    var body: some View {
        Group {
            if job.waits { Image(systemName: "hand.point.up.left.fill").foregroundStyle(.orange) }
            else if job.running { Image(systemName: "square.and.arrow.up").foregroundStyle(Color.accentColor) }
            else if job.receipt != nil { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
            else if job.cancelled { Image(systemName: "xmark.circle").foregroundStyle(.secondary) }
            else { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
        }
        .accessibilityHidden(true)
    }
}

/// The one thing to do next: go to where it went, or try once more.
struct DJExportFollowUp: View {
    @ObservedObject var job: DJDestinationExport

    var body: some View {
        if let arrival = job.arrival {
            Button(arrival.title, action: arrival.open).buttonStyle(.bordered).controlSize(.small)
        } else if !job.running, job.problem != nil, let again = job.again {
            Button("Try again", action: again).buttonStyle(.bordered).controlSize(.small)
        }
    }
}

/// The heading every export has: what goes, and how much of it.
struct DJExportHeading: View {
    let title: LocalizedStringKey
    let tracks: Int
    var seconds: Double?
    /// Where it goes, when there is only one place.
    var program: DJProgram?

    var body: some View {
        HStack(spacing: 10) {
            if let program { MocaBrand(name: program.name, fallback: "", size: 32) }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 14, weight: .semibold))
                (Text("\(tracks) tracks") + Text(verbatim: seconds.map { " · " + DJSetClock.length($0) } ?? ""))
                    .monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The one button that sends, as wide as the panel. What is in the way is said right above it.
struct DJExportAction: View {
    let title: LocalizedStringKey
    var disabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) { Text(title).fontWeight(.medium).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity) }
            .buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction).disabled(disabled)
    }
}

struct DJDestinationPicker: View {
    let session: DJBrowserSession
    let store: TabStore
    @ObservedObject var library: DJLiveSetStore
    @ObservedObject var signals: DJSignalQueue
    let item: DJSetExport.Item
    @ObservedObject var job: DJDestinationExport
    @State var devices: [DJExportReply.Device] = []
    @State var destination = "local"
    /// Asks for the drives and for rekordbox again. Off only to draw the panel in a known state.
    var live = true
    @State var busy = false
    @State private var scanIssue = false
    @State private var installed = true
    @State private var scan = 0
    @State private var name = ""
    @State private var copies = true
    @State private var files = false
    @State private var asking = true
    @State private var originals: Int64?
    @AppStorage(DJTimedSetExport.Cues.key) private var cues = DJTimedSetExport.Cues.all
    @Environment(\.dismiss) private var dismiss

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
    private var scanning: Bool { live && asking }
    private var tracks: Set<URL> { Set(sources.flatMap { $0.1 }) }

    /// nil until every track has been read.
    private var seconds: Double? {
        let lengths = tracks.compactMap { session.queue.results[$0]?.duration }.filter { $0.isFinite && $0 > 0 }
        return !lengths.isEmpty && lengths.count == tracks.count ? lengths.reduce(0, +) : nil
    }

    private var selected: DJExportReply.Device? { devices.first { $0.id == destination } }
    private var local: Bool { destination == "local" }
    private var fat: Bool { selected == nil || selected?.format?.uppercased().contains("FAT32") == true }
    private var compatible: Bool { copies && fat }
    /// Stereo, 16 bits at 44.1 kHz.
    private var size: Int64? { compatible ? seconds.map { Int64($0 * 176_400) } : originals }

    /// Why it cannot go yet. The first one, so there is always one thing to do.
    private var obstacle: LocalizedStringKey? {
        if sources.count == 1, name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Give the playlist a name." }
        if sources.isEmpty || sources.contains(where: { $0.1.isEmpty }) { return sources.count > 1 ? "One of the playlists is empty." : "There is nothing to export here yet." }
        if !local, !installed { return "USB export is not set up on this Mac yet." }
        if destination.hasPrefix("usb"), selected == nil, !scanning { return "The drive was disconnected." }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if files {
                Button { files = false } label: { Label("Destinations", systemImage: "chevron.left") }.buttonStyle(.plain)
                DJExportFilesView(session: session, store: store, library: library, signals: signals, item: item)
            } else if job.running {
                HStack(spacing: 8) { DJExportMark(job: job); Text(verbatim: job.doing).fontWeight(.semibold).monospacedDigit() }
                DJActivityMeter(fraction: job.progress.fraction)
                Text("Keep rekordbox closed until the export finishes.").foregroundStyle(.secondary)
            } else {
                selection
            }
        }
        .font(.system(size: 12))
        .fixedSize(horizontal: false, vertical: true)
        .padding(16).frame(width: 340, alignment: .leading)
        .solidPopover()
        .onAppear {
            name = sources.first?.0 ?? ""
            look()
        }
        .task(id: scan) { if live { await refresh() } }
        .task { originals = await Self.weigh(tracks) }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in scan += 1 }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in scan += 1 }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in look() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in look() }
    }

    @ViewBuilder private var selection: some View {
        HStack(alignment: .top) {
            DJExportHeading(title: "Export", tracks: tracks.count, seconds: seconds)
            Spacer()
            more
        }
        if sources.count == 1 {
            TextField("Playlist name", text: $name).textFieldStyle(.roundedBorder).accessibilityLabel("Playlist name")
        }
        VStack(spacing: 4) {
            row("local", nil, "rekordbox", Text("This Mac"))
            ForEach(devices) { device in
                row(device.id, "externaldrive.fill", device.name,
                    device.can_export ? Text("\(ByteCountFormatter.string(fromByteCount: device.free ?? 0, countStyle: .file)) free") : Text("Cannot write to it"), usable: device.can_export)
                    .tip(device.can_export ? "Goes straight into the player" : "Check write access, FAT32 or exFAT format, and the existing DJ library.")
            }
            if destination == "mac" { row("mac", "folder.fill", String(localized: "USB folder"), Text("This Mac")) }
            if devices.isEmpty {
                HStack(spacing: 8) {
                    if scanning { ProgressView().controlSize(.mini).frame(width: 22) } else { Image(systemName: "externaldrive.badge.plus").frame(width: 22) }
                    Text(scanning ? "Looking for USB drives…" : scanIssue ? "Could not look for USB drives" : "Connect a USB drive to export to it")
                    Spacer(minLength: 0)
                    if scanIssue, !scanning { Button("Try again") { scan += 1 }.buttonStyle(.link) }
                }
                .foregroundStyle(.secondary).padding(.horizontal, 10).frame(minHeight: 30)
            }
        }
        VStack(alignment: .leading, spacing: 10) {
            option("Cues") {
                Picker("Cues", selection: $cues) {
                    Text("Mix and sections").tag(DJTimedSetExport.Cues.all)
                    Text("Only for the mix").tag(DJTimedSetExport.Cues.mix)
                    Text("None").tag(DJTimedSetExport.Cues.none)
                }
                .labelsHidden().fixedSize()
            }
            if !local {
                option("WAV copies") {
                    Toggle("WAV copies", isOn: Binding(get: { compatible }, set: { copies = $0 })).labelsHidden().toggleStyle(.switch).controlSize(.small).disabled(!fat)
                }
                .tip("The XDJ-RR needs WAV on a FAT32 drive. Without this, the files go as they are.")
            }
            if tight { warning(note) } else { Text(note).foregroundStyle(.secondary) }
        }
        if let obstacle {
            warning(obstacle)
        } else if busy {
            HStack {
                warning("Quit rekordbox to export")
                Spacer(minLength: 8)
                Button("Show rekordbox") { NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == "com.pioneerdj.rekordboxdj" }?.activate(options: []) }.controlSize(.small)
            }
        }
        DJExportAction(title: local ? "Export to rekordbox" : destination == "mac" ? "Export to a folder" : "Export to \(selected?.name ?? "USB")",
                       disabled: obstacle != nil || busy || selected?.can_export == false || destination.hasPrefix("usb") && scanning, action: send)
    }

    private var tight: Bool { if let size, let free = selected?.free { return size > free } else { return false } }

    private var note: LocalizedStringKey {
        if local { return "Backs up first. Your cues stay as they are." }
        let weight = size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        if tight { return "It may not fit: around \(weight ?? "") needed." }
        if !fat { return "The files go as they are\(weight.map { ", \($0)" } ?? ""). WAV copies need a FAT32 drive." }
        return compatible ? "Plays on the XDJ-RR too\(weight.map { String(localized: ", around \($0)") } ?? "")." : "The files go as they are\(weight.map { ", \($0)" } ?? "")."
    }

    private var more: some View {
        Menu {
            Button("USB folder on this Mac") { destination = "mac" }
            Button("XML and .m3u8 files") { files = true }
            Divider()
            Button("Look for USB drives again") { scan += 1 }
        } label: { Image(systemName: "ellipsis.circle").font(.system(size: 14)) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().tip("Other ways to export").accessibilityLabel("Other ways to export")
    }

    private func row(_ id: String, _ icon: String?, _ title: String, _ detail: Text, usable: Bool = true) -> some View {
        let on = destination == id
        return Button { destination = id } label: {
            HStack(spacing: 8) {
                Group {
                    if let icon { Image(systemName: icon).foregroundStyle(on ? Color.accentColor : .secondary) } else { MocaBrand(name: title, fallback: "", size: 22) }
                }
                .frame(width: 22).accessibilityHidden(true)
                Text(verbatim: title).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                detail.foregroundStyle(.secondary).fixedSize()
                Image(systemName: on ? "checkmark.circle.fill" : "circle").foregroundStyle(on ? Color.accentColor : .secondary.opacity(0.6)).accessibilityHidden(true)
            }
            .padding(.horizontal, 10).frame(height: 36).contentShape(Rectangle())
            .background(on ? Color.accentColor.opacity(0.14) : .primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(on ? Color.accentColor.opacity(0.55) : .clear))
        }
        .buttonStyle(.plain).disabled(!usable).opacity(usable ? 1 : 0.55)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func option<Control: View>(_ title: LocalizedStringKey, @ViewBuilder control: () -> Control) -> some View {
        HStack { Text(title); Spacer(minLength: 8); control() }.frame(minHeight: 22)
    }

    private func warning(_ text: LocalizedStringKey) -> some View {
        Label { Text(text) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
    }

    private func look() { if live { busy = DJProgram.rekordbox.isRunning } }

    nonisolated private static func weigh(_ files: Set<URL>) async -> Int64? {
        await Task.detached {
            let sizes = files.compactMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }
            return sizes.count == files.count ? sizes.reduce(0) { $0 + Int64($1) } : nil
        }.value
    }

    private func refresh() async {
        asking = true
        do {
            let reply = try await DJSetAgent.exportDestination(["destination": "devices"])
            guard !Task.isCancelled else { return }
            devices = reply.devices ?? []
            installed = reply.exporter_installed == true
            scanIssue = false
        } catch {
            guard !Task.isCancelled else { return }
            devices = []
            scanIssue = true
        }
        asking = false
    }

    /// The panel closes: from here on, the line above the list's total tells how it goes.
    private func send() {
        job.export(item, sources: sources, name: name, destination: destination, place: selected?.name, compatible: compatible,
                   session: session, store: store)
        dismiss()
    }
}

extension DJDestinationExport {
    /// The app and chat share the same scheduled markers and the same device confirmation.
    func export(_ item: DJSetExport.Item, sources: [(String, [URL])], name: String, destination: String, place: String? = nil,
                compatible: Bool, session: DJBrowserSession, store: TabStore) {
        guard !running else { return }
        again = { [weak self, weak session, weak store] in
            guard let self, let session, let store else { return }
            self.export(item, sources: sources, name: name, destination: destination, place: place, compatible: compatible, session: session, store: store)
        }
        let lists = sources.map { (sources.count == 1 ? name : $0.0, $0.1) }
        let include = DJTimedSetExport.Cues.chosen
        let set: DJLiveSet?
        if case .set(let id) = item { set = session.sets.sets.first { $0.id == id } } else { set = nil }
        start(item, destination: destination, compatible: compatible, lists: lists.map { ["name": $0.0] }, place: place, session: session) { job in
            let urls = Array(Set(lists.flatMap { $0.1 }))
            job.reading(0, of: urls.count)
            let (bars, sources, durations) = try await DJSetExport.read(urls, session: session, store: store) { action in
                if case .reading(let done, let total) = action { job.reading(done, of: total) }
            }
            job.reading(0, of: 0)
            if include == .all { _ = await session.signals.loudness(for: urls) }
            let metadata = session.queue.results
            let parts = Dictionary(uniqueKeysWithValues: urls.compactMap { url in
                session.signals.timeline(url, bars: bars).map { (url, $0) }
            })
            let schedule = set.map { DJSetSchedule($0, durations: durations, bars: bars) }
            var prepared: [URL: DJRekordboxXML.Track] = [:]
            let payload: [[String: Any]] = try lists.map { title, order in
                let entries = schedule?.entries ?? order.map { url in
                    DJTimedSet.Entry(url: url, start: 0, duration: durations[url] ?? 0, overlap: 0,
                                     cueIn: bars[url]?.time(0) ?? 0, sureIn: bars[url]?.sure ?? false)
                }
                let result = try DJTimedSetExport.prepare(entries: entries, metadata: metadata, cues: sources.mapValues(\.cues),
                    parts: parts, anchor: set?.anchor, impact: schedule?.landing ?? 0, include: include, timed: set != nil)
                let rows = result.tracks.map { track -> [String: Any] in
                    if prepared[track.url] == nil { prepared[track.url] = track }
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
            job.confidence = DJSetExport.confidence(in: Array(prepared.values))
            return payload
        }
    }
}
