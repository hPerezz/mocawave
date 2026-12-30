import SwiftUI

/// Narrows the table under it. On the right, right above the columns.
struct DJTableFilters<Chips: View>: View {
    static var height: CGFloat { 36 }
    @ViewBuilder let chips: Chips

    var body: some View {
        HStack(spacing: 6) {
            Spacer(minLength: 0)
            chips
        }
        .padding(.horizontal, 18).frame(height: Self.height)
        .accessibilityElement(children: .contain).accessibilityLabel("Table filters")
    }
}

/// One filter: what it keeps, how many tracks that is, and whether it is on.
struct DJFilterChip: View {
    let title: LocalizedStringKey
    let icon: String
    let count: Int
    let on: Bool
    var filled = true
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 5) {
                Image(systemName: on && filled ? icon + ".fill" : icon).font(.system(size: 10, weight: .semibold))
                Text(title)
                Text(verbatim: "\(count)").monospacedDigit().foregroundColor(.secondary)
            }
            .font(.system(size: 12)).fixedSize()
            .padding(.horizontal, 10).frame(height: 24)
            .background(Color.ink.opacity(on ? 0.18 : 0.07), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.ink.opacity(on ? 0.25 : 0.08)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Under the table: how much music it holds, and what to do with all of it.
struct DJTableFooter<Actions: View>: View {
    static var height: CGFloat { 42 }
    let summary: String
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack(spacing: 10) {
            Text(verbatim: summary).font(.system(size: 12)).monospacedDigit().foregroundColor(.secondary).lineLimit(1)
            Spacer(minLength: 8)
            actions
        }
        .padding(.horizontal, 18).frame(height: Self.height)
        .overlay(alignment: .top) { Divider() }
    }
}
