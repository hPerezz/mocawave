import SwiftUI

/// The order of a list, by one column or several. Without steps it is the list's own order.
nonisolated struct DJTrackSort: Equatable, Sendable {
    enum Column: Sendable { case title, artist, genre, time, bpm, key }
    struct Step: Equatable, Sendable {
        var column: Column
        var ascending = true
    }
    private(set) var steps: [Step] = []

    /// One column: up, down, then the list's own order. `adding` leaves the others and puts this one after them.
    mutating func pick(_ column: Column, adding: Bool = false) {
        let index = steps.firstIndex { $0.column == column }
        guard adding || (index != nil && steps.count == 1) else { steps = [Step(column: column)]; return }
        guard let index else { steps.append(Step(column: column)); return }
        if steps[index].ascending { steps[index].ascending = false } else { steps.remove(at: index) }
    }

    /// What decides between equals after the columns picked: a genre reads best by tempo and then by key.
    private static func after(_ column: Column) -> [Column] {
        switch column {
        case .genre: return [.bpm, .key]
        case .bpm: return [.key]
        case .key: return [.bpm]
        case .artist: return [.title]
        case .title, .time: return []
        }
    }

    var full: [Step] {
        guard let last = steps.last else { return [] }
        return steps + Self.after(last.column).filter { next in !steps.contains { $0.column == next } }.map { Step(column: $0) }
    }

    /// What the columns know of a track.
    struct Row: Equatable, Sendable {
        let url: URL
        var title: String?, artist: String?, genre: String?, key: String?
        var seconds: Double?, bpm: Int?
    }

    func order(_ rows: [Row]) -> [URL] {
        guard !steps.isEmpty else { return rows.map(\.url) }
        struct Entry { let place: Int, url: URL, name: DJTrackName, genre: String?, key: Int?, seconds: Double?, bpm: Int? }
        let entries = rows.enumerated().map { place, row in
            Entry(place: place, url: row.url, name: DJTrackName(row.url, title: row.title, artist: row.artist), genre: row.genre,
                  key: row.key.flatMap { CamelotKey($0) }.map { $0.number * 2 + ($0.isMajor ? 1 : 0) }, seconds: row.seconds.flatMap { $0 > 0 ? $0 : nil }, bpm: row.bpm.flatMap { $0 > 0 ? $0 : nil })
        }
        let steps = full
        /// What is not known goes last, whichever way the column goes.
        func compare<T>(_ a: T?, _ b: T?, _ up: Bool, _ by: (T, T) -> ComparisonResult) -> ComparisonResult {
            guard let a else { return b == nil ? .orderedSame : .orderedDescending }
            guard let b else { return .orderedAscending }
            let result = by(a, b)
            return up ? result : ComparisonResult(rawValue: -result.rawValue)!
        }
        func text(_ a: String, _ b: String) -> ComparisonResult { a.localizedStandardCompare(b) }
        func number<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult { a < b ? .orderedAscending : a > b ? .orderedDescending : .orderedSame }
        return entries.sorted { a, b in
            for step in steps {
                let result: ComparisonResult
                switch step.column {
                case .title: result = compare(a.name.title, b.name.title, step.ascending, text)
                case .artist: result = compare(a.name.artist, b.name.artist, step.ascending, text)
                case .genre: result = compare(a.genre, b.genre, step.ascending, text)
                case .time: result = compare(a.seconds, b.seconds, step.ascending, number)
                case .bpm: result = compare(a.bpm, b.bpm, step.ascending, number)
                case .key: result = compare(a.key, b.key, step.ascending, number)
                }
                if result != .orderedSame { return result == .orderedAscending }
            }
            return a.place < b.place
        }.map(\.url)
    }
}

/// Remembers the last order made: a list is read many times for each time it changes.
@MainActor final class DJTrackSorter {
    nonisolated deinit {}
    private var made: [String: (sort: DJTrackSort, rows: [DJTrackSort.Row], order: [URL])] = [:]

    func order(_ rows: [DJTrackSort.Row], by sort: DJTrackSort, for list: String) -> [URL] {
        if let last = made[list], last.sort == sort, last.rows == rows { return last.order }
        let order = sort.order(rows)
        made[list] = (sort, rows, order)
        return order
    }
}

/// The title of a column. A click orders by it; with ⇧, after what is already ordered.
struct DJSortHeader: View {
    let title: LocalizedStringKey
    let column: DJTrackSort.Column
    @Binding var sort: DJTrackSort
    var trailing = false

    private var place: Int? { sort.steps.firstIndex { $0.column == column } }

    var body: some View {
        Button { sort.pick(column, adding: NSEvent.modifierFlags.contains(.shift)) } label: {
            HStack(spacing: 2) {
                if trailing { Spacer(minLength: 0); mark }
                Text(title).lineLimit(1).fixedSize()
                if !trailing { mark; Spacer(minLength: 0) }
            }
            .foregroundStyle(place == nil ? Color.secondary : Color.primary).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(column == .genre ? "Click to order by genre, then BPM and key. ⇧-click another column to add it." : "Click to order by this column. ⇧-click another column to add it.")
        .contextMenu {
            if !sort.steps.isEmpty, place == nil { Button("Then by This Column") { sort.pick(column, adding: true) } }
            Button("Original Order") { sort = DJTrackSort() }.disabled(sort.steps.isEmpty)
        }
        .accessibilityLabel(title)
        .accessibilityValue(place.map { Text(sort.steps[$0].ascending ? "Ascending" : "Descending") } ?? Text(verbatim: ""))
    }

    @ViewBuilder private var mark: some View {
        if let place {
            HStack(spacing: 1) {
                if sort.steps.count > 1 { Text(verbatim: "\(place + 1)").font(.system(size: 9, weight: .bold)).monospacedDigit() }
                Image(systemName: sort.steps[place].ascending ? "chevron.up" : "chevron.down").font(.system(size: 7, weight: .bold))
            }
            .fixedSize()
        }
    }
}
