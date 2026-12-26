import SwiftUI

/// One line of the left menu: a coloured sign, a name, and how many tracks while the mouse is over it or it is open.
struct DJSidebarRow: View {
    let title: String
    let icon: String
    var tint: Color = .accentColor
    var count: String?
    let selected: Bool
    /// How deep inside other folders it is.
    var depth = 0
    /// nil for a line that is not a folder.
    var expanded: Bool?
    var working = false
    /// The arrow is a button of its own when the line opens a page too.
    var fold: (() -> Void)?
    /// Lets the line be dragged.
    var carry: (() -> NSItemProvider)?
    let open: () -> Void
    @State private var hovering = false
    static let height: CGFloat = 28

    var body: some View {
        Group {
            if let carry {
                // A button would keep the mouse for itself.
                line.onTapGesture(perform: open).onDrag(carry) { DJCarriedLabel(title: title, icon: icon) }
                    .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton).accessibilityAction { open() }
            } else {
                Button(action: open) { line }.buttonStyle(.plain)
            }
        }
        .overlay(alignment: .trailing) {
            if let fold {
                Button(action: fold) { arrow.frame(width: 28, height: Self.height).contentShape(Rectangle()) }
                    .buttonStyle(.plain).accessibilityLabel(expanded == true ? "Close folder" : "Open folder")
            }
        }
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityValue(expanded.map { Text($0 ? "Expanded" : "Collapsed") } ?? Text(verbatim: count ?? ""))
    }

    private var arrow: some View {
        Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary).rotationEffect(.degrees(expanded == true ? 90 : 0))
    }

    private var line: some View {
        HStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 13)).foregroundStyle(tint).frame(width: 20)
            Text(verbatim: title).lineLimit(1)
            Spacer(minLength: 4)
            if working {
                ProgressView().controlSize(.small)
            } else if expanded != nil {
                arrow.opacity(fold == nil ? 1 : 0)
            } else if let count, selected || hovering {
                Text(verbatim: count).font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 13))
        .padding(.leading, 10 + CGFloat(min(depth, 4)) * 14).padding(.trailing, 10).frame(height: Self.height)
        .background(selected ? Color.primary.opacity(0.11) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
    }
}

/// The name over a part of the left menu. A click folds the part; the arrow only shows with the mouse over it, or when folded.
struct DJSidebarSection<Actions: View>: View {
    let title: LocalizedStringKey
    @Binding var open: Bool
    @ViewBuilder let actions: Actions
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 4) {
            Button { withAnimation(MocaMotion.state) { open.toggle() } } label: {
                HStack(spacing: 5) {
                    Text(title).font(.system(size: 11, weight: .semibold))
                    Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).rotationEffect(.degrees(open ? 90 : 0)).opacity(hovering || !open ? 1 : 0)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.secondary).frame(height: 20).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(title)).accessibilityValue(open ? "Expanded" : "Collapsed")
            actions.font(.system(size: 12)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10).padding(.top, 14).padding(.bottom, 2)
        .onHover { hovering = $0 }
    }
}

extension DJSidebarSection where Actions == EmptyView {
    init(title: LocalizedStringKey, open: Binding<Bool>) { self.init(title: title, open: open) { EmptyView() } }
}

/// Lines in grey where tracks are about to be. They breathe slowly: it is a change of light, not a movement.
struct DJRowsSkeleton: View {
    var rows = 40
    var height: CGFloat = 34

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1 / 20)) { time in
            Canvas { context, size in
                for row in 0..<rows where CGFloat(row) * height < size.height { draw(row, context, size.width) }
            }
            .opacity(0.72 + 0.28 * cos(time.date.timeIntervalSinceReferenceDate * .pi / 0.8))
        }
        .frame(maxWidth: .infinity, minHeight: CGFloat(min(rows, 4)) * height, maxHeight: rows < 40 ? CGFloat(rows) * height : .infinity)
        // The last ones fade away, so nobody counts them.
        .mask(LinearGradient(colors: [.black, .black, .black.opacity(rows < 40 ? 0.35 : 0)], startPoint: .top, endPoint: .bottom))
        .accessibilityElement().accessibilityLabel("Looking through the sets…")
    }

    private func draw(_ row: Int, _ context: GraphicsContext, _ width: CGFloat) {
        let middle = (CGFloat(row) + 0.5) * height
        func bar(_ x: CGFloat, _ wide: CGFloat, _ tall: CGFloat, _ strength: Double, radius: CGFloat = 4) {
            guard wide > 0 else { return }
            context.fill(Path(roundedRect: CGRect(x: x, y: middle - tall / 2, width: wide, height: tall), cornerRadius: radius), with: .color(.ink.opacity(strength * 1.35)))
        }
        /// Uneven widths read as words, and are the same every time.
        func word(_ seed: Int, _ from: CGFloat, _ to: CGFloat) -> CGFloat { from + (to - from) * CGFloat((seed * 37 + 11) % 50) / 50 }
        bar(25, 10, 10, 0.08, radius: 3)
        bar(51, 24, 24, 0.12)
        bar(84, min(word(row, 90, 260), max(0, width - 480)), 9, 0.13)
        bar(width - 396, word(row + 3, 50, 112), 8, 0.09)
        bar(width - 261, word(row + 5, 60, 132), 8, 0.09)
        bar(width - 107, 24, 8, 0.09)
        bar(width - 36, 14, 12, 0.08)
    }
}
