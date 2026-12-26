import SwiftUI

/// Back from the player with a track the set does not have: where it fits best, one click away from being there.
struct DJSetOffer: View {
    @ObservedObject var session: DJBrowserSession
    @ObservedObject var library: DJLiveSetStore
    @ObservedObject var vm: AudioPlayerViewModel
    /// The set on screen, if there is one.
    let current: UUID?
    let newSet: (URL) -> Void

    @State private var spots: [UUID: [DJSetPlace]] = [:]
    @State private var placed: Placed?

    /// What a click did, to say it and take it back.
    private struct Placed { let set: DJLiveSet; let spot: DJSetPlace }

    private struct Input: Equatable {
        let track: URL?
        let sets: [DJLiveSet]
        let info: DJTrackMetadata?
        let energy: Int?
        let failed: Bool
        /// Tracks of the sets already read: their places get better as they arrive.
        let known: Int
        /// Beats read so far: they move the minute a little.
        let bars: Int
    }

    private var track: URL? { vm.loadedURL.map { session.shown($0.standardizedFileURL) } }

    private func holds(_ set: DJLiveSet, _ track: URL) -> Bool { set.order.contains { session.shown($0) == track } }

    private var input: Input {
        let results = session.queue.results, info = track.flatMap { results[$0] }
        return Input(track: track, sets: library.sets, info: info, energy: track.flatMap { session.signals.energy($0, info)?.tenths },
                     failed: track.map(session.queue.failed.contains) ?? false,
                     known: Set(library.sets.flatMap(\.order)).filter { results[$0] != nil }.count, bars: session.signals.bars.count)
    }

    /// Sets that could take it, the one where it fits best first and empty ones last.
    private var others: [DJLiveSet] {
        library.current.filter { set in set.id != current && spots[set.id]?.isEmpty == false && track.map { !holds(set, $0) } == true }
            .sorted { a, b in
                if a.order.isEmpty != b.order.isEmpty { return b.order.isEmpty }
                return spots[a.id]![0].cost < spots[b.id]![0].cost
            }
    }

    var body: some View {
        let shown = library.sets.first { $0.id == current }
        Group {
            if let placed, placed.set.id == current {
                bar { done(placed) }
            } else if let track, shown.map({ !holds($0, track) }) ?? !library.sets.contains(where: { holds($0, track) }) {
                bar { offer(track, set: shown) }
            }
        }
        .task(id: input) { await look() }
        .onDisappear { if session.preview?.track == track { session.preview = nil } }
    }

    private func bar<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                content()
                Button { session.dismissOffer() } label: {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).frame(width: 24, height: 28).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(.secondary).help("Dismiss").accessibilityLabel("Dismiss")
            }
            .padding(.leading, 18).padding(.trailing, 12).padding(.vertical, 9)
            .background(Color.primary.opacity(0.045))
            Divider()
        }
    }

    // MARK: Offer

    @ViewBuilder
    private func offer(_ track: URL, set shown: DJLiveSet?) -> some View {
        let target = shown ?? others.first
        // Every set has a place for it, so none yet means still looking.
        let looking = !library.sets.isEmpty && target.flatMap { spots[$0.id]?.first } == nil
        if looking || (session.queue.results[track] == nil && !session.queue.failed.contains(track)) {
            ProgressView().controlSize(.small)
            Text("Reading this track to find its best place…").font(.system(size: 12.5)).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 0)
        } else {
            if let target, let spot = spots[target.id]?.first {
                Image(systemName: spot.fit.icon).font(.system(size: 10)).foregroundStyle(spot.fit.color).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Best place: \(spot.moment.name), \(time(spot, target))").font(.system(size: 12.5, weight: .semibold)).monospacedDigit().lineLimit(1)
                    HStack(spacing: 5) {
                        if let word = word(spot) { Text(word).layoutPriority(1); Text(verbatim: "·") }
                        Text(around(spot)).truncationMode(.middle)
                    }
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                .help(spot.fit.reason)
                Spacer(minLength: 8)
                let showing = session.preview?.set == target.id && session.preview?.track == track
                Button { showing ? session.preview = nil : show(track, in: target, at: spot) } label: {
                    Text(showing ? "Hide Place" : "Show Place")
                        .font(.system(size: 12, weight: .medium)).lineLimit(1).fixedSize()
                        .padding(.horizontal, 12).frame(height: 28)
                        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.22))).contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("Goes to that point of the set and shows the track between its neighbours. Nothing changes yet.")
                Button { add(track, to: target, at: spot) } label: {
                    Text(shown == nil ? String(localized: "Add to \(target.name)") : String(localized: "Add to This Set"))
                        .font(.system(size: 12, weight: .semibold)).foregroundColor(.white).lineLimit(1)
                        .padding(.horizontal, 12).frame(height: 28).background(Color.accentColor, in: Capsule()).contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("Puts the track there. You can undo it and drag it anywhere.")
            } else {
                Text("Start a set with this track").font(.system(size: 12.5, weight: .semibold))
                Spacer(minLength: 8)
            }
            choices(track, set: shown, after: target)
        }
    }

    private func choices(_ track: URL, set shown: DJLiveSet?, after target: DJLiveSet?) -> some View {
        Menu {
            if let target, let more = spots[target.id]?.dropFirst(), !more.isEmpty {
                Section(target.name) {
                    ForEach(Array(more.enumerated()), id: \.offset) { _, spot in
                        Button(line(spot, target)) { add(track, to: target, at: spot) }
                    }
                }
            }
            let rest = others.filter { $0.id != target?.id }
            if !rest.isEmpty {
                Section("Other sets") {
                    ForEach(rest) { set in
                        Button("\(set.name): \(line(spots[set.id]![0], set))") { add(track, to: set, at: spots[set.id]![0]) }
                    }
                }
            }
            Section { Button("New Set with This Track") { newSet(track) } }
        } label: { Text("Other Place or Set") }
            .menuStyle(.borderlessButton).fixedSize().font(.system(size: 12))
    }

    private func done(_ placed: Placed) -> some View {
        Group {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 13)).foregroundStyle(.green).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Added to \(placed.spot.moment.name), \(time(placed.spot, placed.set))").font(.system(size: 12.5, weight: .semibold)).monospacedDigit().lineLimit(1)
                Text(around(placed.spot)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            // Once something else changed, undo belongs to that.
            if library.sets.first(where: { $0.id == placed.set.id }) == placed.set {
                Button("Undo") { library.undo(placed.set.id); self.placed = nil }
            }
        }
    }

    // MARK: Words

    private func time(_ spot: DJSetPlace, _ set: DJLiveSet) -> String { DJSetClock.text(spot.start, start: set.startsAt) }

    private func word(_ spot: DJSetPlace) -> String? {
        spot.fit.light == .unknown ? nil : NSLocalizedString(spot.fit.light.word, comment: "")
    }

    private func line(_ spot: DJSetPlace, _ set: DJLiveSet) -> String {
        ["\(spot.moment.name), \(time(spot, set))", word(spot)].compactMap { $0 }.joined(separator: " · ")
    }

    private func around(_ spot: DJSetPlace) -> String {
        func title(_ url: URL) -> String {
            let info = session.queue.results[url]
            return DJTrackName(url, title: info?.title, artist: info?.artist).title
        }
        switch (spot.previous.map(title), spot.next.map(title)) {
        case let (previous?, next?): return String(localized: "between \(previous) and \(next)")
        case let (previous?, nil): return String(localized: "after \(previous), closing the set")
        case let (nil, next?): return String(localized: "before \(next), opening the set")
        case (nil, nil): return String(localized: "first track of the set")
        }
    }

    // MARK: Work

    private func look() async {
        let input = input
        guard let track = input.track, input.info != nil || input.failed else { return }
        // Tracks arrive many at a time while the library is read.
        try? await Task.sleep(nanoseconds: 120_000_000)
        guard !Task.isCancelled else { return }
        let metadata = session.queue.results, bars = session.signals.bars, sets = library.sets
        session.queue.enqueue(Set(sets.flatMap(\.order)).filter { metadata[$0] == nil && !session.queue.failed.contains($0) })
        var durations = metadata.compactMapValues { $0.duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } }
        if durations[track] == nil, vm.duration.isFinite, vm.duration > 0 { durations[track] = vm.duration }
        var energies: [URL: Int] = [:]
        for url in Set(sets.flatMap(\.order) + [track]) { energies[url] = session.signals.energy(url, metadata[url])?.tenths }
        let (lengths, levels) = (durations, energies)
        let rubs = session.signals.rubs(Set(sets.flatMap(\.order) + [track]).map { $0 }, metadata)
        let found = await Task.detached(priority: .userInitiated) {
            Dictionary(uniqueKeysWithValues: sets.map {
                ($0.id, DJSetPlace.best(track, in: $0, durations: lengths, metadata: metadata, energies: levels, bars: bars, rubs: rubs))
            })
        }.value
        guard !Task.isCancelled else { return }
        spots = found
        // The set changed under the preview: it moves to what is the best place now.
        if let shown = session.preview, shown.track == track {
            let place = found[shown.set]?.first
            if place != shown.place { session.preview = place.map { .init(set: shown.set, track: track, place: $0) } }
        }
    }

    private func show(_ track: URL, in set: DJLiveSet, at place: DJSetPlace) {
        if current != set.id { session.source = .liveSet(set.id) }
        session.preview = .init(set: set.id, track: track, place: place)
        session.revealsPreview = true
    }

    private func add(_ track: URL, to set: DJLiveSet, at spot: DJSetPlace) {
        if let original = vm.loadedURL { session.keep(original) }
        let durations = session.queue.results.compactMapValues(\.duration)
        let added = library.edit(set.id) {
            // An old draft gets its moments here, with ids of its own.
            if $0.moments == nil {
                $0.adoptMoments(durations: durations)
                if let moment = $0.moments?.first(where: { moment in spot.before.map(moment.tracks.contains) ?? (moment.name == spot.moment.name) }) {
                    $0.insert(track, moment: moment.id, before: spot.before)
                }
            } else { $0.insert(track, moment: spot.moment.id, before: spot.before) }
        }
        guard added, let after = library.sets.first(where: { $0.id == set.id }) else { return }
        session.preview = nil
        placed = Placed(set: after, spot: spot)
        session.query = ""
        session.source = .liveSet(set.id)
        session.selection = track
        session.reveal = track
    }
}
