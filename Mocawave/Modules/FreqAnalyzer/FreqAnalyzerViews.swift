import SwiftUI

// Everything here is drawn with Canvas / Path (no AppKit views), so it also renders in headless snapshots.
// Static layers (grids, labels) are separate views with no changing inputs: SwiftUI keeps them while the
// 30 fps layers on top redraw.

// MARK: - Palette

enum AnalyzerPalette {
    /// One colour per stereo band, low → high (warm → cool), shared by the spectrum strip and the field arcs.
    static let bands: [Color] = [
        Color(red: 0.94, green: 0.27, blue: 0.27),   // SUB
        Color(red: 0.98, green: 0.55, blue: 0.12),   // LOW
        Color(red: 0.92, green: 0.76, blue: 0.10),   // LO-MID
        Color(red: 0.16, green: 0.76, blue: 0.70),   // MID
        Color(red: 0.30, green: 0.58, blue: 0.98),   // HIGH
        Color(red: 0.66, green: 0.45, blue: 0.99),   // AIR
    ]
    static let grid = Color.white.opacity(0.07)
    static let gridStrong = Color.white.opacity(0.13)
    static let label = Color.white.opacity(0.38)
    static let well = Color.white.opacity(0.03)
}

enum AnalyzerFormat {
    static func hz(_ hz: Float) -> String {
        if hz >= 1_000 {
            let k = hz / 1_000
            return k >= 10 ? String(format: "%.0f kHz", k) : String(format: "%.1f kHz", k)
        }
        return "\(Int(hz.rounded())) Hz"
    }

    static func shortHz(_ hz: Float) -> String {
        hz >= 1_000 ? (hz.truncatingRemainder(dividingBy: 1_000) == 0 ? "\(Int(hz / 1_000))k" : String(format: "%.1fk", hz / 1_000))
                    : "\(Int(hz))"
    }

    static func balance(_ b: Float) -> String {
        let pct = Int((abs(b) * 100).rounded())
        return pct < 3 ? "C" : (b < 0 ? "L \(pct)" : "R \(pct)")
    }

    static func signed(_ v: Float) -> String {
        (v >= 0 ? "+" : "−") + String(format: "%.2f", abs(v))
    }
}

// MARK: - Panel

/// The analyzer strip: readouts in the lane-header column and the spectrum on the stems drawer's grid.
/// Several sources (⇧-click) overlay in their own colours. Stereo details are optional.
struct AnalyzerPanel: View {
    static let height: CGFloat = 132
    var panelHeight: CGFloat = Self.height
    static let fieldWidth: CGFloat = 200

    let targets: [AnalyzerTarget]
    @ObservedObject var feed: AnalyzerFeed
    var headerWidth: CGFloat = StemLaneMetrics.headerWidth - StemLaneMetrics.headerGap
    var compact = false
    @State private var showStereoDetails = false

    var body: some View {
        let layers = targets.map { AnalyzerLayer(target: $0, frame: feed.frame(for: $0)) }
        HStack(spacing: 0) {
            if !compact && panelHeight >= 112 {
                AnalyzerReadouts(items: layers.map { .init(target: $0.target, readout: $0.frame.readout) },
                                 showStereoDetails: showStereoDetails)
                    .equatable()   // redrawn ~4× a second, not 30
                    .padding(.horizontal, 6)
                    .padding(.vertical, 5)
                    .frame(width: headerWidth, height: panelHeight, alignment: .topLeading)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.04)))
                Color.clear.frame(width: StemLaneMetrics.headerGap)
            }
            ZStack {
                RoundedRectangle(cornerRadius: 4).fill(AnalyzerPalette.well)
                SpectrumGrid()
                SpectrumMarks(layers: layers)
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
            .contextMenu {
                Toggle("Show stereo details", isOn: $showStereoDetails)
            }
            if showStereoDetails {
                Color.clear.frame(width: StemLaneMetrics.headerGap)
                StereoFieldView(layers: layers)
                    .frame(width: compact ? 116 : Self.fieldWidth)
            }
        }
        .frame(height: panelHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(layers.map(accessibility).joined(separator: "; "))
    }

    private func accessibility(_ layer: AnalyzerLayer) -> String {
        let frame = layer.frame.readout
        let name = layer.target.title.lowercased()
        guard !frame.isSilent else { return "Analyzer, \(name): silent" }
        var parts = ["Analyzer, \(name)"]
        if let peak = frame.peakHz { parts.append("peak \(AnalyzerFormat.hz(peak))") }
        if let r = frame.range { parts.append("range \(AnalyzerFormat.hz(r.lowerBound)) to \(AnalyzerFormat.hz(r.upperBound))") }
        if showStereoDetails {
            parts.append("width \(Int((frame.width * 100).rounded())) percent")
            parts.append("correlation \(String(format: "%.2f", frame.correlation))")
        }
        return parts.joined(separator: ", ")
    }
}

/// Numbers next to the views: what the element is, where it peaks, the range it occupies, how wide it is.
/// One source: the full list. Several: a compact block each, in its colour.
struct AnalyzerReadouts: View, Equatable {
    struct Item: Equatable {
        let target: AnalyzerTarget
        let readout: AnalyzerReadout
    }

    let items: [Item]
    var showStereoDetails = false

    var body: some View {
        if items.count == 1, let item = items.first {
            single(item)
        } else {
            VStack(alignment: .leading, spacing: items.count > 2 ? 4 : 7) {
                ForEach(items, id: \.target) { compact($0, lines: items.count > 2 ? 1 : 2) }
            }
        }
    }

    private func title(_ target: AnalyzerTarget, trailing: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(target.color).frame(width: 6, height: 6)
            Text(target.title)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundColor(.white.opacity(0.92))
            Spacer(minLength: 2)
            Text(trailing)
                .font(.system(size: 7, weight: .semibold, design: .monospaced))
                .foregroundColor(.white.opacity(0.36))
        }
    }

    private func single(_ item: Item) -> some View {
        let frame = item.readout
        return VStack(alignment: .leading, spacing: 3) {
            title(item.target, trailing: "ANALYZER")
                .padding(.bottom, 3)
            row("PEAK", frame.peakHz.map(AnalyzerFormat.hz) ?? "—",
                help: "Strongest frequency right now")
            row("RANGE", rangeText(frame),
                help: "Where this element lives: the bands within \(Int(AnalyzerFrame.rangeDB)) dB of its loudest band")
            if showStereoDetails {
                row("LEVEL", frame.isSilent ? "—" : String(format: "%.1f dB", frame.levelDB), help: "RMS level, smoothed over about half a second (dBFS)")
                row("WIDTH", frame.isSilent ? "—" : "\(Int((frame.width * 100).rounded())) %",
                    help: "Side share of the energy: 0 % mono, 50 % wide stereo, over 50 % phasey")
                row("BAL", frame.isSilent ? "—" : AnalyzerFormat.balance(frame.balance), help: "Left / right balance")
                row("CORR", frame.isSilent ? "—" : AnalyzerFormat.signed(frame.correlation),
                    warn: !frame.isSilent && frame.correlation < 0,
                    help: "Phase correlation: +1 mono, 0 wide, below 0 cancels in mono")
            }
        }
    }

    /// Name + peak, then range (and width · balance · correlation when there is room).
    private func compact(_ item: Item, lines: Int) -> some View {
        let frame = item.readout
        return VStack(alignment: .leading, spacing: 2) {
            title(item.target, trailing: frame.peakHz.map(AnalyzerFormat.hz) ?? "—")
            Text(rangeText(frame))
                .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                .foregroundColor(.white.opacity(0.8))
                .padding(.leading, 11)
            if showStereoDetails && lines > 1 {
                Text(frame.isSilent ? "—" : "W \(Int((frame.width * 100).rounded()))% · \(AnalyzerFormat.balance(frame.balance)) · \(AnalyzerFormat.signed(frame.correlation))")
                    .font(.system(size: 8, weight: .medium, design: .monospaced))
                    .foregroundColor(!frame.isSilent && frame.correlation < 0 ? MocaTheme.Cue.drop : .white.opacity(0.5))
                    .padding(.leading, 11)
            }
        }
        .lineLimit(1)
        .help("\(item.target.title): peak, range (bands within \(Int(AnalyzerFrame.rangeDB)) dB of the loudest)" +
              (showStereoDetails ? ", width · balance · correlation" : ""))
    }

    private func rangeText(_ frame: AnalyzerReadout) -> String {
        frame.range.map { "\(AnalyzerFormat.shortHz($0.lowerBound))–\(AnalyzerFormat.hz($0.upperBound))" } ?? "—"
    }

    private func row(_ label: String, _ value: String, warn: Bool = false, help: String) -> some View {
        HStack(spacing: 0) {
            Text(label)
                .font(.system(size: 7.5, weight: .semibold, design: .monospaced))
                .foregroundColor(.secondary)
                .frame(width: 40, alignment: .leading)
            Text(value)
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .foregroundColor(warn ? MocaTheme.Cue.drop : .white.opacity(0.86))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .help(help)
    }
}

// MARK: - Spectrum

enum SpectrumScale {
    static let topDB: Float = 6
    static let bottomDB: Float = -66
    static let labelHeight: CGFloat = 11
    /// Left gutter for the dB labels, so the bars never cover them.
    static let gutter: CGFloat = 20
    /// Octave labels, like Logic's MultiMeter (the bars are sixths of these octaves).
    static let labelledHz: [(hz: Float, text: String)] = [
        (31.5, "31"), (63, "63"), (125, "125"), (250, "250"), (500, "500"),
        (1_000, "1k"), (2_000, "2k"), (4_000, "4k"), (8_000, "8k"), (16_000, "16k"),
    ]

    static func plot(in size: CGSize) -> CGRect {
        CGRect(x: gutter, y: 0, width: max(size.width - gutter - 2, 1), height: max(size.height - labelHeight, 1))
    }

    static func y(_ db: Float, in rect: CGRect) -> CGFloat {
        let t = (min(max(db, bottomDB), topDB) - topDB) / (bottomDB - topDB)
        return rect.minY + CGFloat(t) * rect.height
    }

    /// Horizontal extent of bar `index` (1/6 octave), with a gap between bars.
    static func bar(_ index: Int, in rect: CGRect) -> (x: CGFloat, width: CGFloat) {
        let x0 = rect.minX + AnalyzerFrame.position(of: AnalyzerFrame.edge(index)) * rect.width
        let x1 = rect.minX + AnalyzerFrame.position(of: AnalyzerFrame.edge(index + 1)) * rect.width
        let gap = min(1.5, (x1 - x0) * 0.2)
        return (x0 + gap / 2, max(x1 - x0 - gap, 0.5))
    }
}

/// dB grid, octave labels, band strip and names (static).
struct SpectrumGrid: View {
    var body: some View {
        Canvas { context, size in
            let rect = SpectrumScale.plot(in: size)
            var minor = Path(), major = Path()
            for (hz, text) in SpectrumScale.labelledHz {
                let x = rect.minX + AnalyzerFrame.position(of: hz) * rect.width
                context.draw(Text(text)
                                .font(.system(size: 7, weight: .medium, design: .monospaced))
                                .foregroundColor(AnalyzerPalette.label),
                             at: CGPoint(x: x, y: rect.maxY + SpectrumScale.labelHeight / 2 + 0.5))
            }
            for db in stride(from: SpectrumScale.topDB - 6, through: SpectrumScale.bottomDB + 1, by: -6) {
                let y = SpectrumScale.y(db, in: rect)
                let labelled = Int(db) % 12 == 0
                var line = Path()
                line.move(to: CGPoint(x: rect.minX, y: y))
                line.addLine(to: CGPoint(x: rect.maxX, y: y))
                if labelled { major.addPath(line) } else { minor.addPath(line) }
                guard labelled else { continue }
                context.draw(Text("\(Int(db))")
                                .font(.system(size: 6.5, weight: .medium, design: .monospaced))
                                .foregroundColor(AnalyzerPalette.label),
                             at: CGPoint(x: rect.minX - 3, y: y), anchor: .trailing)
            }
            context.stroke(minor, with: .color(AnalyzerPalette.grid), lineWidth: 0.5)
            context.stroke(major, with: .color(AnalyzerPalette.gridStrong), lineWidth: 0.5)

            // Band strip along the bottom edge + names on top: the same colours as the stereo field's arcs.
            for (i, band) in StereoBand.layout.enumerated() {
                let x0 = rect.minX + AnalyzerFrame.position(of: band.low) * rect.width
                let x1 = rect.minX + AnalyzerFrame.position(of: band.high) * rect.width
                let color = AnalyzerPalette.bands[i]
                context.fill(Path(CGRect(x: x0 + 0.5, y: rect.maxY - 2, width: max(x1 - x0 - 1, 0), height: 2)),
                             with: .color(color.opacity(0.7)))
                context.draw(Text(band.name)
                                .font(.system(size: 6.5, weight: .bold, design: .monospaced))
                                .foregroundColor(color.opacity(0.55)),
                             at: CGPoint(x: (x0 + x1) / 2, y: rect.minY + 6))
            }
            context.draw(Text("1/6 OCT")
                            .font(.system(size: 6.5, weight: .medium, design: .monospaced))
                            .foregroundColor(AnalyzerPalette.label),
                         at: CGPoint(x: rect.maxX - 4, y: rect.minY + 15), anchor: .trailing)
        }
        .allowsHitTesting(false)
    }
}

/// The live spectrum, light: per 1/6 octave a thin mark at the level over a faint wash, and a small peak-hold
/// tick. Several sources overlay, each in its colour; one source also shades the range it occupies.
struct SpectrumMarks: View, Equatable {
    let layers: [AnalyzerLayer]

    var body: some View {
        Canvas { context, size in
            let rect = SpectrumScale.plot(in: size)
            let overlay = layers.count > 1

            if !overlay, let layer = layers.first, let range = layer.frame.readout.range {
                let color = layer.target.color
                let x0 = rect.minX + AnalyzerFrame.position(of: range.lowerBound) * rect.width
                let x1 = rect.minX + AnalyzerFrame.position(of: range.upperBound) * rect.width
                context.fill(Path(CGRect(x: x0, y: rect.minY, width: max(x1 - x0, 1), height: rect.height)),
                             with: .color(color.opacity(0.04)))
                var edges = Path()
                for x in [x0, x1] {
                    edges.move(to: CGPoint(x: x, y: rect.minY))
                    edges.addLine(to: CGPoint(x: x, y: rect.maxY))
                }
                context.stroke(edges, with: .color(color.opacity(0.3)),
                               style: StrokeStyle(lineWidth: 0.75, dash: [2, 2]))
            }

            // Per layer: wash, level marks, peak ticks (three fills a layer, whatever the band count).
            for layer in layers {
                let frame = layer.frame
                let color = layer.target.color
                let n = min(frame.spectrum.count, AnalyzerFrame.pointCount)
                var wash = Path(), marks = Path(), peaks = Path()
                for i in 0..<n {
                    let (x, width) = SpectrumScale.bar(i, in: rect)
                    let top = SpectrumScale.y(frame.spectrum[i], in: rect)
                    if top < rect.maxY - 0.5 {
                        wash.addRect(CGRect(x: x, y: top, width: width, height: rect.maxY - top))
                        marks.addRect(CGRect(x: x, y: top - 0.75, width: width, height: 1.5))
                    }
                    let peak = SpectrumScale.y(frame.peaks[i], in: rect)
                    if peak < top - 2 {
                        let inset = width * 0.3
                        peaks.addRect(CGRect(x: x + inset, y: peak - 0.5, width: max(width - 2 * inset, 1), height: 1))
                    }
                }
                context.fill(wash, with: .linearGradient(
                    Gradient(colors: [color.opacity(overlay ? 0.16 : 0.2), color.opacity(0)]),
                    startPoint: CGPoint(x: 0, y: rect.minY), endPoint: CGPoint(x: 0, y: rect.maxY)))
                context.fill(marks, with: .color(color.opacity(0.95)))
                context.fill(peaks, with: .color(overlay ? color.opacity(0.55) : Color.white.opacity(0.35)))
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Stereo field

/// PAZ-style position display: a half circle where straight up is mono, the 45° lines are hard left / right
/// and the horizon is out of phase. The dots are the samples (distance = level); the arcs are the bands,
/// centred on their balance, as wide as their stereo width.
struct StereoFieldView: View {
    let layers: [AnalyzerLayer]

    var body: some View {
        VStack(spacing: 3) {
            ZStack {
                StereoFieldGrid()
                StereoFieldLayer(layers: layers)
            }
            CorrelationMeter(needles: layers.map {
                .init(value: $0.frame.isSilent ? nil : $0.frame.correlation, color: $0.target.color)
            })
            .frame(height: 16)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 4).fill(AnalyzerPalette.well))
    }

    static func geometry(_ size: CGSize) -> (center: CGPoint, radius: CGFloat) {
        let radius = max(min(size.width / 2 - 10, size.height - 12), 4)
        return (CGPoint(x: size.width / 2, y: size.height - 3), radius)
    }

    /// Display angle (0 = up, + = right, degrees) → point.
    static func point(angle: Double, radius: CGFloat, center: CGPoint) -> CGPoint {
        let a = angle * .pi / 180
        return CGPoint(x: center.x + CGFloat(sin(a)) * radius, y: center.y - CGFloat(cos(a)) * radius)
    }
}

struct StereoFieldGrid: View {
    var body: some View {
        Canvas { context, size in
            let (center, radius) = StereoFieldView.geometry(size)
            var rings = Path()
            for fraction in [0.25, 0.5, 0.75, 1.0] {
                let r = radius * CGFloat(fraction)
                rings.move(to: StereoFieldView.point(angle: -90, radius: r, center: center))
                for angle in stride(from: -88.0, through: 90, by: 2) {
                    rings.addLine(to: StereoFieldView.point(angle: angle, radius: r, center: center))
                }
            }
            context.fill(Path { p in
                p.move(to: StereoFieldView.point(angle: -90, radius: radius, center: center))
                for angle in stride(from: -88.0, through: 90, by: 2) {
                    p.addLine(to: StereoFieldView.point(angle: angle, radius: radius, center: center))
                }
                p.closeSubpath()
            }, with: .color(Color.white.opacity(0.025)))
            context.stroke(rings, with: .color(AnalyzerPalette.grid), lineWidth: 0.6)

            var spokes = Path()
            for angle in [-90.0, 0, 90] {
                spokes.move(to: center)
                spokes.addLine(to: StereoFieldView.point(angle: angle, radius: radius, center: center))
            }
            context.stroke(spokes, with: .color(AnalyzerPalette.gridStrong), lineWidth: 0.6)
            var sides = Path()
            for angle in [-45.0, 45] {
                sides.move(to: center)
                sides.addLine(to: StereoFieldView.point(angle: angle, radius: radius, center: center))
            }
            context.stroke(sides, with: .color(AnalyzerPalette.gridStrong), style: StrokeStyle(lineWidth: 0.6, dash: [3, 3]))

            let font = Font.system(size: 7, weight: .bold, design: .monospaced)
            context.draw(Text("L").font(font).foregroundColor(AnalyzerPalette.label),
                         at: StereoFieldView.point(angle: -45, radius: radius + 6, center: center))
            context.draw(Text("R").font(font).foregroundColor(AnalyzerPalette.label),
                         at: StereoFieldView.point(angle: 45, radius: radius + 6, center: center))
            context.draw(Text("M").font(font).foregroundColor(AnalyzerPalette.label),
                         at: StereoFieldView.point(angle: 0, radius: radius + 6, center: center))
            context.draw(Text("Ø").font(font).foregroundColor(MocaTheme.Cue.drop.opacity(0.55)),
                         at: CGPoint(x: center.x - radius - 5, y: center.y - 9))
            context.draw(Text("Ø").font(font).foregroundColor(MocaTheme.Cue.drop.opacity(0.55)),
                         at: CGPoint(x: center.x + radius + 5, y: center.y - 9))
        }
        .allowsHitTesting(false)
    }
}

struct StereoFieldLayer: View, Equatable {
    let layers: [AnalyzerLayer]

    var body: some View {
        Canvas { context, size in
            let (center, radius) = StereoFieldView.geometry(size)
            let overlay = layers.count > 1
            for layer in layers {
                let frame = layer.frame
                let color = layer.target.color
                // Recent dots bright, older ones fading (three opacity steps: three fills a frame).
                var clouds = [Path(), Path(), Path()]
                for dot in frame.dots {
                    let x = center.x + CGFloat(dot.x) * radius
                    let y = center.y - CGFloat(dot.y) * radius
                    let bucket = dot.z > 0.67 ? 0 : (dot.z > 0.34 ? 1 : 2)
                    clouds[bucket].addRect(CGRect(x: x - 0.7, y: y - 0.7, width: 1.4, height: 1.4))
                }
                for (bucket, opacity) in [0.45, 0.24, 0.1].enumerated() {
                    context.fill(clouds[bucket], with: .color(color.opacity(overlay ? opacity * 0.7 : opacity)))
                }

                // Bands: an arc at the band's level, centred on its balance, spread by its width. One source:
                // each band in its own colour; several: every arc in the source's colour.
                for (i, band) in frame.bands.enumerated() where band.levelDB > -66 {
                    let level = CGFloat(min(max((band.levelDB + 66) / 66, 0), 1))
                    let r = radius * (0.12 + 0.88 * level)
                    let centre = Double(min(max(band.balance, -1), 1)) * 45
                    let spread = max(3, Double(min(max(band.width, 0), 1)) * 90)
                    var arc = Path()
                    let from = max(centre - spread, -90), to = min(centre + spread, 90)
                    arc.move(to: StereoFieldView.point(angle: from, radius: r, center: center))
                    for angle in stride(from: from, through: to, by: 2) {
                        arc.addLine(to: StereoFieldView.point(angle: angle, radius: r, center: center))
                    }
                    arc.addLine(to: StereoFieldView.point(angle: to, radius: r, center: center))
                    let tint = overlay ? color : AnalyzerPalette.bands[i % AnalyzerPalette.bands.count]
                    context.stroke(arc, with: .color(tint.opacity(overlay ? 0.75 : 0.9)),
                                   style: StrokeStyle(lineWidth: overlay ? 2 : 2.5, lineCap: .round))
                    let mark = StereoFieldView.point(angle: centre, radius: r, center: center)
                    context.fill(Path(ellipseIn: CGRect(x: mark.x - 2, y: mark.y - 2, width: 4, height: 4)),
                                 with: .color(tint))
                }
            }
        }
        .allowsHitTesting(false)
    }
}

/// −1 … +1 bar under the field. Negative (cancels in mono) is red.
struct CorrelationMeter: View {
    struct Needle {
        let value: Float?
        let color: Color
    }

    /// One needle per source; with one source the bar fills from 0 to the value.
    let needles: [Needle]

    var body: some View {
        Canvas { context, size in
            let font = Font.system(size: 6.5, weight: .medium, design: .monospaced)
            let labelWidth: CGFloat = 12
            let track = CGRect(x: labelWidth, y: 3, width: max(size.width - 2 * labelWidth, 1), height: 4)
            context.fill(Path(roundedRect: track, cornerRadius: 2), with: .color(Color.white.opacity(0.08)))
            context.draw(Text("−1").font(font).foregroundColor(AnalyzerPalette.label),
                         at: CGPoint(x: labelWidth / 2, y: track.midY))
            context.draw(Text("+1").font(font).foregroundColor(AnalyzerPalette.label),
                         at: CGPoint(x: size.width - labelWidth / 2, y: track.midY))
            context.draw(Text("CORRELATION").font(font).foregroundColor(AnalyzerPalette.label),
                         at: CGPoint(x: track.midX, y: track.maxY + 6))
            let mid = track.midX
            context.fill(Path(CGRect(x: mid - 0.5, y: track.minY - 2, width: 1, height: track.height + 4)),
                         with: .color(Color.white.opacity(0.3)))
            for needle in needles {
                guard let value = needle.value else { continue }
                let v = CGFloat(min(max(value, -1), 1))
                let x = mid + v * track.width / 2
                let tint = needles.count > 1 ? needle.color : (v < 0 ? MocaTheme.Cue.drop : Color.white.opacity(0.8))
                if needles.count == 1 {
                    context.fill(Path(CGRect(x: min(mid, x), y: track.minY, width: abs(x - mid), height: track.height)),
                                 with: .color(tint.opacity(0.75)))
                }
                context.fill(Path(roundedRect: CGRect(x: x - 1.5, y: track.minY - 2, width: 3, height: track.height + 4),
                                  cornerRadius: 1), with: .color(tint))
            }
        }
        .allowsHitTesting(false)
        .accessibilityLabel(needles.compactMap(\.value).map { "Correlation \(String(format: "%.2f", $0))" }
            .joined(separator: ", ").ifEmpty("Correlation, no signal"))
    }
}

// MARK: - Toggle

/// Analyzer switch on a lane header (and MIX on the ALL row), the same square as M / S.
struct AnalyzerToggle: View {
    let isOn: Bool
    let color: Color
    var small = false
    let help: String
    /// `adding` = ⇧ held: overlay this source on the ones already analyzed.
    let action: (_ adding: Bool) -> Void
    @State private var hovered = false

    var body: some View {
        Button {
            action(NSEvent.modifierFlags.contains(.shift))
        } label: {
            Image(systemName: "chart.bar.xaxis")
                .font(.system(size: small ? 6 : 7, weight: .bold))
                .foregroundColor(isOn ? .black.opacity(0.85) : .white.opacity(hovered ? 0.9 : 0.55))
                .frame(width: small ? 13 : 17, height: small ? 10 : 12)
                .background(RoundedRectangle(cornerRadius: 2.5)
                    .fill(isOn ? color : Color.white.opacity(hovered ? 0.14 : 0.07)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(MocaMotion.state, value: isOn)
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

private extension String {
    func ifEmpty(_ fallback: String) -> String { isEmpty ? fallback : self }
}
