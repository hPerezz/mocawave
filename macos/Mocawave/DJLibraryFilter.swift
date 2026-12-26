import SwiftUI

extension DJBrowserSession.Filter {
    var isOn: Bool { self != .init() }

    /// In few words, for the name of a set made from it.
    var name: String {
        (genres.sorted() + (favorites ? [String(localized: "Favorites")] : []) + (analyzed.map { [$0 ? String(localized: "Analyzed") : String(localized: "Not analyzed")] } ?? []))
            .joined(separator: " · ")
    }
}

extension DJBrowserSession {
    /// Its key and tempo were read, and somebody listened to it.
    func isAnalyzed(_ url: URL) -> Bool { queue.results[url] != nil && (!FeatureFlags.trackInfo || signals.heard[url] != nil) }

    /// The library through a filter. Favorites come with the best first.
    func library(_ filter: Filter) -> [URL] {
        (filter.favorites ? favorites : allTracks).filter { url in
            (filter.analyzed == nil || filter.analyzed == isAnalyzed(url))
                && (filter.genres.isEmpty || !filter.genres.isDisjoint(with: signals.tags(url, queue.results[url]).genres))
        }
    }

    /// A genre is the library through the filter. The other tags are pages of their own.
    func open(found place: Source) {
        guard case .tag(let tag) = place, DJTag.genres.contains(tag) else { return open(place) }
        open(.all)
        filter.genres = [tag]
    }

    func openNotAnalyzed() {
        open(.all)
        filter.analyzed = false
    }
}

/// What is on, each with its way out, and the one button that opens all the choices.
struct DJLibraryFilterBar: View {
    @ObservedObject var session: DJBrowserSession
    @ObservedObject var signals: DJSignalQueue
    @State private var open = false

    var body: some View {
        let filter = session.filter
        DJTableFilters {
            if let analyzed = filter.analyzed { chip(analyzed ? "Analyzed" : "Not analyzed") { session.filter.analyzed = nil } }
            if filter.favorites { chip("Favorites") { session.filter.favorites = false } }
            if filter.genres.count > 2 {
                chip("\(filter.genres.count) genres") { session.filter.genres = [] }
            } else {
                ForEach(filter.genres.sorted(), id: \.self) { genre in chip(LocalizedStringKey(genre)) { session.filter.genres.remove(genre) } }
            }
            Button { open.toggle() } label: {
                HStack(spacing: 5) {
                    Image(systemName: "line.3.horizontal.decrease").font(.system(size: 10, weight: .semibold))
                    Text("Filter")
                }
                .modifier(DJFilterCapsule(on: open))
            }
            .buttonStyle(.plain)
            .popover(isPresented: $open, arrowEdge: .bottom) { DJLibraryFilterPanel(session: session, signals: signals) }
        }
    }

    private func chip(_ title: LocalizedStringKey, off: @escaping () -> Void) -> some View {
        Button(action: off) {
            HStack(spacing: 5) {
                Text(title).lineLimit(1)
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundColor(.secondary)
            }
            .modifier(DJFilterCapsule(on: true))
        }
        .buttonStyle(.plain).help("Take this filter off").accessibilityHint("Take this filter off")
    }
}

struct DJFilterCapsule: ViewModifier {
    let on: Bool

    func body(content: Content) -> some View {
        content.font(.system(size: 12)).fixedSize().padding(.horizontal, 10).frame(height: 24)
            .background(Color.ink.opacity(on ? 0.18 : 0.07), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.ink.opacity(on ? 0.25 : 0.08)))
            .contentShape(Capsule())
    }
}

/// Every choice in one place. The number by each one is what it would leave with the others as they are.
struct DJLibraryFilterPanel: View {
    @ObservedObject var session: DJBrowserSession
    @ObservedObject var signals: DJSignalQueue

    private struct Shelf { let name: String; var genres: [DJSearch.Summary.Count] }

    private func count(_ change: (inout DJBrowserSession.Filter) -> Void) -> Int {
        var filter = session.filter
        change(&filter)
        return session.library(filter).count
    }

    /// The genres by the shelves they stand on, the fullest first. One that is on stays in the list when the others leave it empty.
    private var shelves: [Shelf] {
        var filter = session.filter
        filter.genres = []
        var counts = DJSearch.counts(session.library(filter).flatMap { signals.tags($0, session.queue.results[$0]).genres })
        counts += session.filter.genres.sorted().filter { on in !counts.contains { $0.name == on } }.map { .init(name: $0, count: 0) }
        var shelves: [Shelf] = []
        for genre in counts {
            let name = DJOrganizer.shelf(genre.name)
            if let index = shelves.firstIndex(where: { $0.name == name }) { shelves[index].genres.append(genre) } else { shelves.append(.init(name: name, genres: [genre])) }
        }
        return shelves
    }

    var body: some View {
        let filter = session.filter, shelves = shelves
        VStack(alignment: .leading, spacing: 0) {
            title("Analysis")
            row("Analyzed", count { $0.analyzed = true }, on: filter.analyzed == true) { session.filter.analyzed = filter.analyzed == true ? nil : true }
            row("Not analyzed", count { $0.analyzed = false }, on: filter.analyzed == false) { session.filter.analyzed = filter.analyzed == false ? nil : false }
            title("Rating")
            row("Favorites", count { $0.favorites = true }, on: filter.favorites) { session.filter.favorites.toggle() }
                .help("Tracks with 4 and 5 stars")
            if !shelves.isEmpty {
                title("Genre")
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(shelves, id: \.name) { shelf in
                            if shelf.genres.count > 1 || shelf.genres[0].name != shelf.name {
                                Text(verbatim: shelf.name).font(.system(size: 11)).foregroundColor(.secondary).padding(.horizontal, 8).padding(.top, 6).padding(.bottom, 2)
                            }
                            ForEach(shelf.genres, id: \.name) { genre in
                                row(LocalizedStringKey(genre.name), genre.count, on: filter.genres.contains(genre.name)) {
                                    if session.filter.genres.remove(genre.name) == nil { session.filter.genres.insert(genre.name) }
                                }
                            }
                        }
                    }
                }
                .frame(height: min(260, CGFloat(shelves.reduce(0) { $0 + $1.genres.count }) * 26 + CGFloat(shelves.count) * 22))
            }
            Divider().padding(.vertical, 8)
            HStack {
                Text("\(session.library(filter).count) tracks").monospacedDigit().foregroundColor(.secondary)
                Spacer()
                Button("Clear") { session.filter = .init() }.disabled(!filter.isOn)
            }
            .font(.system(size: 12)).controlSize(.small).padding(.horizontal, 8)
        }
        .padding(10).frame(width: 250)
        .solidPopover()
    }

    private func title(_ words: LocalizedStringKey) -> some View {
        Text(words).font(.system(size: 11, weight: .semibold)).foregroundColor(.secondary)
            .padding(.horizontal, 8).padding(.top, 8).padding(.bottom, 3).accessibilityAddTraits(.isHeader)
    }

    private func row(_ name: LocalizedStringKey, _ count: Int, on: Bool, toggle: @escaping () -> Void) -> some View {
        Button(action: toggle) {
            HStack(spacing: 8) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.system(size: 13)).foregroundColor(on ? .accentColor : .secondary.opacity(0.6))
                Text(name).lineLimit(1)
                Spacer(minLength: 8)
                Text(verbatim: "\(count)").monospacedDigit().foregroundColor(.secondary)
            }
            .font(.system(size: 13)).padding(.horizontal, 8).frame(height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(count == 0 && !on).opacity(count == 0 && !on ? 0.4 : 1)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
