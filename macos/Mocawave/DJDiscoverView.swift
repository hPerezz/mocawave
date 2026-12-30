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
        case .list(let list): return discover.inside(list).prefix(50).map { ["path": "", "title": $0.title, "artist": $0.artist] }
        }
        return names(urls)
    }

    private func names(_ urls: [URL]) -> [[String: String]] {
        urls.prefix(3000).map { url in
            let info = queue.results[url], name = DJTrackName(url, title: info?.title, artist: info?.artist)
            // What it sounds like and how much they like it say which tracks speak for a folder.
            return ["path": url.path, "title": name.title, "artist": name.artist ?? "", "genres": signals.tags(url, info).genres.prefix(3).joined(separator: ", "),
                    "stars": signals.opinion(url)?.stars.map(String.init) ?? ""]
        }
    }
}

extension DJBrowserSession {
    /// A list of the person's, from anywhere in the app.
    func openWishlist(_ list: String) {
        discover.open(list)
        guard source != .discover else { return }
        query = ""
        selection = nil
        source = .discover
        discover.refresh()
    }

    func discoverGenres(_ start: DJDiscover.Start) -> [String] {
        guard case .set(let id) = start, let set = sets.sets.first(where: { $0.id == id }) else { return [] }
        return style(of: set.order)
    }

    /// The genres that make up a set or playlist: up to three, each in a fifth of the tracks or more.
    private func style(of urls: [URL]) -> [String] {
        let known = urls.compactMap { signals.style($0, queue.results[$0]) }
        let counts = Dictionary(known.map { ($0, 1) }, uniquingKeysWith: +).filter { $0.value > 1 && $0.value * 5 >= known.count }
        return counts.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.prefix(3).map(\.key)
    }

    /// The same for Astra: up to 300 tracks, the ones with the clearest stars first, with what was heard in them and what the DJ wrote.
    func brief(_ urls: [URL], _ name: String) -> (name: String, tracks: [[String: String]]) {
        let clear = { (url: URL) in self.signals.opinion(url)?.stars.map { abs($0 - 3) + 1 } ?? 0 }
        let starred = urls.filter { clear($0) > 0 }.sorted { clear($0) > clear($1) }.prefix(150), chosen = Set(starred)
        let rest = urls.filter { !chosen.contains($0) }, step = max(1, rest.count / (300 - starred.count))
        let some = starred + stride(from: 0, to: rest.count, by: step).prefix(300 - starred.count).map { rest[$0] }
        return (name, zip(some, names(Array(some))).map { url, told in
            var told = told
            if let heard = signals.heard[url] { told["sound"] = heard.traits.joined(separator: ", ") + ". " + heard.about }
            told["comment"] = signals.opinion(url)?.comment
            told["bpm"] = queue.results[url]?.bpm.map(String.init)
            return told
        })
    }

    func discoverBrief(_ start: DJDiscover.Start) -> (name: String, tracks: [[String: String]]) {
        switch start {
        case .library: return brief(allTracks, "")
        case .set(let id): return brief(sets.sets.first { $0.id == id }?.order ?? [], listName(.liveSet(id)))
        case .track(let url): return brief([url], "")
        case .list(let list): return (list ?? "Wishlist", discoverFiles(start))
        }
    }

    private func listName(_ place: Source) -> String {
        switch place {
        case .folder(let url): return url.lastPathComponent
        case .liveSet(let id): return sets.sets.first { $0.id == id }?.name ?? ""
        case .smart(let id): return signals.book.folders.first { $0.id == id }?.name ?? ""
        case .tag(let tag): return tag
        case .group(let name): return name
        case .rekordbox(let id): return rekordbox.playlist(id)?.name ?? ""
        default: return ""
        }
    }

    func suggested(_ place: Source) -> DJDiscover {
        if let there = suggestions[place] { return there }
        let new = DJDiscover(shown: 10, follows: false)
        suggestions[place] = new
        return new
    }

    func suggest(_ discover: DJDiscover, for urls: [URL]) {
        let name = listName(source)
        discover.brief = { [weak self] _ in self?.brief(urls, name) ?? ("", []) }
        discover.files = { [weak self] _ in self?.names(urls) ?? [] }
        discover.genres = { [weak self] _ in self?.style(of: urls) ?? [] }
        discover.load()
    }
}

/// The end of a set or playlist: music the person does not have, from its tracks, its genres and what they like.
/// Nothing is searched before they ask.
struct DJSuggested: View {
    let session: DJBrowserSession
    @ObservedObject var discover: DJDiscover
    let urls: [URL]
    let isSet: Bool
    let player: AudioPlayerViewModel
    @State private var width: CGFloat = 0

    /// Tracks came in or left since the list was made. The order does not matter.
    private var changed: Bool { discover.basis.map { Set($0) != Set(urls.map(\.path)) } ?? false }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles").frame(width: 12)
                Text("Suggested").fontWeight(.semibold)
                status.foregroundColor(.secondary).lineLimit(1)
                Spacer(minLength: 0)
                buttons.controlSize(.small).fixedSize()
            }
            .foregroundStyle(MocaTheme.suggested)
            .font(.system(size: 12)).padding(.horizontal, 18).frame(height: 34)
            .background(MocaTheme.suggested.opacity(0.07))
            .overlay(alignment: .leading) { MocaTheme.suggested.opacity(0.5).frame(width: 2) }
            if discover.busy, discover.visible.isEmpty { DJRowsSkeleton(rows: 5, height: DJDiscoverRow.height) }
            ForEach(discover.visible) { row in
                DJDiscoverRow(discover: discover, row: row, width: width, open: session.openWishlist) { player.pause(); discover.play(row, from: $0) }
            }
            if discover.rows.count > discover.visible.count {
                Button("Show More") { discover.more() }.controlSize(.small).padding(.vertical, 10)
            }
        }
        .background(GeometryReader { room in Color.clear.onAppear { width = room.size.width }.onChange(of: room.size.width) { width = $0 } })
        .padding(.top, 6)
        .task(id: discover.visible.map(\.id)) { await discover.browse() }
    }

    @ViewBuilder private var status: some View {
        if discover.busy {
            Text("Looking through the sets…")
        } else if let problem = discover.problem {
            Text(problem.message).tip(problem.message)
        } else if discover.basis == nil {
            Text(isSet ? "Tracks from outside your library that fit this set" : "Tracks from outside your library that fit this playlist")
        } else if let step = discover.step {
            DJAstraStep(step: step)
        } else if let idea = discover.idea {
            Text(verbatim: idea).tip(idea)
        } else if let stopped = discover.stopped {
            Text(stopped.message).tip(stopped.message)
        } else if discover.rows.isEmpty {
            Text("Nothing new from here")
        } else {
            Text("You do not have these. The heart saves them in Discover.")
        }
    }

    @ViewBuilder private var buttons: some View {
        if discover.busy {
            ProgressView()
        } else {
            if ["signed_out", "not_ready", "not_listed"].contains(discover.problem?.code) {
                Button("Open Cloud Settings") { TabStore.shared.openSettings(.storage) }
            }
            if discover.basis == nil || discover.problem != nil || changed {
                Button(discover.basis == nil ? "Generate" : discover.problem != nil ? "Try Again" : "Generate Again") { session.suggest(discover, for: urls) }
                    .disabled(urls.isEmpty)
            }
            if discover.step != nil { ProgressView() }
            else if discover.directs, discover.basis != nil, !changed { DJAstraButton(discover: discover) }
            if discover.basis != nil {
                Button { discover.clear() } label: { Image(systemName: "xmark").frame(width: 20, height: 20).contentShape(Rectangle()) }
                    .buttonStyle(.plain).foregroundColor(.secondary).tip("Close the suggestions").accessibilityLabel("Close the suggestions")
            }
        }
    }
}

/// New music, one line a track: listen, favorite or pass. Where it was played opens with a click.
struct DJDiscoverView: View {
    @ObservedObject var session: DJBrowserSession
    @ObservedObject var discover: DJDiscover
    let player: AudioPlayerViewModel
    /// A track of the library still sounds: its player is not on this screen.
    @State private var sounding = false

    private var startName: String? {
        switch discover.start {
        case .library: return nil
        case .set(let id): return session.sets.sets.first { $0.id == id }?.name
        case .track(let url): return session.title(url)
        case .list(let list): return list ?? "Wishlist"
        }
    }

    private var isTrack: Bool { if case .track = discover.start { return true } else { return false } }

    var body: some View {
        VStack(spacing: 0) {
            controls
            if discover.versions && !discover.showsKept { versionSearch }
            Divider()
            if let problem = discover.problem, !discover.visible.isEmpty {
                Label(problem.message, systemImage: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 18).padding(.vertical, 6)
            }
            if !discover.showsKept, !discover.versions, isTrack, discover.known == 0, !discover.rows.isEmpty {
                Text("No set has this track yet, so this starts from its artist.").font(.system(size: 11)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 18).padding(.vertical, 6)
            }
            if !discover.showsKept, let line = astra {
                line.font(.system(size: 12)).foregroundStyle(MocaTheme.suggested).lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 18).padding(.vertical, 7)
                    .background(MocaTheme.suggested.opacity(0.07))
            }
            if !discover.visible.isEmpty { list.transition(.opacity) }
            else if discover.busy || (!discover.versions && discover.untouched) || (discover.versions && !discover.showsKept && discover.step != nil) { DJRowsSkeleton(height: DJDiscoverRow.height).transition(.opacity) }
            else { empty }
        }
        .frame(maxHeight: .infinity)
        .animation(MocaMotion.state, value: discover.visible.isEmpty)
        .onAppear { discover.appear() }
        // Back from the chat, where favorites are saved too.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in discover.refresh() }
        .onDisappear { discover.hush() }
        // One thing plays at a time.
        .onReceive(player.$isPlaying) { sounding = $0; if $0 { discover.hush() } }
        .task(id: discover.visible.map(\.id)) { await discover.browse() }
    }

    /// What Astra is doing, understood, or could not do.
    private var astra: AnyView? {
        if let step = discover.step { return AnyView(DJAstraStep(step: step)) }
        if let stopped = discover.stopped { return AnyView(Text(stopped.message)) }
        return discover.idea.map { AnyView(Text(verbatim: $0)) }
    }

    private enum Section { case new, versions, wishlist }

    private var section: Binding<Section> {
        Binding(get: { discover.showsKept ? .wishlist : discover.versions ? .versions : .new }, set: { choice in
            switch choice {
            case .wishlist: discover.showsKept = true; discover.refresh()
            case .versions: discover.showVersions()
            case .new:
                discover.showsKept = false
                if discover.versions { discover.load() }
            }
        })
    }

    private var versionSearch: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TextField("Original artist", text: $discover.artist)
                TextField("Track title", text: $discover.title)
                if discover.directs { TextField("Style (optional)", text: $discover.style) }
                if discover.step != nil {
                    Button("Stop") { discover.stop() }
                } else {
                    Button("Find versions") { discover.findVersions(web: false) }.disabled(!discover.canSearch)
                    if discover.directs {
                        Button { discover.findVersions(web: true) } label: { Label("Include web", systemImage: "sparkles") }
                            .disabled(!discover.canSearch).tip("Astra searches the web on your ChatGPT plan.")
                    }
                }
            }
            .textFieldStyle(.roundedBorder)
            .onSubmit { discover.findVersions(web: discover.directs && !discover.style.isEmpty) }
            HStack(spacing: 8) {
                Text("Search public tracks only.").foregroundStyle(.secondary)
                Spacer()
                if discover.canSearch {
                    Text("Also search").foregroundStyle(.secondary)
                    ForEach(DJStore.all(artist: discover.artist, title: discover.title + " remix", apple: nil, missing: true)
                        .filter { ["SoundCloud", "Bandcamp"].contains($0.name) }, id: \.name) { DJStoreButton(store: $0, named: true).fixedSize() }
                }
            }.font(.system(size: 11))
        }
        .padding(.horizontal, 18).padding(.bottom, 10)
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Picker("", selection: section) {
                Text("New").tag(Section.new)
                Text("Versions").tag(Section.versions)
                Text("Wishlist \(discover.inside(nil).count)").tag(Section.wishlist)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            if discover.showsKept {
                lists
            } else if !discover.versions {
                if let startName {
                    HStack(spacing: 5) {
                        Text("Like “\(startName)”").lineLimit(1)
                        Button { discover.begin(.library) } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                            .buttonStyle(.plain).tip("Start from your whole library").accessibilityLabel("Start from your whole library")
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
                    .tip("Same sets: played on the same nights. Played after: what DJs mixed right after it. Artists: one track from each artist.")
                }
                Toggle("Only new artists", isOn: Binding(get: { discover.newArtists }, set: { discover.turn(newArtists: $0) }))
                    .toggleStyle(.checkbox).fixedSize()
                if discover.directs { DJAstraButton(discover: discover).disabled(discover.busy) }
            }
            Spacer(minLength: 0)
            if discover.busy || discover.growing, !discover.visible.isEmpty { ProgressView().controlSize(.small).tip("Looking through the sets…") }
            if sounding, let url = player.loadedURL {
                Button { player.pause() } label: { Label(session.title(url), systemImage: "pause.fill").lineLimit(1).frame(maxWidth: 200, alignment: .trailing).contentShape(Rectangle()) }
                    .buttonStyle(.plain).foregroundStyle(.secondary).tip("Pause")
            }
        }
        .font(.system(size: 12)).controlSize(.small)
        .padding(.horizontal, 18).frame(height: 38)
    }

    /// The Wishlist and the lists the person made, side by side.
    @ViewBuilder private var lists: some View {
        if !discover.lists.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    tab("All", nil)
                    ForEach(discover.lists, id: \.self) { tab(verbatim: $0, $0) }
                }
            }
        }
        if !discover.visible.isEmpty {
            Menu {
                Button("Find Music Like This List") { discover.begin(.list(discover.list)) }
                if let list = discover.list { edits(list) }
            } label: { Image(systemName: "ellipsis.circle").accessibilityLabel("List options") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().tip("List options")
        }
    }

    @ViewBuilder private func edits(_ list: String) -> some View {
        Divider()
        Button("Rename “\(list)”…") { if let name = DJListName.ask(rename: list) { discover.rename(list, to: name) } }
        Button("Undo “\(list)”") { discover.rename(list, to: nil) }.tip("Its tracks stay in the Wishlist")
    }

    private func tab(_ title: LocalizedStringKey = "", verbatim: String? = nil, _ list: String?) -> some View {
        let on = discover.list == list
        return Button { discover.list = list } label: {
            HStack(spacing: 5) {
                if let verbatim { Text(verbatim: verbatim) } else { Text(title) }
                Text("\(discover.inside(list).count)").monospacedDigit().foregroundStyle(.secondary)
            }
            .lineLimit(1).padding(.horizontal, 9).frame(height: 22)
            .background(Color.ink.opacity(on ? 0.18 : 0.06), in: Capsule()).contentShape(Capsule())
        }
        .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
        .contextMenu { if let list { edits(list) } }
    }

    private var list: some View {
        GeometryReader { room in rows(room.size.width) }
    }

    private func rows(_ width: CGFloat) -> some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(discover.visible) { row in
                    DJDiscoverRow(discover: discover, row: row, width: width, open: session.openWishlist) { player.pause(); discover.play(row, from: $0) }
                        .onAppear { discover.reach(row) }
                }
                if !discover.showsKept {
                    Text("From sets published by DJs and, with Astra, from the web. The heart only saves the name and the link: nothing is bought or downloaded.")
                        .font(.system(size: 11)).foregroundStyle(.secondary).padding(.vertical, 14)
                }
            }
            .animation(MocaMotion.pop, value: discover.arrived)
        }
    }

    private var empty: some View {
        VStack(spacing: 10) {
            if let problem = discover.problem {
                Text(problem.message).multilineTextAlignment(.center)
                if ["signed_out", "not_ready", "not_listed"].contains(problem.code) {
                    Text("Discover compares the copy of your library in the cloud with what DJs play.").foregroundStyle(.secondary)
                    Button("Open Cloud Settings") { TabStore.shared.openSettings(.storage) }
                } else {
                    Button("Try Again") { discover.load() }
                }
            } else if discover.showsKept {
                Text("Your wishlist is empty").font(.headline)
                Text("Click the heart on a track to find it in the stores later. It leaves this list when it is in your library.").multilineTextAlignment(.center).foregroundStyle(.secondary)
            } else {
                if discover.versions {
                    Text(discover.searched ? "No new versions found" : "Find remixes, edits and reworks").font(.headline)
                    Text("Check the DJ sets and Apple Music, or explore producer uploads. Saved versions stay in Wishlist.").foregroundStyle(.secondary)
                } else {
                Text("Nothing new from here").font(.headline)
                Text("The sets do not have this music yet. Try another track, or your whole library.").foregroundStyle(.secondary)
                }
            }
        }
        .font(.system(size: 12)).padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Asks Astra for music, or stops it.
private struct DJAstraButton: View {
    @ObservedObject var discover: DJDiscover

    var body: some View {
        if discover.step != nil {
            Button("Stop") { discover.stop() }.controlSize(.small).fixedSize()
        } else {
            Button { discover.ask() } label: { Label(discover.idea == nil ? "Search with Astra" : "More with Astra", systemImage: "sparkles") }
                .controlSize(.small).fixedSize()
                .tip("Astra reads this music, searches the sets and the web, and says why each track fits. About a minute and a half, on your ChatGPT plan.")
        }
    }
}

/// One line on what Astra is doing.
private struct DJAstraStep: View {
    let step: DJSetAgent.Step

    var body: some View {
        switch step.step {
        case "read": Text("Astra is reading this music…")
        case "alike": Text("Astra is looking for artists like these…")
        case "web":
            if let words = step.words, !words.isEmpty { Text("Astra is searching the web: \(words)") } else { Text("Astra is reading a page…") }
        case "check": Text("Astra is checking that the tracks exist…")
        default: Text("Astra is looking through the sets…")
        }
    }
}

struct DJDiscoverRow: View {
    static let height: CGFloat = 34
    /// From this width on, the genre has its column.
    static let roomy: CGFloat = 820
    @ObservedObject var discover: DJDiscover
    let row: DJDiscover.Row
    /// Of the whole row.
    let width: CGFloat
    private var roomy: Bool { width >= Self.roomy }
    /// A reason of Astra is a sentence: with room to spare, it is read without opening the row.
    private var reason: CGFloat { width >= 1_000 ? 320 : 140 }
    /// Goes to a list.
    let open: (String) -> Void
    /// From a part of the preview, from 0 to 1.
    let play: (Double) -> Void

    private var there: DJSetAgent.Shop? { discover.shop[row.id] }
    private var isOpen: Bool { discover.opened == row.id }

    /// The strongest reason, in a few words. The rest opens with a click.
    private var why: String {
        guard let found = row.found else { return "" }
        if let why = found.why { return why }
        if let host = DJStore.web(found.page)?.host, found.shows == 0 { return host }
        if let like = found.like { return String(localized: "Similar to \(like)") }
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
                cover(24)
                name.frame(maxWidth: .infinity, alignment: .leading)
                if waveAt == .artist { wave(126) } else { Text(row.artist).foregroundStyle(.secondary).lineLimit(1).frame(width: 126, alignment: .leading) }
                if roomy { if waveAt == .genre { wave(96) } else { Text(genres.first ?? "").foregroundStyle(.secondary).lineLimit(1).frame(width: 96, alignment: .leading).tip(genres.joined(separator: " · ")) } }
                if let said = row.said, said != .keep { answered(said) } else {
                    if row.found == nil { HStack(spacing: 0) { ForEach(stores, id: \.name) { DJStoreButton(store: $0) } } } else if waveAt == .why { wave(reason) } else { Text(why).foregroundStyle(row.found?.why == nil ? Color.secondary : MocaTheme.suggested).lineLimit(1).frame(width: reason, alignment: .leading).tip(why) }
                    Text(verbatim: there?.released ?? "—").monospacedDigit().foregroundStyle(.secondary).frame(width: 34, alignment: .trailing).tip("Year of this release, which can be a reissue")
                    Text(there?.seconds.map { DJSetClock.length(Double($0)) } ?? "—").monospacedDigit().foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
                    buttons
                }
            }
            .font(.system(size: 12))
            .padding(.horizontal, 18).frame(height: Self.height)
            .background(isOpen ? Color.primary.opacity(0.07) : .clear)
            .contentShape(Rectangle())
            .onTapGesture { withAnimation(MocaMotion.state) { discover.opened = isOpen ? nil : row.id } }
            .contextMenu {
                Button("Copy Artist and Title") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("\(row.artist) - \(row.title)", forType: .string)
                }
                Menu("Lists") { choices }
            }
            .accessibilityAction(named: isOpen ? "Hide details" : "Show details") { discover.opened = isOpen ? nil : row.id }
            if isOpen { details }
            Divider().opacity(0.4)
        }
    }

    /// Of who made it, which is known before the shop answers. The shop's own, often just "Dance", only when nobody knows more.
    private var genres: [String] { there?.genres ?? row.found?.genres ?? there?.genre.map { [$0] } ?? [] }

    private enum Place { case artist, genre, why }

    /// The wave of what plays is in the details. With them closed, it takes the place of what is missed least. The stores stay.
    private var waveAt: Place? {
        guard discover.playing == row.id, !isOpen else { return nil }
        return row.found != nil ? .why : roomy ? .genre : .artist
    }

    private func wave(_ width: CGFloat) -> some View {
        DJPreviewWave(clock: discover.clock, bars: discover.wave(of: row)).jumps(discover.jump).frame(width: width, height: 20)
    }

    @ViewBuilder private var listen: some View {
        if discover.fetching == row.id {
            ProgressView().controlSize(.mini).frame(width: 24, height: 24)
        } else {
            let playing = discover.playing == row.id, silent = there != nil && there?.preview == nil
            Button { withAnimation(MocaMotion.state) { play(0) } } label: {
                Image(systemName: playing ? "pause.fill" : "play.fill").frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(silent).opacity(silent ? 0.25 : 1)
            .tip(silent ? "Apple Music has no preview of this track" : playing ? "Pause" : "Listen to 30 seconds")
            .accessibilityLabel(playing ? "Pause" : "Listen to \(row.title)")
        }
    }

    private func cover(_ side: CGFloat) -> some View {
        AsyncImage(url: there?.art.flatMap { URL(string: side > 30 ? $0.replacingOccurrences(of: "100x100bb", with: "200x200bb") : $0) }) { $0.resizable().scaledToFill() } placeholder: {
            Color.secondary.opacity(0.14).overlay(Image(systemName: "opticaldisc").font(.system(size: side / 2)).foregroundStyle(.secondary))
        }
        .frame(width: side, height: side).clipShape(RoundedRectangle(cornerRadius: side > 30 ? 5 : 3)).accessibilityHidden(true)
    }

    private var loved: Bool { row.found == nil || row.said == .keep }

    /// The title comes before the lists: with less room, fewer of them show.
    @ViewBuilder private var name: some View {
        if !loved { title(0) } else if #available(macOS 13.0, *) {
            ViewThatFits(in: .horizontal) { title(3); title(2); title(1) }
        } else { title(1) }
    }

    private func title(_ most: Int) -> some View {
        HStack(spacing: 6) {
            Text(row.title).lineLimit(1).tip(row.title)
            if loved { inLists(most) }
        }
    }

    /// The lists it is in: a click opens one. The plus puts it in another.
    @ViewBuilder private func inLists(_ most: Int) -> some View {
        let mine = discover.lists(of: row)
        if row.have { Image(systemName: "checkmark.circle.fill").font(.system(size: 10)).foregroundStyle(.secondary).tip("Already in your library").accessibilityLabel("Already in your library") }
        ForEach(mine.prefix(most), id: \.self) { name in
            Button { open(name) } label: {
                Text(verbatim: name).font(.system(size: 10, weight: .medium)).lineLimit(1).truncationMode(.tail)
                    .padding(.horizontal, 6).frame(height: 16).foregroundStyle(MocaTheme.suggested)
                    .background(MocaTheme.suggested.opacity(0.14), in: Capsule()).contentShape(Capsule())
            }
            .buttonStyle(.plain).tip("Open “\(name)”").accessibilityLabel("Open “\(name)”").layoutPriority(1)
        }
        if mine.count > most { Text(verbatim: "+\(mine.count - most)").font(.system(size: 10)).foregroundStyle(.secondary).fixedSize().tip(mine.dropFirst(most).joined(separator: ", ")) }
        Menu { choices } label: { Image(systemName: "plus").font(.system(size: 9, weight: .semibold)).accessibilityLabel("Put in a list") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().opacity(0.6).tip("Put in a list")
    }

    @ViewBuilder private var choices: some View {
        let mine = discover.lists(of: row)
        ForEach(discover.lists, id: \.self) { name in
            Toggle(isOn: Binding(get: { mine.contains(name) }, set: { discover.put(row, in: name, $0) })) { Text(verbatim: name) }
        }
        if !discover.lists.isEmpty { Divider() }
        Button("New List…") { if let name = DJListName.ask() { discover.put(row, in: name) } }
    }

    @ViewBuilder private var buttons: some View {
        icon(loved ? "heart.fill" : "heart", loved ? "Take out of the wishlist" : "Add to the wishlist", loved ? .pink : .primary) { discover.say(loved ? .undo : .keep, row) }
        if row.found != nil { icon("xmark", "Pass") { discover.say(.pass, row) } }
    }

    private func icon(_ name: String, _ label: LocalizedStringKey, _ color: Color = .primary, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Image(systemName: name).font(.system(size: 12, weight: .semibold)).foregroundStyle(color).frame(width: 26, height: 24).contentShape(Rectangle()) }
            .buttonStyle(.plain).tip(label).accessibilityLabel(label)
    }

    /// What was said, why if they want to tell, and the way back.
    private func answered(_ said: DJDiscover.Answer) -> some View {
        HStack(spacing: 10) {
            switch said {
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

    // MARK: Details

    /// The track every one of these sets put beside it, when it is the same one.
    private var neighbour: String? {
        let near = (row.found?.seen ?? []).map(\.next_to)
        guard let first = near.first, near.allSatisfy({ $0 == first }) else { return nil }
        return first
    }

    private var details: some View {
        HStack(alignment: .top, spacing: 12) {
            cover(50)
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 16) {
                    Group { if let found = row.found { sets(found) } else { shops } }.frame(maxWidth: .infinity, alignment: .leading)
                    if there?.preview != nil || discover.fetching == row.id { bigWave.frame(minWidth: 140, maxWidth: row.found == nil ? 220 : 340).frame(height: 50) }
                }
                if row.found != nil { shops }
                let credits = Set((row.found?.seen ?? []).compactMap(\.credit)).sorted()
                if !credits.isEmpty { Text(verbatim: credits.joined(separator: " · ")).font(.system(size: 10)).foregroundStyle(.tertiary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 11))
        .padding(.horizontal, 18).padding(.top, 8).padding(.bottom, 12)
        .background(Color.primary.opacity(0.035))
        .task(id: there?.preview) { there?.preview.map(discover.draw) }
    }

    /// The whole preview. A click plays from there.
    @ViewBuilder private var bigWave: some View {
        if discover.playing == row.id {
            DJPreviewWave(clock: discover.clock, bars: discover.wave(of: row)).jumps(discover.jump)
        } else {
            DJWaveDrawing(bars: discover.wave(of: row)).jumps(play)
        }
    }

    private var shops: some View {
        VStack(alignment: .leading, spacing: 5) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 106, maximum: 106), spacing: 6)], alignment: .leading, spacing: 6) {
                ForEach(stores, id: \.name) { DJStoreButton(store: $0, named: true) }
            }
            if let url = DJStore.web(row.link), let host = url.host {
                Link("Open source on \(host)", destination: url).tip(url.absoluteString)
            }
            if there?.state == "other" { Text("Apple Music has only another version: \(there?.title ?? "")").foregroundStyle(.secondary).lineLimit(1) }
        }
    }

    /// Where it was played. Each line opens the list of that set.
    private func sets(_ found: DJSetAgent.Fresh) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if let why = found.why {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Image(systemName: "sparkles").font(.system(size: 9)).accessibilityLabel("Chosen by Astra")
                    Text(verbatim: why).fontWeight(.semibold).fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(MocaTheme.suggested)
            }
            if let page = DJStore.web(found.page), let site = page.host {
                Link(destination: page) {
                    HStack(spacing: 4) {
                        Text("Read on \(site.replacingOccurrences(of: "www.", with: ""))").lineLimit(1)
                        Image(systemName: "arrow.up.right").font(.system(size: 8, weight: .semibold)).foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).tip(page.absoluteString)
            }
            if let like = found.like { Text("Similar to \(like)").fontWeight(.semibold).lineLimit(1) }
            if found.shows > 0 { HStack(spacing: 5) {
                Text(found.shows == 1 ? "Played in 1 show" : "Played in \(found.shows) shows").fontWeight(.semibold)
                if let neighbour { Text("next to \(neighbour)").foregroundStyle(.secondary).lineLimit(1) }
            } }
            ForEach(Array((found.seen ?? []).enumerated()), id: \.offset) { _, seen in
                HStack(spacing: 6) {
                    if let url = DJStore.web(seen.url) {
                        Link(destination: url) {
                            HStack(spacing: 4) {
                                Text(seen.name ?? "").lineLimit(1)
                                Image(systemName: "arrow.up.right").font(.system(size: 8, weight: .semibold)).foregroundStyle(.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).tip("Open the tracklist")
                    } else { Text(seen.name ?? "").lineLimit(1) }
                    if neighbour == nil, let next = seen.next_to { Text("next to \(next)").foregroundStyle(.secondary).lineLimit(1) }
                }
            }
            if let have = found.have_version { Text("You have another version: \(have)").foregroundStyle(.secondary).lineLimit(1) }
        }
    }

    private var stores: [DJStore] {
        let source = DJStore.web(row.link ?? row.found?.page)
        return DJStore.all(artist: row.artist, title: row.title, apple: there?.link, missing: there?.state == "none" || there?.state == "other").map { store in
            guard let source, let host = source.host?.lowercased() else { return store }
            if (store.name == "SoundCloud" && (host == "soundcloud.com" || host.hasSuffix(".soundcloud.com")))
                || (store.name == "Bandcamp" && host.hasSuffix(".bandcamp.com"))
                || (store.name == "Apple Music" && host == "music.apple.com") {
                return DJStore(name: store.name, url: source)
            }
            return store
        }
    }
}

private struct DJPreviewWave: View {
    @ObservedObject var clock: DJPreviewClock
    let bars: DJWaveformBars?

    var body: some View { DJWaveDrawing(bars: bars, progress: clock.progress, playhead: .accentColor) }
}

/// Asks for the name of a list. nil when they give up or the name cannot be used.
@MainActor enum DJListName {
    static func ask(rename old: String? = nil) -> String? {
        let alert = NSAlert(), field = NSTextField(frame: NSRect(x: 0, y: 0, width: 230, height: 24))
        alert.messageText = old == nil ? String(localized: "New list") : String(localized: "Rename list")
        field.stringValue = old ?? ""
        field.placeholderString = String(localized: "Afro, 2026, remix ideas…")
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: old == nil ? String(localized: "Create") : String(localized: "Rename"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        return alert.runModal() == .alertFirstButtonReturn ? DJDiscover.clean(field.stringValue) : nil
    }
}

/// A place to get or hear a track. Apple gives the track itself; the others open their search.
struct DJStore {
    let name: String
    let url: URL?

    static func all(artist: String, title: String, apple: String?, missing: Bool) -> [DJStore] {
        func search(_ address: String, _ field: String) -> URL? {
            var parts = URLComponents(string: address)
            parts?.queryItems = [URLQueryItem(name: field, value: "\(artist) \(title)")]
            // A plus sign in a name would be read as a space.
            let safe = parts?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            parts?.percentEncodedQuery = safe
            return parts?.url
        }
        return [DJStore(name: "Beatport", url: search("https://www.beatport.com/search", "q")),
                DJStore(name: "Apple Music", url: missing ? nil : web(apple) ?? search("https://music.apple.com/search", "term")),
                DJStore(name: "Bandcamp", url: search("https://bandcamp.com/search", "q")),
                DJStore(name: "SoundCloud", url: search("https://soundcloud.com/search/sounds", "q")),
                DJStore(name: "Deezer", url: URL(string: "https://www.deezer.com/search")?.appendingPathComponent("\(artist) \(title)".replacingOccurrences(of: "/", with: " ")))]
    }

    static func web(_ address: String?) -> URL? {
        address.flatMap(URL.init(string:)).flatMap { ["https", "http"].contains($0.scheme ?? "") ? $0 : nil }
    }
}

/// The mark of a store, alone or with its name.
private struct DJStoreButton: View {
    let store: DJStore
    var named = false
    @State private var hovered = false

    var body: some View {
        Button { store.url.map { _ = NSWorkspace.shared.open($0) } } label: {
            HStack(spacing: 6) {
                MocaBrand(name: store.name, fallback: "cart", size: 14)
                if named { Text(verbatim: store.name).font(.system(size: 11, weight: .medium)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading) }
            }
            .padding(.horizontal, named ? 8 : 5).frame(height: 24)
            .background(Color.ink.opacity(hovered ? 0.14 : named ? 0.07 : 0), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(store.url == nil).opacity(store.url == nil ? 0.35 : 1)
        .onHover { hovered = $0 && store.url != nil }
        .tip(store.url == nil ? "Not found on \(store.name)" : "Open on \(store.name)")
        .accessibilityLabel(store.name)
    }
}
