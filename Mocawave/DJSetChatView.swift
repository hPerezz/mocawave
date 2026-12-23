import SwiftUI

/// Moca over the whole window: the conversation on one side and the set changing live beside it.
/// The same screen starts a new set and changes an existing one.
struct DJSetChatView: View {
    @ObservedObject var session: DJBrowserSession
    @ObservedObject var store: TabStore
    @ObservedObject var library: DJLiveSetStore
    @ObservedObject var signals: DJSignalQueue
    @ObservedObject var chat: DJSetChat
    let id: UUID
    let play: (URL, Double?) -> Void
    let seek: (URL, Double) -> Void
    /// Closes the chat. True when the artist wants to go on by hand with an empty set.
    let close: (Bool) -> Void

    @State private var catalogue: [URL] = []
    @State private var gathered = false
    @State private var picked = Set<String>()
    @State private var text = ""
    @FocusState private var writing: Bool

    private var set: DJLiveSet? { library.sets.first { $0.id == id } }
    private var items: [DJSetChat.Item] { chat.items[id] ?? [] }
    private var work: DJSetChat.Work? { chat.working[id] }

    var body: some View {
        if let set {
            let schedule = DJSetSchedule(set, durations: session.queue.results.compactMapValues(\.duration), bars: signals.bars)
            VStack(spacing: 0) {
                header(set)
                Divider()
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        conversation(set)
                        composer(set)
                    }
                    .frame(maxWidth: .infinity)
                    if !set.order.isEmpty {
                        Divider()
                        tracks(set, schedule: schedule).frame(width: 400)
                    }
                }
                if !set.order.isEmpty {
                    Divider()
                    DJSetPreview(set: set, schedule: schedule, metadata: session.queue.results, signals: signals,
                                 waveforms: session.waveformQueue, vm: store.selected.viewModel, selection: session.selection,
                                 select: { session.selection = $0 },
                                 play: { url, seconds in session.selection = url; play(url, seconds) }, seek: seek)
                }
            }
            .background { Rectangle().fill(.regularMaterial).overlay(Color.paper.opacity(0.42)) }
            .task {
                catalogue = await DJSetCatalogue.gather(session, sets: library.sets, first: set.order + (session.briefTracks[id] ?? []))
                gathered = true
                session.queue.enqueue(catalogue.filter { session.queue.results[$0] == nil })
                listen()
                think()
            }
            .onChange(of: session.queue.pending.count) { _ in listen(); think() }
            // After the window has placed its own focus.
            .task { try? await Task.sleep(nanoseconds: 200_000_000); writing = true }
            .onExitCommand { close(false) }
        }
    }

    private func listen() {
        signals.request(catalogue.filter { session.queue.results[$0] != nil }) { session.queue.results[$0]?.bpm }
    }

    /// Ideas need music that was already read: all of it, or enough to know its taste.
    private func think() {
        guard gathered, !catalogue.isEmpty, session.queue.pending.isEmpty || session.queue.results.count >= 40 else { return }
        chat.think(about: id, session: session, library: library)
    }

    // MARK: Header

    private func header(_ set: DJLiveSet) -> some View {
        HStack(spacing: 10) {
            MocaOrb(size: 34, busy: work != nil)
            VStack(alignment: .leading, spacing: 1) {
                Text("Moca").font(.system(size: 14, weight: .semibold))
                Text(set.name).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if set.order.isEmpty, work == nil {
                if let tracks = session.briefTracks[id], !tracks.isEmpty {
                    Button("Use the \(tracks.count) Tracks on Screen") {
                        let filled = DJLiveSet.make(name: set.name, tracks: tracks, durations: session.queue.results.compactMapValues(\.duration))
                        library.edit(id) { $0.moments = filled.moments; $0.bench = filled.bench }
                        close(true)
                    }
                }
                Button("Build by Hand") { close(true) }
            }
            if !items.isEmpty {
                Button { chat.clear(id) } label: { Image(systemName: "square.and.pencil").frame(width: 18) }
                    .help("Start the conversation over. The set stays as it is.").accessibilityLabel("New conversation")
            }
            Button(set.order.isEmpty ? "Cancel" : "Done") { close(false) }
        }
        // Room for the window's own buttons.
        .padding(.leading, 86).padding(.trailing, 18).frame(height: 52)
        .background(WindowDragArea())
    }

    // MARK: Conversation

    private func conversation(_ set: DJLiveSet) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if items.isEmpty { welcome(set) }
                    ForEach(items) { DJSetChatRow(item: $0, chat: chat, library: library, set: set, send: send) }
                    if let work { MocaProgress(work: work) }
                    Color.clear.frame(height: 1).id("end")
                }
                .frame(maxWidth: 640, alignment: .leading)
                .padding(.horizontal, 28).padding(.vertical, 22)
                .frame(maxWidth: .infinity)
            }
            .onAppear { proxy.scrollTo("end", anchor: .bottom) }
            .onChange(of: items) { _ in proxy.scrollTo("end", anchor: .bottom) }
        }
    }

    private var styles: [(name: String, count: Int)] {
        var counts: [String: Int] = [:]
        for url in catalogue { for genre in signals.tags(url, session.queue.results[url]).genres { counts[genre, default: 0] += 1 } }
        return counts.map { (name: $0.key, count: $0.value) }.sorted { ($1.count, $0.name) < ($0.count, $1.name) }.prefix(12).map { $0 }
    }

    @ViewBuilder
    private func welcome(_ set: DJLiveSet) -> some View {
        if set.order.isEmpty {
            let reading = catalogue.filter { session.queue.results[$0] == nil && !session.queue.failed.contains($0) }.count
            Text("What are we building?").font(.system(size: 22, weight: .semibold))
            Text(!gathered ? "Looking through your tracks…"
                 : catalogue.isEmpty ? "I have no music to play with yet. Close this and drop a folder on the left first."
                 : "I have \(catalogue.count) of your tracks at hand\(reading > 0 ? " and I am still listening to \(reading)" : ""). Pick the styles you feel, then tell me about the night.")
                .font(.system(size: 13)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !styles.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 176), spacing: 8)], alignment: .leading, spacing: 8) {
                    ForEach(styles, id: \.name) { style in chip(style.name, count: style.count, on: picked.contains(style.name)) { toggle(style.name) } }
                }
            }
            if !catalogue.isEmpty { ideas }
        } else {
            Text("What should we change?").font(.system(size: 22, weight: .semibold))
            ideas
        }
    }

    private var ideas: some View {
        DJSetIdeas(ideas: chat.ideas[id], send: { text = $0; compose() }, edit: { text = $0; writing = true }).padding(.top, 4)
    }

    private func toggle(_ name: String) { if picked.remove(name) == nil { picked.insert(name) } }

    // MARK: Composer

    private func composer(_ set: DJLiveSet) -> some View {
        let ready = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (items.isEmpty && !picked.isEmpty)
        return VStack(alignment: .leading, spacing: 6) {
            if !items.isEmpty, work == nil, items.last?.kind != .choices { ideas.padding(.bottom, 4) }
            DJSetChatField(text: $text, prompt: prompt(set), working: work != nil, ready: ready, writing: $writing, send: compose) { chat.cancel(id) }
            if items.isEmpty {
                Text("Moca uses Claude: it reads your message and the track list (title, artist, tags, BPM, key, energy, length), never the audio.\(session.signals.astra ? " New tracks in the library are sent to GPT-6.3 Astra to be heard." : "")")
                    .font(.system(size: 11)).foregroundStyle(.secondary).padding(.leading, 14)
            }
        }
        .frame(maxWidth: 640).padding(.horizontal, 28).padding(.bottom, 16).padding(.top, 6)
    }

    private func prompt(_ set: DJLiveSet) -> String {
        set.order.isEmpty ? String(localized: "Length, key moments, songs you must hear, how it should end") : String(localized: "Ask for a change, or ask about the set")
    }

    private func compose() {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let chosen = items.isEmpty ? styles.map(\.name).filter(picked.contains) : []
        guard !words.isEmpty || !chosen.isEmpty else { return }
        send(([chosen.isEmpty ? nil : "Styles: " + chosen.joined(separator: ", ") + ".", words.isEmpty ? nil : words].compactMap { $0 }).joined(separator: " "))
    }

    private func send(_ message: String) {
        guard work == nil else { return }
        text = ""
        chat.send(message, to: id, session: session, library: library, play: play)
    }

    // MARK: The set, live

    private func title(_ url: URL) -> String { DJTrackName(url, title: session.queue.results[url]?.title, artist: nil).title }

    private func tracks(_ set: DJLiveSet, schedule: DJSetSchedule) -> some View {
        let last = items.last { $0.kind == .change }.flatMap { chat.changes[$0.id] }
        let touched = Set((last?.tracks.added ?? []) + (last?.tracks.moved ?? []))
        // Marking everything would say nothing.
        let marks = touched.count < set.order.count / 2 ? touched : []
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array((set.moments ?? []).enumerated()), id: \.element.id) { index, moment in
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 2).fill(MocaTheme.energy(moment.energy)).frame(width: 4, height: 14)
                        Text(moment.name).fontWeight(.semibold)
                    }
                    .padding(.horizontal, 14).padding(.top, index == 0 ? 12 : 16).padding(.bottom, 4)
                    ForEach(schedule.slots.filter { $0.moment == index }, id: \.url) { slot in
                        let info = session.queue.results[slot.url]
                        HStack(spacing: 8) {
                            Text(DJSetClock.text(slot.start, start: set.startsAt)).foregroundStyle(.secondary).frame(width: 36, alignment: .leading)
                            if set.anchor == slot.url { Image(systemName: "flag.fill").font(.system(size: 9)).foregroundStyle(.orange) }
                            HStack(spacing: 4) { Text(title(slot.url)).lineLimit(1); DJQualityMark(url: slot.url) }.frame(maxWidth: .infinity, alignment: .leading)
                            if let energy = signals.energy(slot.url, info) { EnergyCup(tenths: energy.tenths, height: 14) }
                            Text(info?.bpm.map(String.init) ?? "—").frame(width: 28, alignment: .trailing)
                            Text(info?.key ?? "—").frame(width: 30, alignment: .trailing)
                        }
                        .padding(.horizontal, 14).frame(height: 28)
                        .background(session.selection == slot.url ? Color.accentColor.opacity(0.19) : marks.contains(slot.url) ? MocaTheme.color(for: .perfect).opacity(0.14) : .clear)
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) { session.selection = slot.url; play(slot.url, nil) }
                        .simultaneousGesture(TapGesture().onEnded { session.selection = slot.url })
                    }
                }
            }
            .font(.system(size: 12).monospacedDigit()).padding(.bottom, 12)
        }
    }
}

private func chip(_ name: String, count: Int?, on: Bool, press: @escaping () -> Void) -> some View {
    Button(action: press) {
        HStack(spacing: 7) {
            Image(systemName: on ? "checkmark.circle.fill" : "circle").foregroundStyle(on ? Color.accentColor : .secondary)
            Text(name).lineLimit(1)
            Spacer(minLength: 4)
            if let count { Text("\(count)").monospacedDigit().foregroundStyle(.secondary) }
        }
        .font(.system(size: 12, weight: on ? .semibold : .regular))
        .padding(.horizontal, 10).frame(height: 32)
        .background(on ? Color.accentColor.opacity(0.2) : Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(on ? .isSelected : [])
}

/// A question from Moca with buttons.
private struct DJSetChoices: View {
    let item: DJSetChat.Item
    let enabled: Bool
    let answer: (String) -> Void
    @State private var picked = Set<String>()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(item.text).font(.system(size: 14))
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 176), spacing: 8)], alignment: .leading, spacing: 8) {
                ForEach(item.options ?? [], id: \.self) { option in
                    if item.several == true {
                        chip(option, count: nil, on: picked.contains(option)) { if picked.remove(option) == nil { picked.insert(option) } }
                    } else {
                        Button { answer(option) } label: { Text(option).lineLimit(2).frame(maxWidth: .infinity) }.controlSize(.large)
                    }
                }
            }
            if item.several == true, enabled {
                Button("Send") { answer((item.options ?? []).filter(picked.contains).joined(separator: ", ")) }.disabled(picked.isEmpty)
            }
        }
        .disabled(!enabled).opacity(enabled ? 1 : 0.55)
    }
}

/// Moca: the player's own glass inside a living drop of light. The colours always flow, slowly; a comet runs around
/// the rim while there is work. With Reduce Motion the light still changes, and nothing turns, bounces or grows.
struct MocaOrb: View {
    let size: CGFloat
    let busy: Bool
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        TimelineView(.animation(minimumInterval: busy ? 1 / 30 : 1 / 20, paused: false)) { time in
            let now = time.date.timeIntervalSinceReferenceDate
            let breath = still ? 0 : sin(now * 0.6)
            ZStack {
                MocaLight(now: now)
                Circle().strokeBorder(LinearGradient(colors: [.white.opacity(0.5), .white.opacity(0.12)], startPoint: .topLeading, endPoint: .bottomTrailing),
                                      lineWidth: max(0.75, size / 60))
                if busy {
                    Circle().trim(from: 0, to: 0.3)
                        .stroke(AngularGradient(colors: [.white.opacity(0), .white], center: .center, startAngle: .zero, endAngle: .degrees(108)),
                                style: StrokeStyle(lineWidth: max(1.5, size / 26), lineCap: .round))
                        .rotationEffect(.degrees(still ? 0 : (now * 220).truncatingRemainder(dividingBy: 360)))
                        .padding(max(1.5, size / 26) / 2)
                }
                VolumeFaceView(expression: busy && !still ? 0.22 + 0.13 * sin(now * 5) : 0.3, isDisabled: false, isSleeping: false, isAngry: false, showsArms: false)
                    .frame(width: VolumeFaceView.preferredWidth, height: VolumeFaceView.preferredHeight)
                    // The glass hangs a little up and left in its own frame.
                    .offset(x: 1, y: 2.2)
                    .scaleEffect(size / 56 * 1.06)
                    .frame(width: size, height: size)
            }
            .frame(width: size, height: size)
            .scaleEffect(1 + 0.01 * breath)
            .shadow(color: Color(red: 0.36, green: 0.32, blue: 1).opacity(0.36 + 0.07 * breath), radius: size * 0.14)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// The light inside the orb at one moment. Wide, soft pools of blue and violet drift and change shape like ink in
/// still water: each path mixes waves of 25 to 70 seconds, so nothing circles, repeats or turns at once.
struct MocaLight: View {
    let now: Double

    nonisolated private struct Pool { let color: Color, strength: Double, home: CGPoint, reach: Double, size: Double, seed: Double }
    nonisolated private static let pools = [
        Pool(color: Color(red: 0.13, green: 0.40, blue: 1.00), strength: 0.90, home: CGPoint(x: 0.30, y: 0.66), reach: 0.24, size: 0.74, seed: 0.0),
        Pool(color: Color(red: 0.55, green: 0.24, blue: 0.98), strength: 0.85, home: CGPoint(x: 0.70, y: 0.38), reach: 0.24, size: 0.72, seed: 11.3),
        Pool(color: Color(red: 0.36, green: 0.68, blue: 1.00), strength: 0.55, home: CGPoint(x: 0.64, y: 0.80), reach: 0.28, size: 0.56, seed: 23.9),
        Pool(color: Color(red: 0.76, green: 0.54, blue: 1.00), strength: 0.50, home: CGPoint(x: 0.34, y: 0.24), reach: 0.28, size: 0.54, seed: 37.1)
    ]
    /// Falls away like light, with no visible edge.
    nonisolated private static let falloff: [(at: Double, share: Double)] = [(0, 1), (0.2, 0.88), (0.4, 0.6), (0.6, 0.29), (0.8, 0.08), (1, 0)]

    /// A slow wander between -1 and 1.
    nonisolated private static func drift(_ now: Double, _ seed: Double) -> Double {
        0.55 * sin(now * 0.25 + seed) + 0.30 * sin(now * 0.155 + seed * 1.7) + 0.15 * sin(now * 0.093 + seed * 2.9)
    }

    var body: some View {
        let now = now
        Canvas { context, box in
            let rect = CGRect(origin: .zero, size: box), side = box.width
            func light(_ color: Color, _ strength: Double) -> Gradient {
                Gradient(stops: Self.falloff.map { .init(color: color.opacity(strength * $0.share), location: $0.at) })
            }
            func pool(_ color: Color, _ strength: Double, _ center: CGPoint, _ radius: Double, stretch: Double = 1, angle: Double = 0) {
                var layer = context
                layer.translateBy(x: side * center.x, y: side * center.y)
                layer.rotate(by: .radians(angle))
                layer.scaleBy(x: stretch, y: 1 / stretch)
                layer.fill(Path(CGRect(x: -side * 2, y: -side * 2, width: side * 4, height: side * 4)),
                           with: .radialGradient(light(color, strength), center: .zero, startRadius: 0, endRadius: side * radius))
            }
            context.clip(to: Path(ellipseIn: rect))
            context.fill(Path(rect), with: .linearGradient(Gradient(colors: [Color(red: 0.25, green: 0.13, blue: 0.68), Color(red: 0.09, green: 0.17, blue: 0.66)]),
                                                           startPoint: .zero, endPoint: CGPoint(x: side, y: side)))
            for item in Self.pools {
                pool(item.color, item.strength,
                     CGPoint(x: item.home.x + item.reach * Self.drift(now, item.seed), y: item.home.y + item.reach * Self.drift(now * 0.87, item.seed + 5.2)),
                     item.size * (1 + 0.12 * Self.drift(now, item.seed + 9.4)),
                     stretch: 1 + 0.28 * Self.drift(now * 0.8, item.seed + 3.1), angle: 0.9 * Self.drift(now * 0.7, item.seed + 7.7))
            }
            // Darker in the middle, so the glass stays readable on any colour.
            pool(.black, 0.24, CGPoint(x: 0.5, y: 0.5), 0.52)
            // The light on top that makes it a sphere.
            pool(.white, 0.26, CGPoint(x: 0.34, y: 0.10), 0.42)
        }
    }
}

struct MocaProgress: View {
    let work: DJSetChat.Work

    var body: some View {
        TimelineView(.periodic(from: work.since, by: 1)) { time in
            HStack(spacing: 7) {
                ProgressView().controlSize(.small)
                Text("\(work.step)… \(max(0, Int(time.date.timeIntervalSince(work.since))))s").monospacedDigit()
            }
            .font(.system(size: 12)).foregroundStyle(.secondary)
        }
    }
}

/// Things to ask for, written by Moca about this very set. A click sends the words.
struct DJSetIdeas: View {
    let ideas: DJSetChat.Ideas?
    let send: (String) -> Void
    /// Puts the words in the field, to change them first.
    let edit: (String) -> Void
    @State private var near: String?
    @State private var dim = false
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let list = ideas?.list {
                ForEach(list, id: \.self) { idea in
                    Button { send(idea) } label: {
                        row { Text(idea).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading) }
                            .background(Color.primary.opacity(near == idea ? 0.13 : 0.06), in: RoundedRectangle(cornerRadius: 10))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { over in if over { near = idea } else if near == idea { near = nil } }
                    .help("Sends this to Moca. You can undo what it changes.")
                    .contextMenu { Button("Edit before Sending") { edit(idea) } }
                    .accessibilityAction(named: "Edit before sending") { edit(idea) }
                }
            } else {
                ForEach([0.82, 0.64, 0.74], id: \.self) { width in
                    row { GeometryReader { box in Capsule().fill(Color.primary.opacity(0.14)).frame(width: box.size.width * width, height: 8).frame(maxHeight: .infinity) } }
                        .frame(height: 31)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
                }
                .opacity(dim ? 0.5 : 1)
                .animation(still ? nil : .easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: dim)
                .onAppear { dim = !still }
                .accessibilityElement(children: .ignore).accessibilityLabel("Moca is thinking of ideas")
            }
        }
        .font(.system(size: 12.5)).multilineTextAlignment(.leading)
    }

    private func row<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "sparkle").font(.system(size: 10, weight: .semibold))
                .foregroundStyle(LinearGradient(colors: [Color(red: 0.45, green: 0.66, blue: 1), Color(red: 0.74, green: 0.52, blue: 1)], startPoint: .topLeading, endPoint: .bottomTrailing))
            content()
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
    }
}

/// One step of the conversation, the same in the full chat and in the small one.
struct DJSetChatRow: View {
    let item: DJSetChat.Item
    @ObservedObject var chat: DJSetChat
    let library: DJLiveSetStore
    let set: DJLiveSet
    let send: (String) -> Void

    private var idle: Bool { chat.working[self.set.id] == nil }

    var body: some View {
        switch item.kind {
        case .artist:
            HStack {
                Spacer(minLength: 40)
                Text(item.text).font(.system(size: 13)).textSelection(.enabled)
                    .padding(.horizontal, 13).padding(.vertical, 9)
                    .background(Color.accentColor.opacity(0.28), in: RoundedRectangle(cornerRadius: 14))
            }
        case .copinho:
            Text(item.text).font(.system(size: 13.5)).lineSpacing(3).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .action:
            HStack(spacing: 8) {
                Image(systemName: item.icon ?? "checkmark").font(.system(size: 10, weight: .semibold)).frame(width: 16)
                Text(item.text).lineLimit(2)
            }
            .font(.system(size: 12)).foregroundStyle(.secondary)
        case .change:
            HStack(spacing: 10) {
                Label(item.text, systemImage: "checkmark.circle.fill").foregroundColor(MocaTheme.color(for: .perfect))
                if let change = chat.changes[item.id], change.after == self.set, idle {
                    Button("Undo") { chat.undo(item.id, in: library) }.controlSize(.small)
                }
            }
            .font(.system(size: 12))
        case .choices: DJSetChoices(item: item, enabled: item.answered != true && idle, answer: send)
        case .problem:
            VStack(alignment: .leading, spacing: 8) {
                Label(item.text, systemImage: "exclamationmark.triangle.fill").font(.system(size: 13)).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                if idle, chat.items[self.set.id]?.last?.id == item.id {
                    Button("Try Again") { if let text = chat.rewind(self.set.id) { send(text) } }
                }
            }
        }
    }
}

/// Where the artist writes: Return sends, and the button stops the work while there is any.
struct DJSetChatField: View {
    @Binding var text: String
    let prompt: String
    let working: Bool
    let ready: Bool
    let writing: FocusState<Bool>.Binding
    let send: () -> Void
    let stop: () -> Void

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            Group {
                if #available(macOS 13, *) { TextField(prompt, text: $text, axis: .vertical).lineLimit(1...6) }
                else { TextField(prompt, text: $text) }
            }
            .textFieldStyle(.plain).font(.system(size: 14)).focused(writing).onSubmit(send)
            .padding(.vertical, 5)
            if working {
                Button(action: stop) { Image(systemName: "stop.circle.fill").font(.system(size: 24)) }
                    .buttonStyle(.plain).foregroundStyle(.primary).accessibilityLabel("Stop")
            } else {
                Button(action: send) { Image(systemName: "arrow.up.circle.fill").font(.system(size: 24)) }
                    .buttonStyle(.plain).foregroundStyle(ready ? Color.accentColor : .secondary).disabled(!ready)
                    .accessibilityLabel("Send")
            }
        }
        .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 6)
        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(writing.wrappedValue ? Color.accentColor.opacity(0.8) : Color.primary.opacity(0.12)))
    }
}

/// Moca in the corner of the set. A click opens a small panel to ask for something, with the set still in
/// view; the last answer and its Undo stay there, and the whole conversation is one more click away.
struct DJSetMoca: View {
    @ObservedObject var chat: DJSetChat
    let library: DJLiveSetStore
    let set: DJLiveSet
    let send: (String) -> Void
    let expand: () -> Void
    /// Asks for ideas about the set as it is now.
    let think: () -> Void

    @State private var open = false
    @State private var near = false
    @State private var text = ""
    @State private var seen = 0
    @FocusState private var writing: Bool
    @Environment(\.accessibilityReduceMotion) private var still

    private var id: UUID { self.set.id }
    private var work: DJSetChat.Work? { chat.working[id] }
    /// What was last asked and everything that followed.
    private var recent: [DJSetChat.Item] {
        let items = chat.items[id] ?? []
        return items.lastIndex { $0.kind == .artist }.map { Array(items[$0...]) } ?? []
    }

    var body: some View {
        Group { if open { panel } else { button } }
            .padding(14)
            .onChange(of: chat.items[id]?.count ?? 0) { count in if open { seen = count } }
            .onAppear { seen = chat.items[id]?.count ?? 0 }
    }

    private func show(_ value: Bool) {
        withAnimation(still ? nil : .easeOut(duration: 0.18)) { open = value }
        seen = chat.items[id]?.count ?? 0
        // The field exists only after the panel is drawn.
        if value { think() }
        if value { DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { writing = true } }
    }

    private var button: some View {
        Button { show(true) } label: {
            HStack(spacing: 10) {
                if let work {
                    MocaProgress(work: work).padding(.horizontal, 12).frame(height: 30)
                        .background(Color.tone(0.2), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.16)))
                }
                MocaOrb(size: 56, busy: work != nil)
                    .overlay(alignment: .topTrailing) {
                        if work == nil, (chat.items[id]?.count ?? 0) > seen {
                            Circle().fill(Color.accentColor).overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
                                .frame(width: 13, height: 13).accessibilityLabel("New answer")
                        }
                    }
                    .shadow(color: Color(red: 0.36, green: 0.34, blue: 1).opacity(near ? 0.75 : 0.45), radius: near ? 16 : 11)
                    .shadow(color: .black.opacity(0.35), radius: 5, y: 3)
                    .scaleEffect(near && !still ? 1.06 : 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { over in withAnimation(still ? nil : .easeOut(duration: 0.18)) { near = over } }
        .help("Ask Moca")
        .accessibilityLabel("Ask Moca for a change")
        .transition(.opacity)
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                MocaOrb(size: 28, busy: work != nil)
                Text("Moca").font(.system(size: 13, weight: .semibold))
                Spacer()
                icon("gearshape", "Settings") { TabStore.shared.openSettings(.analysis) }
                icon("arrow.up.left.and.arrow.down.right", "Open the whole conversation") { show(false); expand() }
                icon("xmark", "Close") { show(false) }
            }
            if !recent.isEmpty || work != nil {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 9) {
                            ForEach(recent) { DJSetChatRow(item: $0, chat: chat, library: library, set: self.set, send: send) }
                            if let work { MocaProgress(work: work) }
                            Color.clear.frame(height: 1).id("end")
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: min(180, 60 + CGFloat(recent.count) * 32))
                    .onAppear { proxy.scrollTo("end", anchor: .bottom) }
                    .onChange(of: recent) { _ in proxy.scrollTo("end", anchor: .bottom) }
                }
            }
            // A question from Moca is answered first.
            if work == nil, recent.last?.kind != .choices { DJSetIdeas(ideas: chat.ideas[id], send: send, edit: { text = $0; writing = true }) }
            DJSetChatField(text: $text, prompt: self.set.order.isEmpty ? String(localized: "Describe the night") : String(localized: "Ask for a change"), working: work != nil,
                           ready: !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, writing: $writing, send: submit) { chat.cancel(id) }
        }
        .padding(12)
        .frame(width: 380)
        .mocaGlass(radius: 20)
        .shadow(color: .black.opacity(0.45), radius: 16, y: 6)
        .onExitCommand { show(false) }
        .transition(.opacity)
    }

    private func icon(_ name: String, _ label: LocalizedStringKey, press: @escaping () -> Void) -> some View {
        Button(action: press) { Image(systemName: name).font(.system(size: 11, weight: .semibold)).frame(width: 26, height: 26).contentShape(Rectangle()) }
            .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel(label)
    }

    private func submit() {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, work == nil else { return }
        text = ""
        send(words)
    }
}
