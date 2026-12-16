import SwiftUI

private nonisolated struct VocalGuide24: Decodable, Sendable {
    struct Note: Decodable, Sendable {
        let start, end: Double
        let midi: Int
    }
    let hop, duration: Double
    let pitch: [Double?]
    let notes: [Note]
}

nonisolated struct VocalPhrase: Decodable, Sendable {
    let start, end: Double
    let text: String
    func contains(_ seconds: Double) -> Bool { start <= seconds && seconds < end }
}

nonisolated struct VocalViewport24 {
    let visible: ClosedRange<Int>

    init(range: ClosedRange<Int>, focus: Int, rows: Int) {
        if rows == 0 {
            visible = max(0, range.lowerBound - 2)...min(127, range.upperBound + 2)
        } else {
            let low = min(128 - rows, max(0, focus - rows / 2))
            visible = low...(low + rows - 1)
        }
    }
}

/// Read-only, absolute stem time. The rounded regions and continuous F0 share the same scale.
struct VocalViewer24: View {
    let url: URL
    let time: Double
    let panelHeight: CGFloat

    @State private var guide: VocalGuide24?
    @State private var failed = false
    @State private var phrases: [VocalPhrase] = []
    @State private var showWords = true

    @State private var extent = 38...79
    @State private var focus = 60
    @State private var rows = 0
    @State private var seconds = 8

    private var visible: ClosedRange<Int> {
        VocalViewport24(range: extent, focus: focus, rows: rows).visible
    }

    var body: some View {
        Group {
            if let guide {
                VStack(spacing: 4) {
                    HStack(spacing: 6) {
                        Text("VOX  " + name(extent.lowerBound) + "–" + name(extent.upperBound))
                            .foregroundColor(MocaTheme.Stem.vocals)
                            .help("Detected note range")
                        if !phrases.isEmpty {
                            Button { showWords.toggle() } label: {
                                Image(systemName: "captions.bubble")
                                    .foregroundColor(showWords ? MocaTheme.Stem.vocals : .secondary)
                            }
                            .help("Show or hide estimated words from the vocal stem")
                        }
                        Spacer(minLength: 0)
                        Text(readout(guide)).lineLimit(1)
                        Button("↔ \(seconds)s") {
                            seconds = seconds == 2 ? 16 : seconds / 2
                        }
                        .help("Time window · 16, 8, 4 or 2 seconds")
                        Button(rows == 0 ? "↕ All" : "↕ \(rows)") {
                            focus = currentNote(guide) ?? focus
                            rows = rows == 0 ? 24 : (rows == 24 ? 12 : 0)
                        }
                        .help("Pitch range · all, 24 or 12 semitones, following the voice")
                    }
                    .controlSize(.small)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .padding(.horizontal, 6)
                    if showWords && !phrases.isEmpty {
                        HStack(spacing: 8) {
                            Text("ASR").font(.system(size: 8, weight: .medium, design: .monospaced))
                                .foregroundColor(.secondary).frame(width: 38)
                            Text(phrases.first(where: { $0.contains(time) })?.text ?? " ")
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1).minimumScaleFactor(0.75)
                            Spacer(minLength: 0)
                        }
                        .frame(height: 16)
                        .help("Automatic transcription · lyrics and timing may be inaccurate")
                    }
                    Canvas { context, size in
                        draw(guide, in: &context, size: size)
                    }
                    .background(Color.black.opacity(0.22))
                    .clipped()
                    .onChange(of: time) { _ in
                        if rows > 0, let note = currentNote(guide), abs(note - focus) >= rows / 2 - 1 {
                            focus = note
                        }
                    }
                }
            } else if failed {
                Text("Vocal guide unavailable").foregroundColor(.secondary)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: panelHeight)
        .task(id: url) {
            guide = nil
            failed = false
            let source = url
            phrases = []
            let (loaded, words) = await Task.detached(priority: .userInitiated) {
                let guide = try? JSONDecoder().decode(VocalGuide24.self, from: Data(contentsOf: source))
                let sidecar = source.deletingLastPathComponent().appendingPathComponent("phrases.json")
                let phrases = try? JSONDecoder().decode([VocalPhrase].self, from: Data(contentsOf: sidecar))
                return (guide, phrases ?? [])
            }.value
            guard !Task.isCancelled else { return }
            phrases = words
            if let loaded, loaded.hop == 0.01, loaded.duration > 0,
               loaded.duration < 86400, !loaded.pitch.isEmpty {
                let keys = loaded.notes.map(\.midi).filter { (0...127).contains($0) }
                if let low = keys.min(), let high = keys.max() {
                    extent = low...high
                } else {
                    extent = 38...79
                }
                focus = currentNote(loaded) ?? keys.first ?? 60
                guide = loaded
            } else {
                failed = true
            }
        }
    }

    private func name(_ midi: Int) -> String {
        let names = ["C", "C♯", "D", "D♯", "E", "F", "F♯", "G", "G♯", "A", "A♯", "B"]
        return names[midi % 12] + String(midi / 12 - 1)
    }

    private func currentPitch(_ data: VocalGuide24) -> Double? {
        let i = Int((min(max(0, time), data.duration) / data.hop).rounded())
        guard data.pitch.indices.contains(i), let pitch = data.pitch[i],
              (0...127).contains(pitch) else { return nil }
        return pitch
    }

    private func currentNote(_ data: VocalGuide24) -> Int? {
        currentPitch(data).map { Int($0.rounded()) }
            ?? data.notes.first(where: { $0.end > time && (0...127).contains($0.midi) })?.midi
    }

    private func readout(_ data: VocalGuide24) -> String {
        let now = min(max(0, time), data.duration)
        if let pitch = currentPitch(data) {
            let note = pitch.rounded()
            return name(Int(note)) + String(format: "  %+.0f ¢", (pitch - note) * 100)
        }
        if let next = data.notes.first(where: { $0.start > now }) {
            return String(format: "Next note in %.1f s", next.start - now)
        }
        return "No pitch detected"
    }

    private func draw(_ data: VocalGuide24, in ctx: inout GraphicsContext, size: CGSize) {
        let margin: CGFloat = 42
        guard size.width > 64, size.height > 30 else { return }
        let height = size.height - 15
        let keys = visible
        let row = height / CGFloat(keys.count)
        let span = Double(seconds)
        let active = currentPitch(data).map { Int($0.rounded()) }
        let now = min(max(0, time), data.duration)
        let start = max(0, min(now - span * 0.35, data.duration - span))
        let end = start + span
        func x(_ t: Double) -> CGFloat { margin + (size.width - margin) * CGFloat((t - start) / span) }
        func y(_ p: Double) -> CGFloat { CGFloat(Double(keys.upperBound) + 0.5 - p) * row }
        let pink = StemKind.vocals.color
        for note in keys {
            let center = y(Double(note))
            let dark = [1, 3, 6, 8, 10].contains(note % 12)
            let rect = CGRect(x: 0, y: center - row/2, width: size.width, height: row)
            ctx.fill(Path(rect), with: .color(.white.opacity(dark ? 0.015 : 0.075)))
            let key = CGRect(x: 0, y: rect.minY, width: dark ? 27 : margin - 1,
                             height: max(0.5, row - 0.5))
            let fill = note == active ? pink : (dark ? Color.black : Color.white.opacity(0.88))
            ctx.fill(Path(key), with: .color(fill))
            if row >= 11 || note % 12 == 0 || (row >= 3 && note % 12 == 5) {
                ctx.draw(Text(name(note)).font(.system(size: 9, design: .monospaced))
                    .foregroundColor(dark ? .white : .black), at: CGPoint(x: key.midX, y: center))
            }
        }
        let step = max(1, Int(ceil(36 * span / Double(size.width - margin))))
        for sec in Int(start.rounded(.up))...Int(end) where sec % step == 0 {
            let pos = x(Double(sec))
            ctx.fill(Path(CGRect(x: pos, y: 0, width: 1, height: height)), with: .color(.white.opacity(0.13)))
            ctx.draw(Text(String(format: "%d:%02d", sec / 60, sec % 60)).font(.system(size: 9, design: .monospaced))
                .foregroundColor(.secondary), at: CGPoint(x: pos, y: height + 8))
        }
        ctx.clip(to: Path(CGRect(x: margin, y: 0, width: size.width - margin, height: height)))
        // At compact heights the raw semitone row can be thinner than the pitch trace.
        let blockHeight = max(7, row * 0.88)
        var lastLabelRight: CGFloat = margin
        for n in data.notes where n.end > start && n.start < end && keys.contains(n.midi) {
            let center = y(Double(n.midi))
            let rect = CGRect(x: x(n.start), y: center - blockHeight / 2,
                              width: max(1, x(n.end) - x(n.start) - 1), height: blockHeight)
            let block = Path(roundedRect: rect, cornerRadius: min(1.5, rect.width / 2))
            ctx.fill(block, with: .color(pink))
            let left = max(margin, rect.minX)
            let right = min(size.width, rect.maxX)
            let label = name(n.midi)
            let labelWidth = CGFloat(label.count * 6 + 4)
            if right - left >= labelWidth, left >= lastLabelRight {
                let labelY = rect.minY >= 13 ? rect.minY - 7 : rect.maxY + 7
                ctx.draw(Text(label).font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundColor(pink), at: CGPoint(x: (left + right) / 2, y: labelY))
                lastLabelRight = right
            }
        }
        var line = Path()
        var last: Double?
        let first = min(data.pitch.count, Int(start / data.hop))
        let stop = min(data.pitch.count, Int(end / data.hop) + 2)
        for i in first..<stop {
            guard let p = data.pitch[i] else { last = nil; continue }
            let point = CGPoint(x: x(Double(i) * data.hop), y: y(p))
            if let last, abs(last - p) < 3 { line.addLine(to: point) }
            else { line.move(to: point) }
            last = p
        }
        ctx.stroke(line, with: .color(.black.opacity(0.6)), lineWidth: 2.5)
        ctx.stroke(line, with: .color(.white), lineWidth: 1.1)
        ctx.fill(Path(CGRect(x: x(now), y: 0, width: 1.5, height: height)), with: .color(.cyan))
    }
}
