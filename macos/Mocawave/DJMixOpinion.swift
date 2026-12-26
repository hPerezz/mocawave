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
            // The answer first, then why.
            if said != nil {
                DJCommentField(text: said?.comment ?? "", hint: "Why, and what to do in this mix…") { text in opine { $0.comment = text } }
            }
        }
        .padding(14).frame(width: 340)
    }
}

/// Asked while a mix is heard, in the line under the set. Once answered, the same line takes the reason.
struct DJMixAsk: View {
    let from: String
    let to: String
    let said: DJMixOpinion?
    let opine: ((inout DJMixOpinion) -> Void) -> Void
    /// The line stays while the artist writes.
    @Binding var writing: Bool
    let close: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            if said == nil { Text("Did this mix work?").fontWeight(.medium).fixedSize() }
            Text(verbatim: "\(from) → \(to)").foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            DJMixVote(said: said, opine: opine).fixedSize()
            if said != nil {
                DJMixReason(text: said?.comment ?? "", writing: $writing, save: { text in opine { $0.comment = text } }, done: close)
                    .frame(minWidth: 160, idealWidth: 300, maxWidth: 360).layoutPriority(1)
            }
            Button(action: close) { Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).frame(width: 20, height: 20).contentShape(Rectangle()) }
                .buttonStyle(.plain).foregroundStyle(.secondary).help(said == nil ? "Not now" : "Close").accessibilityLabel(said == nil ? "Not now" : "Close")
        }
    }
}

/// One line for the reason. Kept as it is typed; Return closes the question.
private struct DJMixReason: View {
    @Binding var writing: Bool
    let save: (String) -> Void
    let done: () -> Void
    @State private var text: String
    @State private var saved: String
    @FocusState private var focused: Bool

    init(text: String, writing: Binding<Bool>, save: @escaping (String) -> Void, done: @escaping () -> Void) {
        _writing = writing
        self.save = save
        self.done = done
        _text = State(initialValue: text)
        _saved = State(initialValue: text)
    }

    private func keep() {
        guard text != saved else { return }
        saved = text
        save(text)
    }

    var body: some View {
        TextField("Why, and what to do in this mix…", text: $text)
            .textFieldStyle(.plain).font(.system(size: 12)).focused($focused)
            .padding(.horizontal, 10).frame(height: 22).background(Color.primary.opacity(0.08), in: Capsule())
            .accessibilityLabel("Comment")
            .onSubmit { keep(); done() }
            .onChange(of: focused) { writing = $0 }
            .task(id: text) {
                try? await Task.sleep(nanoseconds: 600_000_000)
                if !Task.isCancelled { keep() }
            }
            .onDisappear { keep(); writing = false }
    }
}
