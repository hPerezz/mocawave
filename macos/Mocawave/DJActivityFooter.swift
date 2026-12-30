import SwiftUI

/// One compact row right above the total of the page. Open it to see concurrent work and full messages.
struct DJActivityFooter: View {
    @ObservedObject var session: DJBrowserSession
    @ObservedObject var job: DJDestinationExport
    @State private var expanded = false
    @State private var dismissedFailures: Set<URL> = []

    private struct Activity: Identifiable {
        let id, icon, title: String
        var detail = ""
        var tint: Color = .accentColor
        var busy = false
        var done = 0
        var total = 0
        /// The whole job, when it has several steps.
        var fraction: Double?
        var dismiss: (() -> Void)?
    }

    private var activities: [Activity] {
        var rows: [Activity] = []
        let queue = session.queue, signals = session.signals
        if job.showNotice {
            if job.running {
                rows.append(Activity(id: "export", icon: "square.and.arrow.up", title: job.doing,
                                     detail: "\(job.playlistNames) → \(job.place)", busy: true, fraction: job.progress.fraction))
            } else if job.receipt != nil {
                rows.append(Activity(id: "export", icon: "checkmark.circle.fill", title: job.outcome,
                                     detail: "\(job.tally). \(job.next)", tint: .green, dismiss: job.dismissNotice))
            } else if let problem = job.problem {
                rows.append(Activity(id: "export", icon: "exclamationmark.triangle.fill",
                                     title: job.cancelled ? String(localized: "Export cancelled") : String(localized: "Export not completed"),
                                     detail: job.cancelled ? "" : problem, tint: .orange, dismiss: job.dismissNotice))
            }
        }
        if session.importsInProgress > 0 || !session.scanning.isEmpty {
            rows.append(Activity(id: "import", icon: "folder.badge.plus", title: String(localized: "Importing…"),
                                 detail: session.scanning.first?.lastPathComponent ?? "", busy: true))
        }
        if !queue.pending.isEmpty {
            rows.append(Activity(id: "read", icon: "waveform", title: String(localized: "Reading track info"),
                                 detail: queue.active.map(session.title) ?? "", busy: true,
                                 done: queue.batchTotal - queue.pending.count, total: queue.batchTotal))
        }
        if let problem = signals.hearProblem {
            rows.append(Activity(id: "listen", icon: "exclamationmark.triangle.fill",
                                 title: String(localized: "Listening interrupted"), detail: problem.message, tint: .orange))
        } else if signals.waiting > 0 {
            let left = signals.waiting
            let title: String
            switch signals.rest.reason {
            case .paused: title = String(localized: "Paused · \(left) left")
            case .battery: title = String(localized: "On battery · \(left) left")
            case nil: title = String(localized: "Listening to \(left) more…")
            }
            var tracks = signals.listeningTracks
            if let label = signals.labellingTrack, !tracks.contains(label) { tracks.append(label) }
            rows.append(Activity(id: "listen", icon: "ear", title: title, detail: tracks.map(session.title).joined(separator: " · "),
                                 busy: signals.rest.reason == nil))
        }
        if let work = signals.parting {
            rows.append(Activity(id: "parts", icon: "waveform", title: String(localized: "Finding voices and solos"),
                                 detail: work.problem?.message ?? "", tint: work.problem == nil ? .accentColor : .orange,
                                 busy: work.problem == nil, done: work.done, total: work.total))
        }
        if let feedback = session.importFeedback {
            rows.append(Activity(id: "libraryImportFeedback", icon: "info.circle", title: feedback,
                                 dismiss: { session.importFeedback = nil }))
        }
        if session.bookmarkError {
            rows.append(Activity(id: "bookmarks", icon: "exclamationmark.triangle.fill",
                                 title: String(localized: "Some items could not be saved for the next session."),
                                 tint: .orange, dismiss: { session.bookmarkError = false }))
        }
        if !queue.failed.isEmpty && queue.failed != dismissedFailures {
            rows.append(Activity(id: "unreadable", icon: "exclamationmark.triangle.fill",
                                 title: String(localized: "\(queue.failed.count) tracks could not be read"),
                                 detail: queue.failed.prefix(5).map(\.lastPathComponent).joined(separator: " · "),
                                 tint: .orange, dismiss: { dismissedFailures = queue.failed }))
        }
        return rows
    }

    var body: some View {
        let rows = activities
        if let first = rows.first {
            HStack(spacing: 10) {
                GeometryReader { space in
                    Button { expanded.toggle() } label: {
                        HStack(spacing: 9) {
                            mark(first)
                            Text(verbatim: first.title).fontWeight(.medium).monospacedDigit().layoutPriority(1)
                            if !first.detail.isEmpty { Text(verbatim: first.detail).foregroundStyle(.secondary) }
                            Spacer(minLength: 0)
                            if first.busy {
                                meter(first).frame(width: max(100, min(220, space.size.width * 0.26)))
                            }
                            if rows.count > 1 {
                                Text(verbatim: "+\(rows.count - 1)").fontWeight(.medium)
                                    .padding(.horizontal, 6).padding(.vertical, 2).background(.primary.opacity(0.1), in: Capsule())
                            }
                            Image(systemName: "chevron.up").font(.caption).foregroundStyle(.secondary)
                        }
                        .lineLimit(1).frame(maxHeight: .infinity).contentShape(Rectangle())
                    }
                    .tip("Show activity").accessibilityIdentifier(first.id)
                    .popover(isPresented: $expanded, arrowEdge: .top) { details(rows) }
                }
                controls(first)
            }
            .buttonStyle(.plain).font(.system(size: 12))
            .padding(.horizontal, 18).frame(height: 38)
            .background(.primary.opacity(0.035))
            .overlay(alignment: .top) { Divider() }
            .onDisappear { expanded = false }
            .onChange(of: job.running) { running in
                guard !running, job.showNotice else { return }
                NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: rows.first?.title ?? "", .priority: NSAccessibilityPriorityLevel.high.rawValue])
            }
        }
    }

    @ViewBuilder private func mark(_ row: Activity) -> some View {
        if row.id == "export" { DJExportMark(job: job) } else { Image(systemName: row.icon).foregroundStyle(row.tint).accessibilityHidden(true) }
    }

    private func meter(_ row: Activity) -> DJActivityMeter { row.fraction.map { DJActivityMeter(fraction: $0) } ?? DJActivityMeter(done: row.done, total: row.total) }

    @ViewBuilder private func controls(_ row: Activity) -> some View {
        if row.id == "export" { DJExportFollowUp(job: job).fixedSize() }
        if row.id == "libraryImportFeedback", let undo = session.takeBack {
            Button("Undo", action: undo).buttonStyle(.link)
        }
        if let dismiss = row.dismiss {
            Button(action: dismiss) { Image(systemName: "xmark").frame(width: 18, height: 22) }
                .buttonStyle(.plain).tip("Dismiss").accessibilityLabel("Dismiss")
        }
    }

    private func details(_ rows: [Activity]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Activity").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(rows) { row in
                        Divider()
                        HStack(alignment: .top) {
                            mark(row)
                            VStack(alignment: .leading, spacing: 6) {
                                Text(verbatim: row.title).fontWeight(.medium)
                                if !row.detail.isEmpty { Text(verbatim: row.detail).foregroundStyle(.secondary).textSelection(.enabled) }
                                if row.busy { meter(row) }
                                if row.id == "export", job.running {
                                    Text("Keep rekordbox closed until the export finishes.").foregroundStyle(.secondary)
                                }
                                if row.id == "listen" || row.id == "read" {
                                    Button("Not analyzed") { expanded = false; session.openNotAnalyzed() }.buttonStyle(.link)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            controls(row)
                        }
                    }
                }
            }
            .frame(height: min(320, CGFloat(rows.count) * 114))
        }
        .font(.callout).padding(14).frame(width: 380)
    }
}
