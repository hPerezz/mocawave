import SwiftUI

/// What the DJ thinks of a track: stars, and why. It stays with the library, never in the audio file.
struct DJOpinion: Codable, Equatable {
    static let top = 5, longest = 2_000
    var stars: Int?
    var comment: String?
    var at: Date?

    var isEmpty: Bool { stars == nil && comment == nil }
    /// Four or five stars.
    var isFavorite: Bool { (stars ?? 0) >= 4 }

    func cleaned() -> DJOpinion {
        var clean = self
        clean.stars = stars.flatMap { $0 < 1 ? nil : min(Self.top, $0) }
        let text = String((comment ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.longest))
        clean.comment = text.isEmpty ? nil : text
        return clean
    }
}

private struct DJOpinionsKey: EnvironmentKey { static let defaultValue: [String: DJOpinion] = [:] }
private struct DJOpineKey: EnvironmentKey { static let defaultValue: (URL, (inout DJOpinion) -> Void) -> Void = { _, _ in } }

extension EnvironmentValues {
    /// Opinions by the path of the file.
    var opinions: [String: DJOpinion] {
        get { self[DJOpinionsKey.self] }
        set { self[DJOpinionsKey.self] = newValue }
    }
    /// Changes the opinion about one track.
    var opine: (URL, (inout DJOpinion) -> Void) -> Void {
        get { self[DJOpineKey.self] }
        set { self[DJOpineKey.self] = newValue }
    }
}

/// Five stars to press, for the players. Resting on them after rating opens a small menu with the comment.
struct DJOpinionControl: View {
    let url: URL
    let size: CGFloat
    /// The side the menu opens on.
    let edge: Edge
    @Environment(\.opinions) private var opinions
    @Environment(\.opine) private var opine
    @State private var hovered: Int?
    @State private var inside = false
    @State private var open = false
    @State private var writing = false
    @State private var stars = DJPointerSpot()
    @State private var menu = DJPointerSpot()

    init(url: URL, size: CGFloat = 13, edge: Edge = .top) {
        self.url = url
        self.size = size
        self.edge = edge
    }

    private var opinion: DJOpinion { opinions[url.path] ?? DJOpinion() }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(1...DJOpinion.top, id: \.self) { star in
                let lit = star <= (hovered ?? opinion.stars ?? 0)
                Button {
                    let rating = opinion.stars == star ? nil : star
                    opine(url) { $0.stars = rating }
                    writing = false
                    open = rating != nil
                } label: {
                    Image(systemName: lit ? "star.fill" : "star").font(.system(size: size))
                        .foregroundStyle(lit ? Color.primary : Color.secondary.opacity(0.7))
                        .frame(width: size + 5, height: size + 9).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovered = $0 ? star : hovered == star ? nil : hovered }
                .help(opinion.stars == star ? "Click again to clear the rating" : "Rate \(star) of 5")
                .accessibilityLabel("Rate \(star) of 5")
                .accessibilityAddTraits(opinion.stars == star ? .isSelected : [])
            }
        }
        .fixedSize().contentShape(Rectangle())
        .background(stars)
        .onHover { inside = $0 }
        .task(id: inside) {
            // Only passing by does not open it.
            guard inside, !open, !opinion.isEmpty else { return }
            try? await Task.sleep(nanoseconds: 250_000_000)
            if !Task.isCancelled { writing = false; open = true }
        }
        .task(id: open) {
            // The pointer goes from the stars to the menu across a gap, so it is looked at rather than waited for.
            var away = 0
            while open, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 150_000_000)
                away = writing || stars.holdsPointer || menu.holdsPointer ? 0 : away + 1
                if away >= 3, !Task.isCancelled { open = false }
            }
        }
        .popover(isPresented: $open, arrowEdge: edge) {
            Group {
                if writing { DJCommentEditor(url: url, opinions: opinions, opine: opine) { open = false }.id(url) } else {
                    DJCommentMenu(comment: opinion.comment) { writing = true }
                }
            }
            .background(menu)
        }
        .onChange(of: url) { _ in open = false }
        .accessibilityAction(named: Text("Comment")) { writing = true; open = true }
    }
}

/// What rests under the stars: the comment there is, and the way to write one.
struct DJCommentMenu: View {
    let comment: String?
    let write: () -> Void
    @State private var hovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let comment {
                Text(comment).font(.system(size: 12)).lineLimit(5).fixedSize(horizontal: false, vertical: true)
                    .frame(width: 220, alignment: .leading).padding(.horizontal, 8).padding(.top, 4)
            }
            Button(action: write) {
                Label(comment == nil ? "Write a Comment…" : "Edit Comment…", systemImage: comment == nil ? "text.bubble" : "pencil")
                    .font(.system(size: 12)).padding(.horizontal, 8).frame(height: 26)
                    .frame(maxWidth: comment == nil ? nil : .infinity, alignment: .leading)
                    .background(Color.primary.opacity(hovered ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 6)).contentShape(Rectangle())
            }
            .buttonStyle(.plain).onHover { hovered = $0 }
        }
        .padding(6).fixedSize()
    }
}

/// Knows whether the pointer is over the place it is drawn behind, in whichever window that is.
struct DJPointerSpot: NSViewRepresentable {
    private final class Place {
        weak var view: NSView?
        nonisolated deinit {}
    }
    private let place = Place()
    /// Tests say where the pointer is.
    static var pointer: () -> NSPoint = { NSEvent.mouseLocation }

    /// Where it is in its window.
    var frame: CGRect? { place.view.flatMap { view in view.window.map { _ in view.convert(view.bounds, to: nil) } } }

    var holdsPointer: Bool {
        guard let view = place.view, let window = view.window, window.isVisible else { return false }
        return window.convertToScreen(view.convert(view.bounds, to: nil)).insetBy(dx: -6, dy: -6).contains(Self.pointer())
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        place.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { place.view = view }
}

/// Writes the comment as it is typed, so closing the window any way keeps it.
struct DJCommentField: View {
    let hint: LocalizedStringKey
    let save: (String) -> Void
    @State private var text: String
    @State private var saved: String
    @FocusState private var focused: Bool

    init(text: String, hint: LocalizedStringKey, save: @escaping (String) -> Void) {
        self.hint = hint
        self.save = save
        _text = State(initialValue: text)
        _saved = State(initialValue: text)
    }

    private func keep() {
        guard text != saved else { return }
        saved = text
        save(text)
    }

    /// Without the system's own background, which would draw a second box inside ours.
    @ViewBuilder private var editor: some View {
        if #available(macOS 13.0, *) { TextEditor(text: $text).scrollContentBackground(.hidden) } else { TextEditor(text: $text) }
    }

    var body: some View {
        editor
            .font(.system(size: 13)).focused($focused)
            .frame(height: 84).padding(6)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            .overlay(alignment: .topLeading) {
                if text.isEmpty {
                    Text(hint).font(.system(size: 13)).foregroundStyle(.secondary).padding(.leading, 11).padding(.top, 6).allowsHitTesting(false)
                }
            }
            .accessibilityLabel("Comment")
            .onAppear { focused = true }
            .task(id: text) {
                try? await Task.sleep(nanoseconds: 600_000_000)
                if !Task.isCancelled { keep() }
            }
            .onDisappear(perform: keep)
    }
}

struct DJCommentEditor: View {
    let url: URL
    let opinions: [String: DJOpinion]
    let opine: (URL, (inout DJOpinion) -> Void) -> Void
    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Comment").font(.system(size: 13, weight: .semibold))
            DJCommentField(text: opinions[url.path]?.comment ?? "", hint: "When it works, who it goes with, what to watch out for…") { text in opine(url) { $0.comment = text } }
            HStack {
                Text("Used when a set is put together").font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                Button("Done", action: done).keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(14).frame(width: 340)
    }
}

/// The rating beside a title in a list. Nothing until the DJ has said something.
struct DJOpinionMark: View {
    let url: URL
    @Environment(\.opinions) private var opinions

    var body: some View {
        if let opinion = opinions[url.path], !opinion.isEmpty {
            HStack(spacing: 2) {
                if let stars = opinion.stars {
                    Image(systemName: "star.fill").font(.system(size: 8))
                    Text("\(stars)").font(.system(size: 11, weight: .medium)).monospacedDigit()
                }
                if opinion.comment != nil { Image(systemName: "text.bubble.fill").font(.system(size: 9)).padding(.leading, opinion.stars == nil ? 0 : 2) }
            }
            .foregroundStyle(.secondary).fixedSize().contentShape(Rectangle())
            .help([opinion.stars.map { String(localized: "\($0) of 5 stars") }, opinion.comment].compactMap { $0 }.joined(separator: "\n"))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel([opinion.stars.map { String(localized: "\($0) of 5 stars") }, opinion.comment].compactMap { $0 }.joined(separator: ". "))
        }
    }
}

/// Rating and comment in the menu of a track.
struct DJOpinionMenu: View {
    @ObservedObject var signals: DJSignalQueue
    let url: URL
    let comment: () -> Void

    var body: some View {
        let now = signals.opinion(url)
        Menu("Rating") {
            ForEach((1...DJOpinion.top).reversed(), id: \.self) { star in
                Button((now?.stars == star ? "✓ " : "") + String(repeating: "★", count: star)) { signals.opine(url) { $0.stars = star } }
            }
            if now?.stars != nil {
                Divider()
                Button("Clear Rating") { signals.opine(url) { $0.stars = nil } }
            }
        }
        Button(now?.comment == nil ? "Write a Comment…" : "Edit Comment…", action: comment)
    }
}
