import SwiftUI

/// What a search found: the tracks, what they share, others like them, and the sets and lists they lead to.
struct DJSearchFound: Equatable {
    struct Place: Equatable, Identifiable {
        let id: DJBrowserSession.Source
        let icon: String
        let name: String
        /// How many of the tracks found it holds. nil when the name itself was found.
        var holds: Int?
    }
    let query: String
    let hits: [DJSearch.Hit]
    let summary: DJSearch.Summary
    let alike: [DJSearch.Alike]
    /// Connected by the artist to a track found, and to which one.
    var linked: [DJSearch.Alike] = []
    let places: [Place]
    /// What was heard in the only track found.
    var about: String?
}

/// When to search again: other words, or more known about the music.
struct DJSearchInput: Equatable {
    let query: String
    let tracks, read, heard, labels: Int
    var outside: [Int] = []
    let opinions: [String: DJOpinion]
    let sets: [DJLiveSet]
    var links: [DJLink] = []
}

extension DJBrowserSession {
    /// Everything known about each track, ready to be searched.
    func searchable(_ urls: [URL]) -> [DJSearch.Track] {
        var notes: [String: [String]] = [:]
        for mix in signals.mixes.all { if let text = mix.opinion.comment { for path in [mix.from, mix.to] { notes[path, default: []].append(text) } } }
        return urls.map { url in
            let info = queue.results[url], opinion = signals.opinion(url), tags = signals.tags(url, info), heard = signals.heard[url]
            let name = DJTrackName(url, title: info?.title, artist: info?.artist)
            let told: [String] = (heard?.traits ?? []) + tags.moods + tags.sounds + tags.moments
            let comments: [String] = [opinion?.comment].compactMap { $0 } + (notes[url.path] ?? [])
            return .init(url: url, title: name.title, artist: name.artist, genres: tags.genres, tags: told, bpm: info?.bpm, key: info?.key,
                         energy: signals.energy(url, info)?.tenths, seconds: info?.duration, stars: opinion?.stars,
                         comments: comments, about: heard?.about, sound: signals.sounds[url]?.measures ?? [])
        }
    }

    /// The whole library, whichever list is open. `extra` are tracks on screen that the library does not hold.
    func look(for query: String, extra: [URL]) -> DJSearchFound {
        var seen = Set<URL>()
        let library = searchable((allTracks + extra.map(shown)).filter { seen.insert($0).inserted })
        let hits = DJSearch.find(query, in: library), urls = Set(hits.map(\.url)), found = library.filter { urls.contains($0.url) }
        var near: [URL: [String]] = [:], order: [URL] = []
        for hit in hits.prefix(40) {
            for other in partners(hit.url).map(shown) where !urls.contains(other) {
                if near[other] == nil { order.append(other) }
                near[other, default: []].append(title(hit.url))
            }
        }
        return DJSearchFound(query: query, hits: hits, summary: DJSearch.summary(found, library: library), alike: DJSearch.alike(found, in: library).filter { near[$0.url] == nil },
                             linked: order.map { .init(url: $0, shares: near[$0]!) }, places: places(query, holding: urls), about: found.count == 1 ? found[0].about : nil)
    }

    private func places(_ query: String, holding urls: Set<URL>) -> [DJSearchFound.Place] {
        let text = DJSearch.fold(query.trimmingCharacters(in: .whitespaces))
        func named(_ name: String) -> Bool { DJSearch.fold(name).contains(text) }
        var byName: [DJSearchFound.Place] = [], byTracks: [DJSearchFound.Place] = []
        for set in sets.sets {
            let holds = Set(set.order.map(shown)).intersection(urls).count
            if named(set.name) { byName.append(.init(id: .liveSet(set.id), icon: "moon.stars", name: set.name)) }
            else if holds > 0 { byTracks.append(.init(id: .liveSet(set.id), icon: "moon.stars", name: set.name, holds: holds)) }
        }
        for tag in DJTag.Group.allCases.flatMap(DJTag.all) where named(tag) && !tracks(tagged: tag).isEmpty {
            byName.append(.init(id: .tag(tag), icon: "tag", name: tag))
        }
        for folder in signals.book.folders where named(folder.name) { byName.append(.init(id: .smart(folder.id), icon: "sparkles", name: folder.name)) }
        for folder in folders.keys.sorted(by: { $0.path < $1.path }) {
            let list = playlistURLs.contains(folder), name = list ? folder.deletingPathExtension().lastPathComponent : folder.lastPathComponent
            if named(name) { byName.append(.init(id: .folder(folder), icon: list ? "music.note.list" : "folder", name: name)) }
        }
        for list in rekordbox.book?.playlists ?? [] where !list.folder && named(list.name) {
            byName.append(.init(id: .rekordbox(list.id), icon: "music.note.list", name: list.name))
        }
        return byName + byTracks.sorted { $0.holds! > $1.holds! }
    }
}

/// Over the results: how many, what they have in common and where they already are.
struct DJSearchBand: View {
    let found: DJSearchFound
    /// Songs found that are not in the library.
    var outside = 0
    let open: (DJBrowserSession.Source) -> Void
    @AppStorage(KeyNotation.key) private var notation = KeyNotation.camelot

    private var sum: DJSearch.Summary { found.summary }

    private var numbers: String {
        var parts: [String] = []
        if sum.seconds > 0 { parts.append(DJSetClock.length(sum.seconds)) }
        if let bpm = sum.bpm { parts.append(bpm.lowerBound == bpm.upperBound ? "\(bpm.lowerBound) BPM" : "\(bpm.lowerBound)–\(bpm.upperBound) BPM") }
        if let energy = sum.energy { parts.append(energy.lowerBound == energy.upperBound ? "E\(energy.lowerBound)" : "E\(energy.lowerBound)–E\(energy.upperBound)") }
        if !sum.keys.isEmpty { parts.append(sum.keys.prefix(4).map { notation.text($0) }.joined(separator: " ") + (sum.keys.count > 4 ? "…" : "")) }
        if sum.count > 1, sum.loved > 0 { parts.append(String(localized: "\(sum.loved) with 4★ or more")) }
        return parts.joined(separator: " · ")
    }

    private var genres: String {
        sum.genres.prefix(3).map { sum.count > 1 ? "\($0.name) \($0.count)" : $0.name }.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if sum.count == 0 {
                Text(outside == 0 ? "No track has “\(found.query)”" : outside == 1 ? "1 song, not in the library yet" : "\(outside) songs, not in the library yet")
                    .font(.system(size: 13, weight: .semibold)).lineLimit(1)
                if found.places.isEmpty, outside == 0 {
                    Text("Search by title, artist, genre, key, BPM, comment or what the analysis heard. Try “deep house 120-124” or “4★”.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                HStack(spacing: 10) {
                    Text(sum.count == 1 ? "1 track" : "\(sum.count) tracks").font(.system(size: 13, weight: .semibold)).fixedSize()
                    Text(numbers).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                }
                if let about = found.about { Text(about).lineLimit(2).fixedSize(horizontal: false, vertical: true) }
                HStack(spacing: 20) {
                    if !genres.isEmpty { line("Genres", genres) }
                    if !sum.common.isEmpty { line(sum.count == 1 ? "Sound" : "In common", sum.common.prefix(6).joined(separator: " · ")) }
                }
            }
            if !found.places.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(found.places) { place in
                            Button { open(place.id) } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: place.icon).font(.system(size: 10)).foregroundStyle(.secondary)
                                    Text(verbatim: place.name).lineLimit(1)
                                    if let holds = place.holds { Text(verbatim: "\(holds)").monospacedDigit().foregroundStyle(.secondary) }
                                }
                                .padding(.horizontal, 9).frame(height: 22)
                                .background(Color.primary.opacity(0.08), in: Capsule()).contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .tip(place.holds.map { $0 == 1 ? "1 of these tracks is here" : "\($0) of these tracks are here" } ?? "Open")
                        }
                    }
                }
            }
        }
        .font(.system(size: 12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18).padding(.vertical, 10)
        .background(Color.primary.opacity(0.025))
        .accessibilityElement(children: .contain)
    }

    private func line(_ name: LocalizedStringKey, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(name).foregroundStyle(.secondary).fixedSize()
            Text(verbatim: text).lineLimit(1).truncationMode(.tail).tip(text)
        }
    }
}

/// The name of a part of the results.
struct DJSearchHeading: View {
    let title: LocalizedStringKey

    var body: some View {
        Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 18).padding(.top, 12).padding(.bottom, 6)
            .accessibilityAddTraits(.isHeader)
    }
}
