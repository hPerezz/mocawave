#if MOCA_LIVE_DEV
import SwiftUI
import Darwin

/// Capture the musical context when opening the form, before the transport advances.
enum ReviewPart: String, CaseIterable, Identifiable {
    case bass, drums

    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

struct ReviewAnchor: Identifiable {
    let id = UUID()
    let source: URL
    let seconds: Double
    let selection: Range<Double>?
    let guide: URL?
    let guideVersion: Int?
    let availableParts: [ReviewPart]
    let bpm: Double?
    let bars: String?

    init(source: URL, seconds: Double, selection: Range<Double>?, duration: Double,
         guide: URL?, grid: BeatGrid?, guideVersion: Int? = nil, availableParts: [ReviewPart] = []) {
        self.source = source
        self.seconds = seconds
        self.guide = guide
        self.guideVersion = guideVersion
        self.availableParts = guide == nil ? [] : availableParts
        self.bpm = grid?.bpm
        if let range = selection, duration > 0, range.lowerBound >= 0, range.upperBound <= 1, !range.isEmpty {
            self.selection = range.lowerBound * duration ..< range.upperBound * duration
        } else {
            self.selection = nil
        }
        if let grid, grid.bpm.isFinite, grid.bpm > 0, seconds.isFinite {
            let first = grid.displayBar(at: self.selection?.lowerBound ?? seconds)
            let last = self.selection.map { grid.displayBar(at: max($0.lowerBound, $0.upperBound - 0.002)) } ?? first
            bars = first == last ? "Bar \(first)" : "Bars \(first)–\(last)"
        } else { bars = nil }
    }

    init(source: URL, seconds: Double, selection: Range<Double>?, duration: Double,
         guideSet: MidiSet?, grid: BeatGrid?) {
        self.init(source: source, seconds: seconds, selection: selection, duration: duration,
                  guide: guideSet?.directory, grid: grid, guideVersion: guideSet?.manifest.version,
                  availableParts: ReviewPart.allCases.filter { guideSet?.midiURL(for: $0.rawValue) != nil })
    }

    var guideLabel: String {
        switch guideVersion {
        case 26: return "Studio 26 · MIDI + DNA"
        case 24: return "Lab 24 · Baseline"
        case 25: return "Lab 25 · Revised + vocal bends"
        default: return guide == nil ? "No active MIDI guide" : "Legacy · Track MIDI"
        }
    }

    var timeLabel: String {
        func stamp(_ t: Double) -> String {
            let tenths = Int((max(0,t) * 10).rounded())
            return String(format: "%02d:%02d.%d", tenths / 600, tenths / 10 % 60, tenths % 10)
        }
        if let selection { return stamp(selection.lowerBound) + " – " + stamp(selection.upperBound) }
        return stamp(seconds)
    }

    static func valid(_ note: String) -> Bool {
        !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && note.count <= 2000
    }

    /// The sandbox can expose Music through a container symlink. Resolve only that
    /// root so the review consumer outside the sandbox receives the same path.
    private static func reviewPath(_ url: URL, musicRoot: URL?) -> String {
        let path = url.path
        guard let musicRoot else { return path }
        let rootPath = musicRoot.path
        guard path == rootPath || path.hasPrefix(rootPath + "/"),
              let canonicalRoot = realpath(rootPath, nil) else { return path }
        defer { free(canonicalRoot) }
        return String(cString: canonicalRoot) + path.dropFirst(rootPath.count)
    }

    func save(_ note: String, part: ReviewPart? = nil, in directory: URL,
              musicRoot: URL? = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first) throws -> URL {
        guard Self.valid(note), part.map(availableParts.contains) ?? true else { throw CocoaError(.fileWriteInvalidFileName) }
        let requestID = UUID().uuidString
        var data: [String: Any] = ["id": requestID, "source": Self.reviewPath(source, musicRoot: musicRoot),
            "note": note.trimmingCharacters(in: .whitespacesAndNewlines),
            "seconds": seconds, "created": ISO8601DateFormatter().string(from: Date())]
        if let selection { data["rangeSeconds"] = [selection.lowerBound, selection.upperBound] }
        if let guide { data["guide"] = Self.reviewPath(guide, musicRoot: musicRoot) }
        if let part { data["part"] = part.rawValue }
        if let bpm { data["bpm"] = bpm }
        if let bars { data["bars"] = bars }
        let bytes = try JSONSerialization.data(withJSONObject: data, options: [.prettyPrinted, .sortedKeys])
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent(requestID + ".json")
        try bytes.write(to: file, options: .atomic)
        return file
    }
}

struct ReviewForm: View {
    let anchor: ReviewAnchor
    let directory: URL
    @Binding var note: String
    @State private var part: ReviewPart?
    @State private var receipt: URL?
    @State private var failure: String?
    @FocusState private var editing: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Ask Brisa", systemImage: "waveform").font(.headline)
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark").frame(width: 20, height: 20) }
                    .buttonStyle(.plain).accessibilityLabel("Close")
            }
            Text(anchor.source.deletingPathExtension().lastPathComponent)
                .font(.system(size: 14, weight: .semibold)).lineLimit(1).truncationMode(.middle)
            HStack(spacing: 7) {
                Image(systemName: anchor.selection == nil ? "pin.fill" : "repeat")
                Text(anchor.timeLabel)
                Spacer()
                if let bars = anchor.bars { Text(bars) }
            }
            .font(.system(size: 11, weight: .medium, design: .monospaced))
            .foregroundColor(MocaTheme.Stem.bass)
            .padding(9).background(RoundedRectangle(cornerRadius: 6).fill(MocaTheme.Stem.bass.opacity(0.10)))
            Label(anchor.guideLabel, systemImage: "music.note.list")
                .font(.caption).foregroundColor(.secondary)
            if let receipt {
                Label("Queued on this Mac", systemImage: "checkmark.circle.fill").foregroundColor(.mint)
                Text("Brisa can review this request during the next active session.").foregroundColor(.secondary)
                HStack {
                    Button("Show request") { NSWorkspace.shared.activateFileViewerSelecting([receipt]) }
                    Spacer()
                    Button("Done") { dismiss() }.buttonStyle(.borderedProminent)
                }
            } else {
                Picker("Part", selection: $part) {
                    Text("General").tag(nil as ReviewPart?)
                    ForEach(anchor.availableParts) { choice in
                        Text(choice.title).tag(Optional(choice))
                    }
                }.pickerStyle(.segmented)
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $note).font(.body).focused($editing).frame(height: 76)
                    if note.isEmpty {
                        Text("What should I check in this passage?")
                            .foregroundColor(.secondary).padding(.horizontal, 5).allowsHitTesting(false)
                    }
                }
                .padding(6).background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                if let failure { Text(failure).foregroundColor(.orange) }
                HStack {
                    Text("Local queue · next active session").foregroundColor(.secondary)
                    Spacer()
                    Text("\(note.count)/2000").monospacedDigit()
                        .foregroundColor(note.count > 2000 ? .orange : .secondary)
                }.font(.caption)
                HStack {
                    Button("Show queue") { NSWorkspace.shared.open(directory) }
                        .disabled(!FileManager.default.fileExists(atPath: directory.path))
                    Spacer()
                    Button("Queue review") {
                        do {
                            receipt = try anchor.save(note, part: part, in: directory)
                            note = ""
                        } catch { failure = error.localizedDescription }
                    }.buttonStyle(.borderedProminent).disabled(!ReviewAnchor.valid(note))
                }
            }
        }
        .padding(16).frame(width: 364)
        .onAppear { editing = true }
    }
}
#endif
