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

/// Read-only, absolute stem time. The rounded regions and continuous F0 share the same scale.
struct VocalViewer24: View {
    let url: URL
    let time: Double
    let panelHeight: CGFloat

    @State private var guide: VocalGuide24?
    @State private var failed = false

    var body: some View {
        Group {
            if let guide {
                VStack(spacing: 4) {
                    HStack {
                        Text("VOCALS  ·  Estimated pitch").foregroundColor(MocaTheme.Stem.vocals)
                        Spacer()
                        Text(readout(guide)).lineLimit(1)
                    }
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .padding(.horizontal, 6)
                    Canvas { context, size in
                        draw(guide, in: &context, size: size)
                    }
                    .background(Color.black.opacity(0.22))
                    .clipped()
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
            let loaded = await Task.detached(priority: .userInitiated) {
                try? JSONDecoder().decode(VocalGuide24.self, from: Data(contentsOf: source))
            }.value
            guard !Task.isCancelled else { return }
            if let loaded, loaded.hop == 0.01, loaded.duration > 0,
               loaded.duration < 86400, !loaded.pitch.isEmpty {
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

    private func readout(_ data: VocalGuide24) -> String {
        let now = min(max(0, time), data.duration)
        let i = Int((now / data.hop).rounded())
        if i < data.pitch.count, let pitch = data.pitch[i], (0...127).contains(pitch) {
            let note = pitch.rounded()
            return name(Int(note)) + String(format: "  %+.0f ¢", (pitch - note) * 100)
        }
        if let next = data.notes.first(where: { $0.start > now }) {
            return String(format: "Next note in %.1f s", next.start - now)
        }
        return "No pitch detected"
    }

    private func draw(_ data: VocalGuide24, in ctx: inout GraphicsContext, size: CGSize) {
        let margin: CGFloat = 30
        guard size.width > 64, size.height > 30 else { return }
        let height = size.height - 15
        let row = height / 46
        let span = min(12.0, max(4.0, Double(size.width) / 90))
        let now = min(max(0, time), data.duration)
        let start = max(0, min(now - span * 0.35, data.duration - span))
        let end = start + span
        func x(_ t: Double) -> CGFloat { margin + (size.width - margin) * CGFloat((t - start) / span) }
        func y(_ p: Double) -> CGFloat { CGFloat(81.5 - p) * row }
        let pink = MocaTheme.Stem.vocals
        for note in 36...81 {
            let center = y(Double(note))
            let dark = [1, 3, 6, 8, 10].contains(note % 12)
            let rect = CGRect(x: 0, y: center - row/2, width: size.width, height: row)
            ctx.fill(Path(rect), with: .color(.white.opacity(dark ? 0.015 : 0.075)))
            if note % 12 == 0 || (row >= 3 && note % 12 == 5) || row >= 11 {
                ctx.draw(Text(name(note)).font(.system(size: 9, design: .monospaced))
                    .foregroundColor(.white.opacity(0.72)), at: CGPoint(x: 15, y: center))
            }
        }
        for sec in Int(start.rounded(.up))...Int(end) {
            let pos = x(Double(sec))
            ctx.fill(Path(CGRect(x: pos, y: 0, width: 1, height: height)), with: .color(.white.opacity(0.13)))
            ctx.draw(Text(String(format: "%d:%02d", sec / 60, sec % 60)).font(.system(size: 9, design: .monospaced))
                .foregroundColor(.secondary), at: CGPoint(x: pos, y: height + 8))
        }
        ctx.clip(to: Path(CGRect(x: margin, y: 0, width: size.width - margin, height: height)))
        for n in data.notes where n.end > start && n.start < end {
            let rect = CGRect(x: x(n.start), y: y(Double(n.midi)) - row * 0.45,
                              width: max(1, x(n.end) - x(n.start) - 0.5), height: row * 0.9)
            ctx.fill(Path(roundedRect: rect, cornerRadius: row/2), with: .color(pink.opacity(0.64)))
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
        ctx.stroke(line, with: .color(.white), lineWidth: 1.25)
        ctx.fill(Path(CGRect(x: x(now), y: 0, width: 1.5, height: height)), with: .color(.cyan))
    }
}
