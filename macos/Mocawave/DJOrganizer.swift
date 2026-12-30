import Foundation

/// Proposes where loose music goes: a catalog of playlists that sets are made from, or folders as a chat asked.
/// Only a proposal. Nothing is made before the artist says so, and no file ever moves.
nonisolated enum DJOrganizer {
    enum Way: String, CaseIterable, Sendable { case catalog, ideas }

    struct Song: Equatable, Sendable {
        let url: URL
        var genre: String?
        var moment: String?
        var moods: [String] = []
    }

    /// A playlist that is already there.
    struct Have: Equatable, Sendable {
        let url: URL
        let name: String
        var group: String?
        var tracks: Set<URL>
    }

    struct List: Identifiable, Equatable, Sendable {
        let name: String
        var folder: String?
        /// Only the songs it would gain.
        var tracks: [URL]
        /// The playlist it adds to. nil makes a new one.
        var into: URL?
        var why: String?
        /// Songs nobody could tell the genre of. Off until the artist wants it.
        var review = false
        var id: String { (folder ?? "") + "/" + name }
    }

    /// Fewer songs than this are not a playlist.
    static let least = 4

    /// The shelf a genre stands on, as a record shop would have it.
    static func shelf(_ genre: String) -> String {
        switch genre {
        case "House", "Deep House", "Organic House", "Afro House", "Tech House": return "House"
        case "Melodic House", "Progressive House", "Melodic Techno", "Trance": return "Melodic & Progressive"
        case "Nu Disco", "Indie Dance", "Synth-pop", "New Wave", "Electro", "Indie Pop": return "Indie & Disco"
        case "Breaks", "Drum & Bass", "Hip-Hop": return "Beats & Bass"
        case "Downtempo", "Electronica": return "Chill"
        case "Brasil", "Baile Funk": return "Brasil"
        case "Pop", "Rock", "R&B & Soul": return "Pop, Rock & Soul"
        default: return genre
        }
    }

    private static func fold(_ name: String) -> String { DJSearch.fold(name).trimmingCharacters(in: .whitespaces) }

    /// “G · Deep House” is Deep House, with a “G · ” the artist puts before their genres.
    static func parts(_ name: String) -> (prefix: String, bare: String) {
        guard let cut = name.range(of: " · ", options: .backwards) else { return ("", name) }
        return (String(name[..<cut.upperBound]), String(name[cut.upperBound...]))
    }

    /// The genre a playlist is named after. “House pro Franco” is not one, “Brasilidades” is.
    static func genre(named name: String) -> String? {
        let bare = parts(name).bare
        if let same = DJTag.genres.first(where: { fold($0) == fold(bare) }) { return same }
        return bare.contains(" ") ? nil : DJTag.genre(bare)
    }

    /// Whether a playlist is the one a tag stands for: “G · Deep House” for Deep House, “4 · Peak” for Peak.
    static func stands(_ name: String, for tag: String) -> Bool { genre(named: name) == tag || fold(parts(name).bare) == fold(tag) }

    /// What the app calls what it makes, in the artist's language.
    struct Names: Sendable { var review = "To review", moments = "Moments", moods = "Moods" }

    /// The catalog: the same songs by genre, by moment of the night and by mood, for sets to combine.
    /// `placed` are the songs each playlist was given before: one the artist took out does not come back.
    static func plan(_ songs: [Song], have: [Have], placed: [URL: Set<URL>] = [:], names: Names = Names()) -> [List] {
        let (genres, loose) = genres(songs, have, placed)
        /// Where most of the others of its kind already are.
        func home(_ tags: [String], _ name: String) -> String {
            let groups = have.filter { list in tags.contains { fold(parts(list.name).bare) == fold($0) } }.compactMap(\.group)
            return Dictionary(grouping: groups) { $0 }.filter { $0.value.count > 1 }.max { ($0.value.count, $1.key) < ($1.value.count, $0.key) }?.key ?? name
        }
        let night = home(DJTag.moments, names.moments), feeling = home(DJTag.moods, names.moods)
        let moments = DJTag.moments.enumerated().map { place, moment in
            List(name: "\(place + 1) · \(moment)", folder: night, tracks: songs.filter { $0.moment == moment }.map(\.url))
        }
        let moods = DJTag.moods.map { mood in List(name: mood, folder: feeling, tracks: songs.filter { $0.moods.contains(mood) }.map(\.url)) }
        return genres + settle((moments + moods).filter { list in list.tracks.count >= least || have.contains { same($0, list, loosely: true) } }, have, placed, loosely: true)
            + settle([.init(name: names.review, tracks: loose, review: true)], have, placed)
    }

    /// What of a plan is made without asking. `mine` are the playlists the app fills, and `gone` the names of the ones the artist deleted.
    static func byItself(_ lists: [List], known: (URL) -> Bool, mine: Set<URL>, gone: Set<String>) -> [List] {
        lists.compactMap { list in
            var list = list
            list.tracks = list.tracks.filter(known)
            if let into = list.into { return mine.contains(into) && !list.tracks.isEmpty ? list : nil }
            return list.review || list.tracks.count < least || gone.contains(DJPlaylist.clean(list.name)) ? nil : list
        }
    }

    private static func genres(_ songs: [Song], _ have: [Have], _ placed: [URL: Set<URL>]) -> ([List], loose: [URL]) {
        // The fullest one, when two are named after the same genre.
        let own = Dictionary(have.compactMap { list in genre(named: list.name).map { ($0, list) } }) { $0.tracks.count >= $1.tracks.count ? $0 : $1 }
        // Already in one of them, even if it is not the one the tag says: that was the artist's choice.
        let filed = own.values.reduce(into: Set<URL>()) { $0.formUnion($1.tracks) }
        // All genres in one folder, or a folder for each shelf: new ones follow what is there.
        let homes = Dictionary(grouping: own.filter { $0.value.group != nil }) { $0.value.group! }.mapValues { $0.map(\.key) }
        let home = homes.filter { $0.value.count >= 3 && Set($0.value.map(shelf)).count > 1 }.max { ($0.value.count, $1.key) < ($1.value.count, $0.key) }
        let prefixes = Set(home?.value.map { parts(own[$0]!.name).prefix } ?? []), prefix = prefixes.count == 1 ? prefixes.first! : ""
        func folder(_ genre: String) -> String {
            if let home { return home.key }
            return homes.filter { $0.value.contains { shelf($0) == shelf(genre) } }.min { ($1.value.count, $0.key) < ($0.value.count, $1.key) }?.key ?? shelf(genre)
        }
        var lists: [List] = [], loose = songs.filter { $0.genre == nil && !filed.contains($0.url) }.map(\.url)
        for genre in DJTag.genres {
            let all = songs.filter { $0.genre == genre && !filed.contains($0.url) }.map(\.url)
            if let list = own[genre] {
                let new = all.filter { placed[list.url]?.contains($0) != true }
                if !new.isEmpty { lists.append(.init(name: list.name, folder: list.group, tracks: new, into: list.url)) }
            } else if all.count >= least { lists.append(.init(name: prefix + genre, folder: folder(genre), tracks: all)) } else { loose += all }
        }
        // A folder with one playlist in it is only one more click.
        let sizes = Dictionary(grouping: lists.compactMap(\.folder)) { $0 }.mapValues(\.count)
        for index in lists.indices where lists[index].into == nil && homes[lists[index].folder ?? ""] == nil && sizes[lists[index].folder ?? ""] == 1 { lists[index].folder = nil }
        return (sorted(lists), loose)
    }

    /// Loosely, “G · Peak” and “4 · Peak” are the same playlist.
    private static func same(_ have: Have, _ list: List, loosely: Bool) -> Bool {
        fold(have.name) == fold(DJPlaylist.clean(list.name)) || loosely && fold(parts(have.name).bare) == fold(parts(list.name).bare)
    }

    /// A playlist with the same name only gets what it does not have.
    static func settle(_ lists: [List], _ have: [Have], _ placed: [URL: Set<URL>] = [:], loosely: Bool = false) -> [List] {
        lists.compactMap { list in
            var list = list, seen = Set<URL>()
            list.tracks = list.tracks.filter { seen.insert($0).inserted }
            if let there = have.first(where: { same($0, list, loosely: loosely) }) {
                list = .init(name: there.name, folder: there.group, tracks: list.tracks.filter { !there.tracks.contains($0) && placed[there.url]?.contains($0) != true },
                             into: there.url, why: list.why, review: list.review)
            }
            return list.tracks.isEmpty ? nil : list
        }
    }

    /// The fullest folder first, and in it the fullest playlist. The ones in no folder come after.
    private static func sorted(_ lists: [List]) -> [List] {
        var sizes: [String: Int] = [:]
        for list in lists { sizes[list.folder ?? "", default: 0] += list.tracks.count }
        return lists.sorted { a, b in
            if a.folder == b.folder { return (b.tracks.count, a.name) < (a.tracks.count, b.name) }
            guard let one = a.folder, let two = b.folder else { return a.folder != nil }
            return (sizes[two]!, one) < (sizes[one]!, two)
        }
    }

    // MARK: Playlists by a rule

    /// What a chat asks for, so it does not have to name a thousand songs one by one.
    struct Rule: Equatable, Sendable {
        var genres: [String] = []
        /// Moods, moments and sounds. All of them must be there.
        var tags: [String] = []
        var bpm: ClosedRange<Int>?
        var energy: ClosedRange<Int>?
        var stars: Int?

        var isEmpty: Bool { self == Rule() }

        func takes(_ track: DJSearch.Track) -> Bool {
            func has(_ list: [String], _ name: String) -> Bool { list.contains { DJOrganizer.fold($0) == DJOrganizer.fold(name) } }
            return (genres.isEmpty || genres.contains { has(track.genres.first.map { [$0] } ?? [], $0) }) && tags.allSatisfy { has(track.tags, $0) }
                && bpm.map { track.bpm.map($0.contains) ?? false } ?? true && energy.map { track.energy.map($0.contains) ?? false } ?? true
                && stars.map { (track.stars ?? 0) >= $0 } ?? true
        }
    }
}
