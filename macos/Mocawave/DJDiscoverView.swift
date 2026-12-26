import AppKit
import SwiftUI

extension DJBrowserSession {
    /// Opens Discover from a track, a set or the whole library.
    func discoverFrom(_ start: DJDiscover.Start) {
        query = ""
        selection = nil
        discover.begin(start)
        source = .discover
    }

    /// What Discover needs to know of the music it starts from.
    func discoverFiles(_ start: DJDiscover.Start) -> [[String: String]] {
        let urls: [URL]
        switch start {
        case .library: urls = Array(allTracks.prefix(3000))
        case .set(let id): urls = sets.sets.first { $0.id == id }?.order ?? []
        case .track(let url): urls = [url]
        }
        return urls.map { url in
            let info = queue.results[url], name = DJTrackName(url, title: info?.title, artist: info?.artist)
            return ["path": url.path, "title": name.title, "artist": name.artist ?? ""]
        }
    }
}

/// New music, one line a track: listen, keep or pass. Where it was played opens with a click.
struct DJDiscoverView: View {
    @ObservedObject var session: DJBrowserSession
    @ObservedObject var discover: DJDiscover
    let player: AudioPlayerViewModel

    private var startName: String? {
        switch discover.start {
        case .library: return nil
        case .set(let id): return session.sets.sets.first { $0.id == id }?.name
        case .track(let url): return session.title(url)
        }
    }

    private var isTrack: Bool { if case .track = discover.start { return true } else { return false } }

    var body: some View {
        VStack(spacing: 0) {
            controls
            Divider()
            if let problem = discover.problem, !discover.visible.isEmpty {
                Label(problem.message, systemImage: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 18).padding(.vertical, 6)
            }
            if !discover.showsKept, isTrack, discover.known == 0, !discover.rows.isEmpty {
                Text("No set has this track yet, so this starts from its artist.").font(.system(size: 11)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 18).padding(.vertical, 6)
            }
            if discover.visible.isEmpty { empty } else { list }
        }
        .frame(maxHeight: .infinity)
        .onAppear { discover.appear() }
        .onDisappear { discover.hush() }
        // One thing plays at a time.
        .onReceive(player.$isPlaying) { if $0 { discover.hush() } }
        .task(id: discover.visible.map(\.id)) { await discover.browse() }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Picker("", selection: $discover.showsKept) {
                Text("New").tag(false)
                Text("Kept \(discover.kept.count)").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            if !discover.showsKept {
                if let startName {
                    HStack(spacing: 5) {
                        Text("Like “\(startName)”").lineLimit(1)
                        Button { discover.begin(.library) } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                            .buttonStyle(.plain).help("Start from your whole library").accessibilityLabel("Start from your whole library")
                    }
                    .padding(.horizontal, 9).frame(height: 22).background(Color.ink.opacity(0.09), in: Capsule())
                }
                if isTrack {
                    Picker("", selection: Binding(get: { discover.look }, set: { discover.turn(look: $0) })) {
                        Text("Same sets").tag(DJDiscover.Look.vibe)
                        Text("Played after").tag(DJDiscover.Look.after)
                        Text("Artists").tag(DJDiscover.Look.artists)
                    }
                    .labelsHidden().fixedSize()
                    .help("Same sets: played on the same nights. Played after: what DJs mixed right after it. Artists: one track from each artist.")
                }
                Toggle("Only new artists", isOn: Binding(get: { discover.newArtists }, set: { discover.turn(newArtists: $0) }))
                    .toggleStyle(.checkbox).fixedSize()
            }
            Spacer(minLength: 0)
            if discover.busy { ProgressView().controlSize(.small) }
        }
        .font(.system(size: 12)).controlSize(.small)
        .padding(.horizontal, 18).frame(height: 38)
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(discover.visible) { row in
                    DJDiscoverRow(discover: discover, row: row) { player.pause(); discover.play(row) }
                }
                if !discover.showsKept {
                    Text("From sets published by DJs. Keep only saves the name and the link: nothing is bought or downloaded.")
                        .font(.system(size: 11)).foregroundStyle(.secondary).padding(.vertical, 14)
                }
            }
        }
    }

    private var empty: some View {
        VStack(spacing: 10) {
            if discover.busy {
                Text("Looking through the sets…").foregroundStyle(.secondary)
            } else if let problem = discover.problem {
                Text(problem.message).multilineTextAlignment(.center)
                if ["signed_out", "not_ready", "not_listed"].contains(problem.code) {
                    Text("Discover compares the copy of your library in the cloud with what DJs play.").foregroundStyle(.secondary)
                    Button("Open Cloud Settings") { TabStore.shared.openSettings(.storage) }
                } else {
                    Button("Try Again") { discover.load() }
                }
            } else if discover.showsKept {
                Text("Nothing kept yet").font(.headline)
                Text("Tracks you keep wait here until they are in your library.").foregroundStyle(.secondary)
            } else {
                Text("Nothing new from here").font(.headline)
                Text("The sets do not have this music yet. Try another track, or your whole library.").foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 12)).padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct DJDiscoverRow: View {
    @ObservedObject var discover: DJDiscover
    let row: DJDiscover.Row
    let play: () -> Void

    private var there: DJSetAgent.Shop? { discover.shop[row.id] }
    private var isOpen: Bool { discover.opened == row.id }

    /// The strongest reason, in a few words. The rest opens with a click.
    private var why: String {
        guard let found = row.found else { return "" }
        // From one track, the neighbour is always that track: the set says more.
        if case .track = discover.start { return found.seen?.first?.name ?? "" }
        if found.beside > 0, let next = found.seen?.compactMap(\.next_to).first {
            return String(localized: "Next to \(next.range(of: " - ").map { String(next[$0.upperBound...]) } ?? next)")
        }
        return found.seen?.first?.name ?? ""
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                listen
                cover
                Text(row.title).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).help(row.title)
                Text(row.artist).foregroundStyle(.secondary).lineLimit(1).frame(width: 126, alignment: .leading)
                if let said = row.said { answered(said) } else {
                    if row.found != nil { Text(why).foregroundStyle(.secondary).lineLimit(1).frame(width: 140, alignment: .leading).help(why) }
                    Text(there?.seconds.map { DJSetClock.length(Double($0)) } ?? "—").monospacedDigit().foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
                    buttons
                }
            }
            .font(.system(size: 12))
            .padding(.horizontal, 18).frame(height: 30)
            .background(isOpen ? Color.primary.opacity(0.07) : .clear)
            .contentShape(Rectangle())
            .onTapGesture { withAnimation(MocaMotion.state) { discover.opened = isOpen ? nil : row.id } }
            .contextMenu {
                Button("Copy Artist and Title") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("\(row.artist) - \(row.title)", forType: .string)
                }
            }
            .accessibilityAction(named: isOpen ? "Hide details" : "Show details") { discover.opened = isOpen ? nil : row.id }
            if isOpen { details }
            Divider().opacity(0.4)
        }
    }

    @ViewBuilder private var listen: some View {
        if discover.fetching == row.id {
            ProgressView().controlSize(.mini).frame(width: 24, height: 24)
        } else {
            let playing = discover.playing == row.id, silent = there != nil && there?.preview == nil
            Button(action: play) {
                Image(systemName: playing ? "pause.fill" : "play.fill").frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(silent).opacity(silent ? 0.25 : 1)
            .help(silent ? "Apple Music has no preview of this track" : playing ? "Pause" : "Listen to 30 seconds")
            .accessibilityLabel(playing ? "Pause" : "Listen to \(row.title)")
        }
    }

    private var cover: some View {
        AsyncImage(url: there?.art.flatMap(URL.init(string:))) { $0.resizable().scaledToFill() } placeholder: {
            Color.secondary.opacity(0.14).overlay(Image(systemName: "opticaldisc").font(.system(size: 10)).foregroundStyle(.secondary))
        }
        .frame(width: 20, height: 20).clipShape(RoundedRectangle(cornerRadius: 3)).accessibilityHidden(true)
    }

    @ViewBuilder private var buttons: some View {
        if row.found != nil {
            icon("checkmark", "Keep") { discover.say(.keep, row) }
            icon("xmark", "Pass") { discover.say(.pass, row) }
        } else {
            icon("xmark", "Take out of Kept") { discover.say(.undo, row) }
        }
    }

    private func icon(_ name: String, _ label: LocalizedStringKey, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Image(systemName: name).font(.system(size: 11, weight: .semibold)).frame(width: 26, height: 24).contentShape(Rectangle()) }
            .buttonStyle(.plain).help(label).accessibilityLabel(label)
    }

    /// What was said, why if they want to tell, and the way back.
    private func answered(_ said: DJDiscover.Answer) -> some View {
        HStack(spacing: 10) {
            switch said {
            case .keep: Text("Kept").foregroundStyle(.secondary)
            case .have: Text("Already in your library").foregroundStyle(.secondary)
            case .later: Text("Back in a month").foregroundStyle(.secondary)
            default:
                Button("Not my style") { discover.say(.pass, row, why: "not my style"); discover.settle(row) }
                Button("Already have it") { discover.say(.have, row); discover.settle(row) }
                Button("Not now") { discover.say(.later, row); discover.settle(row) }
            }
            Button("Undo") { discover.say(.undo, row) }
        }
        .controlSize(.small).fixedSize()
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let found = row.found {
                ForEach(Array((found.seen ?? []).enumerated()), id: \.offset) { _, seen in
                    HStack(spacing: 6) {
                        Text([seen.name, seen.next_to.map { String(localized: "next to \($0)") }].compactMap { $0 }.joined(separator: " · ")).lineLimit(1)
                        link("Tracklist", seen.url)
                    }
                }
                Text(found.shows == 1 ? "Played in 1 show" : "Played in \(found.shows) shows").foregroundStyle(.secondary)
                if let have = found.have_version { Text("You have another version: \(have)").foregroundStyle(.secondary) }
            }
            HStack(spacing: 12) {
                if let there, there.state != "none" {
                    link("Apple Music", there.link)
                    if there.state == "other" { Text("Only another version there: \(there.title ?? "")").foregroundStyle(.secondary).lineLimit(1) }
                } else if there != nil {
                    Text("Not found on Apple Music").foregroundStyle(.secondary)
                } else { link("Apple Music", row.link) }
                link("Search on Beatport", beatport)
            }
            let credits = Set((row.found?.seen ?? []).compactMap(\.credit)).sorted()
            if !credits.isEmpty { Text(verbatim: credits.joined(separator: " · ")).foregroundStyle(.secondary) }
        }
        .font(.system(size: 11)).textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 80).padding(.trailing, 18).padding(.vertical, 8)
        .background(Color.primary.opacity(0.035))
    }

    private var beatport: String? {
        var search = URLComponents(string: "https://www.beatport.com/search")
        search?.queryItems = [URLQueryItem(name: "q", value: "\(row.artist) \(row.title)")]
        return search?.url?.absoluteString
    }

    @ViewBuilder private func link(_ title: LocalizedStringKey, _ address: String?) -> some View {
        if let address, let url = URL(string: address), ["https", "http"].contains(url.scheme) { Link(title, destination: url) }
    }
}
