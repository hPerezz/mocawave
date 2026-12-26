import SwiftUI

/// What could play here, instead of a track or right beside it, best first, with the reasons lit up. The best few come first and the rest
/// arrives as the list scrolls: only what is shown gets listened to, and the ranking runs off the main thread.
struct DJReplaceView: View {
    enum Way { case replace, before, after }

    @ObservedObject var session: DJBrowserSession
    @ObservedObject var grooves: DJGrooveQueue
    @ObservedObject var signals: DJSignalQueue
    /// Not observed here: it changes many times a second while a track plays.
    let player: AudioPlayerViewModel
    let set: DJLiveSet
    let track: URL
    let way: Way
    let durations: [URL: Double]
    let play: (URL) -> Void
    let pick: (URL) -> Void

    @State private var found: [URL] = []
    @State private var query = ""
    @State private var candidates: [URL] = []
    /// Every candidate, best first. nil until the first ranking.
    @State private var ranked: [DJMatch]?
    @State private var rankedAt = Date.distantPast
    @State private var limit = Self.page
    private static let page = 8

    /// What the ranking depends on. Results only grow, so counting them is enough to notice new ones.
    private struct Input: Equatable {
        let set: DJLiveSet, track: URL, found: Int, library: Int, read: Int, grooves: Int, labels: Int, heard: Int, bars: Int
    }

    private var input: Input {
        Input(set: set, track: track, found: found.count, library: session.allTracks.count, read: session.queue.results.count,
              grooves: grooves.results.count, labels: signals.labels.count, heard: signals.heard.count, bars: signals.bars.count)
    }

    private func name(_ url: URL) -> DJTrackName {
        let info = session.queue.results[url]
        return DJTrackName(url, title: info?.title, artist: info?.artist)
    }

    private func entry(_ url: URL?) -> DJMatch.Track? {
        guard let url, let info = session.queue.results[url] else { return nil }
        return .init(url: url, metadata: info, groove: grooves.results[url],
                     energy: signals.energy(url, info)?.tenths, style: signals.style(url, info), pair: signals.pair(url, info), stars: signals.opinion(url)?.stars)
    }

    private var neighbours: (previous: URL?, next: URL?) {
        guard let index = set.order.firstIndex(of: track) else { return (nil, nil) }
        let previous = index > 0 ? set.order[index - 1] : nil, next = index + 1 < set.order.count ? set.order[index + 1] : nil
        switch way {
        case .replace: return (previous, next)
        case .before: return (previous, track)
        case .after: return (track, next)
        }
    }

    /// The bench, the library and the folders this set came from, one copy of each song.
    private func gathered() -> [URL] {
        var names = Set(set.order.map { $0.deletingPathExtension().lastPathComponent.lowercased() })
        return ((set.bench ?? []) + session.allTracks + found).filter {
            !signals.avoids($0) && names.insert($0.deletingPathExtension().lastPathComponent.lowercased()).inserted
        }
    }

    private func rank() async {
        // Readings arrive one by one, so they are taken in together, at most this often.
        let wait = 0.8 + rankedAt.timeIntervalSinceNow
        if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
        guard !Task.isCancelled else { return }
        rankedAt = Date()
        candidates = gathered()
        guard let current = entry(track) else { return ranked = [] }
        let place = DJMatch.Place(current: way == .replace ? current : nil, previous: entry(neighbours.previous), next: entry(neighbours.next), mixes: signals.mixes)
        let entries = candidates.compactMap { entry($0) }
        let (set, track, way, durations, bars) = (set, track, way, durations, signals.bars)
        let result = await Task.detached(priority: .userInitiated) {
            DJMatch.rank(entries, for: place) { candidate in
                guard let length = candidate.metadata.duration else { return nil }
                var changed = set
                if way == .replace { changed.replace(track, with: candidate.url) } else { changed.insert(candidate.url, beside: track, after: way == .after) }
                let schedule = DJSetSchedule(changed, durations: durations.merging([candidate.url: length]) { first, _ in first }, bars: bars)
                return max(abs(schedule.anchorDrift), abs(schedule.endDrift))
            }
        }.value
        // Worth showing even when newer readings are already waiting for their turn.
        if ranked != result { ranked = result }
    }

    private var matches: [DJMatch] {
        let ranked = ranked ?? []
        return query.isEmpty ? ranked : ranked.filter { match in
            let name = name(match.url)
            return [name.title, name.artist ?? ""].contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    var body: some View {
        let matches = matches
        let shown = Array(matches.prefix(limit))
        let reading = candidates.filter { session.queue.results[$0] == nil && !session.queue.failed.contains($0) }.count
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline).lineLimit(1)
                    Text(context).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                TextField("Search", text: $query).textFieldStyle(.roundedBorder).frame(width: 150)
            }
            .padding(.horizontal, MocaSpace.l).padding(.vertical, MocaSpace.m)
            Divider()
            if let url = neighbours.previous { neighbour(url, "Plays before") }
            if shown.isEmpty {
                VStack(spacing: MocaSpace.s) {
                    if reading > 0 || ranked == nil { ProgressView() }
                    Text(ranked == nil ? "Finding the best matches…" : reading > 0 ? "Listening to \(reading) tracks…" : query.isEmpty ? "No other tracks yet. Add a folder to your library or to the bench." : "No track matches “\(query)”.")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GeometryReader { list in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(shown) { match in
                                row(match)
                                DJReplacePreview(player: player, waveforms: session.waveformQueue, url: match.url)
                                Divider().opacity(0.4)
                            }
                            if matches.count > limit { more(list.size.height, after: limit) }
                        }
                    }
                    .coordinateSpace(name: "matches")
                }
            }
            if let url = neighbours.next {
                Divider()
                neighbour(url, "Plays after")
            } else { Divider() }
            HStack(spacing: MocaSpace.s) {
                Image(systemName: "checkmark").font(.system(size: 9, weight: .bold))
                Text("fits the track before and the one after")
                Spacer()
                if reading > 0, !shown.isEmpty {
                    ProgressView().controlSize(.small)
                    Text("Listening to \(reading) more…")
                } else if matches.count > shown.count {
                    Text("Best \(shown.count) of \(matches.count). Scroll for more.").monospacedDigit()
                } else { Text(way == .replace ? "The replaced track goes to the bench" : "The other tracks keep their order") }
            }
            .font(.system(size: 12)).foregroundStyle(.secondary)
            .padding(.horizontal, MocaSpace.l).frame(height: 32)
        }
        .frame(width: 664, height: 400)
        .solidPopover()
        .task { await gather() }
        .task(id: input) { await rank() }
        .onChange(of: shown.map(\.url)) { listen($0) }
        .onChange(of: query) { _ in limit = Self.page }
    }

    /// The end of the list so far. A lazy stack builds it before it is on screen, so its place decides.
    private func more(_ height: CGFloat, after count: Int) -> some View {
        GeometryReader { box in
            let visible = box.frame(in: .named("matches")).minY < height
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                .onAppear { if visible { limit = count + Self.page } }
                .onChange(of: visible) { if $0 { limit = count + Self.page } }
        }
        .frame(height: 36).id(count)
    }

    private var title: LocalizedStringKey {
        let name = name(track).title
        switch way {
        case .replace: return "Replace \(name)"
        case .before: return "Add before \(name)"
        case .after: return "Add after \(name)"
        }
    }

    private var context: String {
        neighbours.previous == nil && neighbours.next == nil ? String(localized: "The only track in this set") : String(localized: "Best matches first")
    }

    /// A track already in the set, in the same columns as the matches so they compare at a glance.
    private func neighbour(_ url: URL, _ place: LocalizedStringKey) -> some View {
        VStack(spacing: 0) {
          columns(url, nil) {
            Text(place).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                .frame(width: Self.action, alignment: .trailing)
          }
          DJReplacePreview(player: player, waveforms: session.waveformQueue, url: url)
        }
        .background(Color.primary.opacity(0.06))
    }

    /// Room for the score and the button at the end of each row.
    private static let action: CGFloat = 116

    private func columns<End: View>(_ url: URL, _ match: DJMatch?, @ViewBuilder end: () -> End) -> some View {
        let name = name(url)
        let info = session.queue.results[url]
        let energy = signals.energy(url, info)?.tenths
        return HStack(spacing: MocaSpace.s) {
            DJReplacePlay(player: player, url: url, title: name.title, play: play)
            DJAlbumCover(url: url, size: 28)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(name.title).fontWeight(match == nil ? .semibold : .regular).lineLimit(1)
                    DJOpinionMark(url: url)
                    DJLinkMark(names: match == nil ? [] : [neighbours.previous, neighbours.next].compactMap { $0 }.filter { signals.mixes.linked($0, url) }.map(session.title))
                    DJQualityMark(url: url)
                }
                HStack(spacing: 4) {
                    Text(name.artist ?? "—").lineLimit(1)
                    if let length = info?.duration.map({ DJSetClock.length($0) }) {
                        Text("· \(length)").monospacedDigit().fixedSize()
                            .foregroundColor(match?.readings[.timing]?.fits == true ? MocaTheme.color(for: .perfect) : nil)
                    }
                }
                .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            chip(match, .key, info?.key.map { KeyNotation.current.text($0) } ?? "—", width: 48)
            chip(match, .tempo, info?.bpm.map(String.init) ?? "—", width: 50)
            chip(match, .energy, energy.map { "E\($0)" } ?? (match == nil ? "—" : "Energy"), cup: energy, width: 62)
            chip(match, .genre, signals.style(url, info) ?? (match == nil ? "—" : "Style"), width: 124)
            end()
        }
        .font(.system(size: 12))
        .padding(.horizontal, MocaSpace.l).frame(height: 40)
    }

    private func row(_ match: DJMatch) -> some View {
        columns(match.url, match) {
            HStack(spacing: MocaSpace.s) {
                Text("\(Int((match.score * 100).rounded()))%").monospacedDigit().fontWeight(.semibold)
                Button(way == .replace ? "Replace" : "Add") { pick(match.url) }.controlSize(.small)
            }
            .frame(width: Self.action, alignment: .trailing)
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { pick(match.url) }
        .help(DJMatch.Signal.allCases.compactMap { match.readings[$0]?.text }.filter { !$0.isEmpty }.joined(separator: "\n"))
    }

    /// Lit with a check when the signal fits; plain when it does not; dimmed when it is not known yet.
    /// Without a match it is a neighbour's own value, which has nothing to fit.
    private func chip(_ match: DJMatch?, _ signal: DJMatch.Signal, _ text: String, cup: Int? = nil, width: CGFloat) -> some View {
        let reading = match?.readings[signal]
        let fits = reading?.fits == true
        let color = MocaTheme.color(for: .perfect)
        return HStack(spacing: 3) {
            if fits { Image(systemName: "checkmark").font(.system(size: 8, weight: .bold)) }
            if let cup { EnergyCup(tenths: cup, height: 15) }
            Text(text).monospacedDigit().lineLimit(1)
        }
        .font(.system(size: 11, weight: fits ? .semibold : .regular))
        .foregroundStyle(fits ? color : match == nil ? Color.primary : Color.secondary)
        .opacity(match != nil && reading == nil ? 0.45 : 1)
        .frame(width: width, height: 22)
        .background(fits ? color.opacity(0.16) : Color.primary.opacity(0.05), in: Capsule())
        .help(match == nil ? text : reading?.text ?? "Not measured yet")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(signal.rawValue): \(match == nil ? text : reading?.text ?? "not measured")\(fits ? ", fits" : "")")
    }

    /// Looks beside the tracks already in the set: that is usually where the rest of the pack is.
    private func gather() async {
        let files = await DJSetCatalogue.nearby(set.order + (set.bench ?? []))
        guard !Task.isCancelled else { return }
        found = files
        session.queue.enqueue(files.filter { session.queue.results[$0] == nil })
    }

    /// Grooves and styles are measured from the audio, so only for what is on the list now.
    private func listen(_ shown: [URL]) {
        let near = [track, neighbours.previous, neighbours.next].compactMap { $0 }
        grooves.request((near + shown).compactMap { url in
            session.queue.results[url]?.bpm.map { (url: url, bpm: $0) }
        })
        signals.request((near + shown).filter { session.queue.results[$0] != nil }, shapes: false) { session.queue.results[$0]?.bpm }
    }
}

/// Play or pause for one row. On its own, so playback redraws only this.
struct DJReplacePlay: View {
    @ObservedObject var player: AudioPlayerViewModel
    let url: URL
    let title: String
    let play: (URL) -> Void

    var body: some View {
        let playing = player.isPlaying && player.loadedURL?.standardizedFileURL == url
        Button { playing ? player.pause() : play(url) } label: {
            Image(systemName: playing ? "pause.fill" : "play.fill").frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(playing ? "Pause" : "Listen to \(title)")
    }
}

/// What is being heard, right under its row: where it is, and a click to go anywhere in it.
private struct DJReplacePreview: View {
    @ObservedObject var player: AudioPlayerViewModel
    let waveforms: DJWaveformQueue
    let url: URL

    var body: some View {
        if player.loadedURL?.standardizedFileURL == url, player.duration > 0 {
            HStack(spacing: MocaSpace.s) {
                Text(DJSetClock.length(player.currentTime)).frame(width: 36, alignment: .trailing)
                GeometryReader { box in
                    DJWaveformThumbnail(queue: waveforms, url: url, progress: player.currentTime / player.duration, playhead: .accentColor)
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0).onEnded { drag in
                            player.seek(to: player.duration * min(max(drag.location.x / max(1, box.size.width), 0), 1))
                        })
                }
                .frame(height: 26)
                Text(DJSetClock.length(player.duration)).frame(width: 36, alignment: .leading)
            }
            .font(.system(size: 10)).monospacedDigit().foregroundStyle(.secondary)
            .padding(.horizontal, MocaSpace.l).padding(.bottom, 6)
            .help("Click to jump")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Playing, \(DJSetClock.length(player.currentTime)) of \(DJSetClock.length(player.duration))")
        }
    }
}
