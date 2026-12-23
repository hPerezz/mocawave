import SwiftUI

/// What could play here instead, best first, with the reasons lit up.
struct DJReplaceView: View {
    @ObservedObject var session: DJBrowserSession
    @ObservedObject var grooves: DJGrooveQueue
    @ObservedObject var signals: DJSignalQueue
    @ObservedObject var player: AudioPlayerViewModel
    let set: DJLiveSet
    let track: URL
    let durations: [URL: Double]
    let play: (URL) -> Void
    let replace: (URL) -> Void

    @State private var found: [URL] = []
    @State private var query = ""

    private func name(_ url: URL) -> DJTrackName {
        let info = session.queue.results[url]
        return DJTrackName(url, title: info?.title, artist: info?.artist)
    }

    private func entry(_ url: URL?) -> DJMatch.Track? {
        guard let url, let info = session.queue.results[url] else { return nil }
        return .init(url: url, metadata: info, groove: grooves.results[url],
                     energy: signals.energy(url, info)?.tenths, style: signals.style(url, info))
    }

    private var neighbours: (previous: URL?, next: URL?) {
        guard let index = set.order.firstIndex(of: track) else { return (nil, nil) }
        return (index > 0 ? set.order[index - 1] : nil, index + 1 < set.order.count ? set.order[index + 1] : nil)
    }

    /// The bench, the library and the folders this set came from, one copy of each song.
    private var candidates: [URL] {
        var names = Set(set.order.map { $0.deletingPathExtension().lastPathComponent.lowercased() })
        return ((set.bench ?? []) + session.allTracks + found).filter {
            names.insert($0.deletingPathExtension().lastPathComponent.lowercased()).inserted
        }
    }

    private func matches(_ candidates: [URL]) -> [DJMatch] {
        guard let current = entry(track) else { return [] }
        let place = DJMatch.Place(current: current, previous: entry(neighbours.previous), next: entry(neighbours.next))
        return DJMatch.rank(candidates.compactMap { entry($0) }, for: place) { candidate in
            guard let length = candidate.metadata.duration else { return nil }
            var changed = set
            changed.replace(track, with: candidate.url)
            let schedule = DJSetSchedule(changed, durations: durations.merging([candidate.url: length]) { first, _ in first }, bars: signals.bars)
            return max(abs(schedule.anchorDrift), abs(schedule.endDrift))
        }
    }

    var body: some View {
        let candidates = candidates
        let ranked = matches(candidates)
        let shown = query.isEmpty ? ranked : ranked.filter { match in
            [name(match.url).title, name(match.url).artist ?? ""].contains { $0.localizedCaseInsensitiveContains(query) }
        }
        let reading = candidates.filter { session.queue.results[$0] == nil && !session.queue.failed.contains($0) }.count
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Replace \(name(track).title)").font(.headline).lineLimit(1)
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
                    if reading > 0 { ProgressView() }
                    Text(reading > 0 ? "Listening to \(reading) tracks…" : query.isEmpty ? "No other tracks yet. Add a folder to your library or to the bench." : "No track matches “\(query)”.")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(shown) { match in
                            row(match)
                            preview(match.url)
                            Divider().opacity(0.4)
                        }
                    }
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
                } else { Text("The replaced track goes to the bench") }
            }
            .font(.system(size: 12)).foregroundStyle(.secondary)
            .padding(.horizontal, MocaSpace.l).frame(height: 32)
        }
        .frame(width: 664, height: 400)
        .solidPopover()
        .task { await gather() }
        .onAppear { listen(candidates) }
        .onChange(of: session.queue.results.count) { _ in listen(self.candidates) }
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
          preview(url)
        }
        .background(Color.primary.opacity(0.06))
    }

    /// Room for the score and the button at the end of each row.
    private static let action: CGFloat = 104

    private func columns<End: View>(_ url: URL, _ match: DJMatch?, @ViewBuilder end: () -> End) -> some View {
        let name = name(url)
        let info = session.queue.results[url]
        let energy = signals.energy(url, info)?.tenths
        let playing = player.isPlaying && player.loadedURL?.standardizedFileURL == url
        return HStack(spacing: MocaSpace.s) {
            Button { playing ? player.pause() : play(url) } label: {
                Image(systemName: playing ? "pause.fill" : "play.fill").frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel(playing ? "Pause" : "Listen to \(name.title)")
            DJAlbumCover(url: url, size: 28)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(name.title).fontWeight(match == nil ? .semibold : .regular).lineLimit(1)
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
            chip(match, .key, info?.key ?? "—", width: 48)
            chip(match, .tempo, info?.bpm.map(String.init) ?? "—", width: 50)
            chip(match, .energy, energy.map { "E\($0)" } ?? (match == nil ? "—" : "Energy"), cup: energy, width: 62)
            chip(match, .genre, signals.style(url, info) ?? (match == nil ? "—" : "Style"), width: 124)
            end()
        }
        .font(.system(size: 12))
        .padding(.horizontal, MocaSpace.l).frame(height: 40)
    }

    /// What is being heard, right under its row: where it is, and a click to go anywhere in it.
    @ViewBuilder private func preview(_ url: URL) -> some View {
        if player.loadedURL?.standardizedFileURL == url, player.duration > 0 {
            HStack(spacing: MocaSpace.s) {
                Text(DJSetClock.length(player.currentTime)).frame(width: 36, alignment: .trailing)
                GeometryReader { box in
                    DJWaveformThumbnail(queue: session.waveformQueue, url: url, progress: player.currentTime / player.duration, playhead: .accentColor)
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

    private func row(_ match: DJMatch) -> some View {
        columns(match.url, match) {
            HStack(spacing: MocaSpace.s) {
                Text("\(Int((match.score * 100).rounded()))%").monospacedDigit().fontWeight(.semibold)
                Button("Replace") { replace(match.url) }.controlSize(.small)
            }
            .frame(width: Self.action, alignment: .trailing)
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { replace(match.url) }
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
        listen(candidates)
    }

    private func listen(_ candidates: [URL]) {
        let near = [track, neighbours.previous, neighbours.next].compactMap { $0 }
        grooves.request((near + candidates).compactMap { url in
            session.queue.results[url]?.bpm.map { (url: url, bpm: $0) }
        })
        signals.request((near + candidates).filter { session.queue.results[$0] != nil }) { session.queue.results[$0]?.bpm }
    }
}
