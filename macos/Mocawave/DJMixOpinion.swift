import SwiftUI

/// Did it work? Two answers to press, short enough to give while the mix is still playing.
struct DJMixVote: View {
    let said: DJMixOpinion?
    var labels = false
    let opine: ((inout DJMixOpinion) -> Void) -> Void

    private func button(_ works: Bool, _ title: LocalizedStringKey, _ icon: String, _ color: Color) -> some View {
        let on = said?.works == works
        return Button { opine { $0.works = on ? nil : works } } label: {
            HStack(spacing: 6) {
                Image(systemName: on ? icon + ".fill" : icon).foregroundStyle(on ? color : Color.primary)
                if labels { Text(title).fixedSize() }
            }
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, labels ? 12 : 8).frame(height: labels ? 28 : 20)
            .background(on ? color.opacity(0.18) : Color.primary.opacity(0.07), in: Capsule()).contentShape(Capsule())
        }
        .buttonStyle(.plain).help(on ? "Click again to clear the answer" : title)
        .accessibilityLabel(title).accessibilityAddTraits(on ? .isSelected : [])
    }

    var body: some View {
        HStack(spacing: labels ? 8 : 4) {
            button(true, "Works", "hand.thumbsup", .green)
            button(false, "Doesn't Work", "hand.thumbsdown", .red)
        }
    }
}

/// One mix of a set: what goes into what, a way to hear it, the answer and why.
struct DJMixCard: View {
    let from: String
    let to: String
    /// What was measured, in one line.
    let reading: String?
    let said: DJMixOpinion?
    let opine: ((inout DJMixOpinion) -> Void) -> Void
    let listen: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(from).lineLimit(1).foregroundStyle(.secondary)
                HStack(spacing: 5) {
                    Image(systemName: "arrow.turn.down.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                    Text(to).fontWeight(.semibold).lineLimit(1)
                }
                if let reading { Text(reading).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2) }
            }
            .font(.system(size: 13))
            HStack(spacing: 8) {
                DJMixVote(said: said, labels: true, opine: opine)
                Spacer(minLength: 0)
                if let listen {
                    Button(action: listen) { Label("Listen", systemImage: "play.fill").font(.system(size: 12, weight: .medium)) }
                        .help("Plays from just before the mix, with Auto Mix on")
                }
            }
            DJCommentField(text: said?.comment ?? "", hint: "Why, and what to do in this mix…") { text in opine { $0.comment = text } }
        }
        .padding(14).frame(width: 340)
    }
}

/// Asked while a mix is heard, in the line under the set.
struct DJMixAsk: View {
    let from: String
    let to: String
    let said: DJMixOpinion?
    let opine: ((inout DJMixOpinion) -> Void) -> Void
    let close: () -> Void
    @State private var writing = false

    var body: some View {
        HStack(spacing: 8) {
            Text("Did this mix work?").fontWeight(.medium).fixedSize()
            Text(verbatim: "\(from) → \(to)").foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            DJMixVote(said: said, opine: opine).fixedSize()
            Button { writing = true } label: {
                Image(systemName: said?.comment == nil ? "text.bubble" : "text.bubble.fill").frame(width: 24, height: 20).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(said?.comment ?? String(localized: "Write a comment")).accessibilityLabel("Comment")
            .popover(isPresented: $writing, arrowEdge: .top) {
                DJCommentField(text: said?.comment ?? "", hint: "Why, and what to do in this mix…") { text in opine { $0.comment = text } }.padding(14).frame(width: 340)
            }
            Button(action: close) { Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).frame(width: 20, height: 20).contentShape(Rectangle()) }
                .buttonStyle(.plain).foregroundStyle(.secondary).help("Not now").accessibilityLabel("Not now")
        }
    }
}
