import SwiftUI

/// Tick or untick any tag of a track. The artist's choice wins over every source from then on.
struct DJTagMenu: View {
    let session: DJBrowserSession
    let url: URL

    var body: some View {
        let mine = Set(session.signals.tags(url, session.queue.results[url]).all)
        Menu("Tags") {
            ForEach(DJTag.Group.allCases, id: \.self) { group in
                Menu(group.rawValue) {
                    ForEach(DJTag.all(group), id: \.self) { tag in
                        Button((mine.contains(tag) ? "✓ " : "") + tag) { session.setTags([tag], !mine.contains(tag), on: [url]) }
                    }
                }
            }
        }
    }
}

/// How far the listening is, what stopped it, and the way to a better ear.
struct DJListening: View {
    @ObservedObject var session: DJBrowserSession
    @ObservedObject var signals: DJSignalQueue

    private var quick: [URL] { session.allTracks.filter { signals.heard[$0].map { $0.by != "astra" } ?? signals.held } }

    /// 20 audio tokens a second, and about three cents of thinking and writing.
    private func price(_ tracks: [URL]) -> String {
        let seconds = tracks.reduce(0) { $0 + (session.queue.results[$1]?.duration ?? 360) }
        return String(format: "US$ %.0f", max(1, seconds * 20 * 8 / 1e6 + Double(tracks.count) * 0.03))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let problem = signals.hearProblem {
                DJListenProblem(problem: problem) { signals.retryHearing(session.allTracks, metadata: session.queue.results) }
                    .task(id: problem.until) {
                        // The plan comes back by itself, and so does Moca. Small steps, because the Mac may sleep meanwhile.
                        guard problem.isPlanLimit, let until = problem.until else { return }
                        while Date() < until.addingTimeInterval(60) {
                            do { try await Task.sleep(nanoseconds: 60_000_000_000) } catch { return }
                        }
                        signals.retryHearing(session.allTracks, metadata: session.queue.results)
                    }
            } else if signals.waiting > 0 {
                EmptyView()   // DJListeningMark
            } else if signals.parting != nil {
                DJPartsButton(session: session, signals: signals, tracks: [])
            } else if signals.astra, !quick.isEmpty {
                Button("Listen to \(quick.count) with Astra") { signals.hear(quick, again: true, metadata: session.queue.results) }
                    .controlSize(.small)
                    .tip(signals.onPlan ? Text("GPT-6.3 Astra hears each track from start to end. The audio goes to OpenAI, on your ChatGPT plan.")
                          : Text("GPT-6.3 Astra hears each track from start to end. The audio goes to OpenAI. About \(price(quick)) on your key."))
            }
        }
        .font(.caption).padding(.horizontal, 10)
    }
}

/// How many tracks are still to be heard, in the space the last line of the menu leaves. The words are in the tooltip.
struct DJListeningMark: View {
    @ObservedObject var signals: DJSignalQueue
    /// Files whose key and tempo are still being read.
    let reading: Int
    let show: () -> Void

    private var left: Int { max(signals.waiting, reading) }

    private var words: Text {
        switch signals.rest.reason {
        case .paused: return Text("Paused · \(left) left")
        case .battery: return Text("On battery · \(left) left")
        case nil: return Text("Listening to \(left) more…")
        }
    }

    var body: some View {
        if left > 0, signals.hearProblem == nil {
            let rests = signals.rest.reason != nil, label: LocalizedStringKey = rests ? "Go on listening" : "Pause listening"
            HStack(spacing: 0) {
                Button(action: show) { HStack(spacing: 4) {
                    Image(systemName: "ear")
                    Text(verbatim: "\(left)").monospacedDigit()
                }
                .font(.system(size: 11)).opacity(rests ? 0.6 : 1).frame(height: DJSidebarRow.height).contentShape(Rectangle()) }
                .buttonStyle(.plain).tip(words).accessibilityLabel(words)
                Button { rests ? signals.rest.goOn() : signals.rest.pause() } label: {
                    Image(systemName: rests ? "play.fill" : "pause.fill").font(.system(size: 9)).frame(width: 26, height: DJSidebarRow.height).contentShape(Rectangle())
                }
                .buttonStyle(.plain).tip(label).accessibilityLabel(label)
            }
            .foregroundColor(.secondary)
        }
    }
}

/// Why nobody is listening now, and what to do. A plan that ran out is a wait, not a fault, so it does not look like one.
struct DJListenProblem: View {
    let problem: DJSetAgent.Problem
    var retry: (() -> Void)?

    /// "today at 14:00", "Friday 14:00", "2 Jan, 14:00".
    static func moment(_ date: Date, now: Date = Date()) -> String {
        let words = DateFormatter(), days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: now), to: date).day ?? 0
        words.locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
        if days < 2 {
            words.dateStyle = .medium
            words.timeStyle = .short
            words.doesRelativeDateFormatting = true
        } else { words.setLocalizedDateFormatFromTemplate(days < 7 ? "EEEEjmm" : "dMMMjmm") }
        let said = words.string(from: date)
        return days < 2 ? said.prefix(1).lowercased() + said.dropFirst() : said   // it goes in the middle of a sentence
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if problem.isPlanLimit {
                Label("ChatGPT limit reached", systemImage: "hourglass").font(.system(size: 11, weight: .semibold))
                Group {
                    if let until = problem.until { Text("Moca goes on by itself: \(Self.moment(until)). Nothing was charged.") }
                    else { Text("Try again later. Nothing was charged.") }
                }
                .foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Label { Text(problem.message).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "exclamationmark.triangle.fill") }
                    .foregroundColor(.orange)
            }
            HStack {
                if let retry { Button("Try Again", action: retry) }
                Button("Settings") { TabStore.shared.openSettings(.ai) }
            }
            .controlSize(.small)
        }
        .accessibilityElement(children: .contain)
    }
}

private struct DJHeardKey: EnvironmentKey { static let defaultValue: [URL: DJHeard] = [:] }

extension EnvironmentValues {
    /// Notes by track, for the parts of the window that know nothing about the library.
    var heardTracks: [URL: DJHeard] {
        get { self[DJHeardKey.self] }
        set { self[DJHeardKey.self] = newValue }
    }
}

/// Turns a track down for sets, or takes it back. It stays in the library.
struct DJAvoidButton: View {
    @ObservedObject var signals: DJSignalQueue
    let url: URL

    var body: some View {
        if signals.avoids(url) { Button("Suggest for Sets Again") { signals.avoid([url], false) } }
        else { Button("Don’t Suggest for Sets") { signals.avoid([url]) } }
    }
}

/// Finds when voices and solos play, for the cues and for the mixes. Says the price first, then how far it is.
struct DJPartsButton: View {
    @ObservedObject var session: DJBrowserSession
    @ObservedObject var signals: DJSignalQueue
    let tracks: [URL]

    /// 20 audio tokens a second, and under two cents of thinking and writing.
    private func price(_ tracks: [URL]) -> String {
        let seconds = tracks.reduce(0) { $0 + (session.queue.results[$1]?.duration ?? 360) }
        return String(format: "US$ %.2f", seconds * 20 * 8 / 1e6 + Double(tracks.count) * 0.015)
    }

    var body: some View {
        let missing = signals.unheardParts(tracks)
        VStack(alignment: .leading, spacing: 4) {
            if let work = signals.parting {
                if let problem = work.problem {
                    HStack(alignment: .top) {
                        DJListenProblem(problem: problem, retry: missing.isEmpty ? nil : { signals.stopParts(); signals.findParts(tracks) })
                        Spacer(minLength: 4)
                        Button("Close") { signals.stopParts() }.controlSize(.small)
                    }
                } else {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Finding voices and solos · \(work.done) of \(work.total)")
                        Spacer(minLength: 4)
                        Button("Stop") { signals.stopParts() }.controlSize(.small)
                    }
                }
            } else if !missing.isEmpty {
                HStack(spacing: 8) {
                    Text("\(missing.count) without voice and solo cues").foregroundColor(.secondary)
                    Spacer(minLength: 4)
                    if signals.astra {
                        Button { signals.findParts(tracks) } label: { signals.onPlan ? Text("Find") : Text("Find · \(price(missing))") }
                            .tip(signals.onPlan ? Text("GPT-6.3 Astra hears each track from start to end. The audio goes to OpenAI, on your ChatGPT plan.")
                                  : Text("GPT-6.3 Astra hears each track from start to end. The audio goes to OpenAI, on your key."))
                    } else {
                        Button("Choose Astra") { TabStore.shared.openSettings(.ai) }
                    }
                }
                .controlSize(.small)
            }
        }
    }
}

/// What is being done now and for how long.
struct DJWorking: View {
    let since: Date
    let step: String

    var body: some View {
        TimelineView(.periodic(from: since, by: 1)) { time in
            HStack(spacing: 7) {
                ProgressView().controlSize(.small)
                Text("\(step)… \(max(0, Int(time.date.timeIntervalSince(since))))s").monospacedDigit()
            }
            .font(.system(size: 12)).foregroundStyle(.secondary)
        }
    }
}
