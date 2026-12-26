import AppKit
import SwiftUI

// MARK: - Mouse tracking helper for macOS 12+

#if MOCA_SNAPSHOT
/// Headless snapshot builds (ImageRenderer cannot draw AppKit views): mouse tracking is a no-op.
struct MouseTrackingView: View {
    let onMove: (CGFloat) -> Void
    let onExit: () -> Void
    var body: some View { Color.clear }
}
#else
struct MouseTrackingView: NSViewRepresentable {
    let onMove: (CGFloat) -> Void
    let onExit: () -> Void

    func makeNSView(context: Context) -> TrackingNSView {
        let view = TrackingNSView()
        view.onMove = onMove
        view.onExit = onExit
        return view
    }

    func updateNSView(_ nsView: TrackingNSView, context: Context) {
        nsView.onMove = onMove
        nsView.onExit = onExit
    }

    class TrackingNSView: NSView {
        var onMove: ((CGFloat) -> Void)?
        var onExit: (() -> Void)?
        private var trackingArea: NSTrackingArea?

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let existing = trackingArea {
                removeTrackingArea(existing)
            }
            let area = NSTrackingArea(
                rect: bounds,
                options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseMoved(with event: NSEvent) {
            let location = convert(event.locationInWindow, from: nil)
            onMove?(location.x)
        }

        override func mouseExited(with event: NSEvent) {
            onExit?()
        }
    }
}
#endif

private enum WaveformResampler {
    static func resample(_ samples: [Float], to targetCount: Int) -> [Float] {
        guard !samples.isEmpty, targetCount > 0 else { return [] }
        if samples.count == targetCount { return samples }

        if samples.count < targetCount {
            let denominator = Double(max(targetCount - 1, 1))
            let scale = Double(samples.count - 1) / denominator
            return (0..<targetCount).map { index in
                let position = Double(index) * scale
                let lower = Int(position)
                let upper = min(lower + 1, samples.count - 1)
                let fraction = Float(position - Double(lower))
                return samples[lower] + (samples[upper] - samples[lower]) * fraction
            }
        }

        let bucketSize = Double(samples.count) / Double(targetCount)
        return (0..<targetCount).map { index in
            let start = Int(Double(index) * bucketSize)
            let end = Int(Double(index + 1) * bucketSize)
            let safeEnd = max(start + 1, end)
            var maxValue: Float = 0
            if start < samples.count {
                for sampleIndex in start..<min(safeEnd, samples.count) {
                    maxValue = max(maxValue, samples[sampleIndex])
                }
            }
            return maxValue
        }
    }

    static func resample(
        _ columns: [WaveformAnalyzer.ColoredWaveformData.Column],
        to targetCount: Int
    ) -> [WaveformAnalyzer.ColoredWaveformData.Column] {
        guard !columns.isEmpty, targetCount > 0 else { return [] }
        if columns.count == targetCount { return columns }

        if columns.count < targetCount {
            let denominator = Double(max(targetCount - 1, 1))
            let scale = Double(columns.count - 1) / denominator
            return (0..<targetCount).map { index in
                let position = Double(index) * scale
                let lower = Int(position)
                let upper = min(lower + 1, columns.count - 1)
                let fraction = Float(position - Double(lower))
                let lowerColumn = columns[lower]
                let upperColumn = columns[upper]
                return WaveformAnalyzer.ColoredWaveformData.Column(
                    height: interpolatedValue(lowerColumn.height, upperColumn.height, fraction: fraction),
                    red: interpolatedValue(lowerColumn.red, upperColumn.red, fraction: fraction),
                    green: interpolatedValue(lowerColumn.green, upperColumn.green, fraction: fraction),
                    blue: interpolatedValue(lowerColumn.blue, upperColumn.blue, fraction: fraction)
                )
            }
        }

        let bucketSize = Double(columns.count) / Double(targetCount)
        return (0..<targetCount).map { index in
            let start = Int(Double(index) * bucketSize)
            let end = Int(Double(index + 1) * bucketSize)
            let safeEnd = max(start + 1, end)

            var maxHeight: Float = 0
            var weightedRed: Float = 0
            var weightedGreen: Float = 0
            var weightedBlue: Float = 0
            var totalWeight: Float = 0

            if start < columns.count {
                for columnIndex in start..<min(safeEnd, columns.count) {
                    let column = columns[columnIndex]
                    let weight = max(column.height, 0.01)
                    maxHeight = max(maxHeight, column.height)
                    weightedRed += column.red * weight
                    weightedGreen += column.green * weight
                    weightedBlue += column.blue * weight
                    totalWeight += weight
                }
            }

            let divisor = max(totalWeight, 0.01)
            return WaveformAnalyzer.ColoredWaveformData.Column(
                height: maxHeight,
                red: weightedRed / divisor,
                green: weightedGreen / divisor,
                blue: weightedBlue / divisor
            )
        }
    }

    private static func interpolatedValue(_ lower: Float, _ upper: Float, fraction: Float) -> Float {
        lower + (upper - lower) * fraction
    }

    static func placeholderSamples(count: Int) -> [Float] {
        guard count > 0 else { return [] }

        return (0..<count).map { index in
            let position = Double(index) / Double(max(count - 1, 1))
            let broadWave = 0.34 + 0.18 * sin(position * .pi * 2.2)
            let mediumWave = 0.14 * sin(position * .pi * 7.4 + 0.6)
            let fineWave = 0.08 * sin(position * .pi * 19.0 + 1.1)
            let pulse = 0.12 * pow(sin(position * .pi * 4.0), 2)
            return Float(min(max(broadWave + mediumWave + fineWave + pulse, 0.08), 0.92))
        }
    }
}

// MARK: - WaveformView

/// A stretch of the track coloured by the cue that opens it (fractions of the duration).
struct WaveformSection: Equatable {
    var start: Double
    var color: Color
    /// Cue letter (I B D R O) for rulers; nil where only the colour matters.
    var label: String? = nil
    var name: String? = nil
}

/// A wave that does not move, drawn twice: as played and as still to come. The music only uncovers one and covers the
/// other, so nothing is drawn again while it plays.
struct WaveProgress<Still: View>: View {
    let progress: Double
    let width: CGFloat
    @ViewBuilder let still: (_ played: Bool) -> Still

    var body: some View {
        // To the pixel: a long track moves a few of them a second, and in between there is nothing to draw.
        let played = (width * CGFloat(min(max(progress.isFinite ? progress : 0, 0), 1)) * 2).rounded() / 2
        ZStack(alignment: .topLeading) {
            still(true).frame(width: width).frame(width: played, alignment: .leading).clipped()
            still(false).frame(width: width).frame(width: max(0, width - played), alignment: .trailing).clipped().offset(x: played)
            if played > 0, played < width { MocaTheme.wavePlayed.frame(width: 1.5).offset(x: played - 0.75) }
        }
        .frame(width: width, alignment: .topLeading)
    }
}

struct WaveformView: View {
    let samples: [Float]
    let progress: Double
    let onSeek: (Double) -> Void

    @Environment(\.waveUnderMix) private var underMix
    @State private var hoverX: CGFloat? = nil

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size

            ZStack {
                WaveProgress(progress: progress, width: size.width) { played in
                    StillPlainWave(samples: samples, underMix: underMix, played: played).equatable()
                }
                if let hx = hoverX, hx >= 0, !samples.isEmpty {
                    Canvas { context, size in
                        let barWidth = StillPlainWave.bar, barSpacing = StillPlainWave.space
                        let barCount = StillPlainWave.count(size.width)
                        let renderSamples = WaveformResampler.resample(samples, to: barCount)
                        let progressIndex = min(Int(Double(barCount) * min(max(progress, 0), 1)), barCount - 1)
                        let hoverIndex = min(Int(hx / (barWidth + barSpacing)), barCount - 1)

                        if hoverIndex > progressIndex {
                            for index in (progressIndex + 1)...hoverIndex {
                                let x = CGFloat(index) * (barWidth + barSpacing)
                                guard x + barWidth <= hx else { break }
                                let sample = CGFloat(renderSamples[index])
                                let barHeight = max(1, sample * size.height)
                                let y = (size.height - barHeight) / 2
                                let rect = CGRect(x: x, y: y, width: barWidth, height: barHeight)
                                context.fill(Path(roundedRect: rect, cornerRadius: barWidth / 2), with: .color(Color.ink.opacity(0.15)))
                            }
                        } else if hoverIndex < progressIndex {
                            for index in hoverIndex...progressIndex {
                                let x = CGFloat(index) * (barWidth + barSpacing)
                                let sample = CGFloat(renderSamples[index])
                                let barHeight = max(1, sample * size.height)
                                let y = (size.height - barHeight) / 2
                                let rect = CGRect(x: x, y: y, width: barWidth, height: barHeight)
                                context.fill(Path(roundedRect: rect, cornerRadius: barWidth / 2), with: .color(Color.paper.opacity(0.3)))
                            }
                        }

                        let hoverSample = CGFloat(renderSamples[max(0, hoverIndex)])
                        let lineHeight = max(1, hoverSample * size.height)
                        let lineY = (size.height - lineHeight) / 2
                        let lineRect = CGRect(x: hx - 0.5, y: lineY, width: 1, height: lineHeight)
                        context.fill(Path(lineRect), with: .color(Color.ink.opacity(0.25)))
                    }
                }

                MouseTrackingView(
                    onMove: { x in
                        hoverX = min(max(x, 0), size.width)
                    },
                    onExit: {
                        hoverX = nil
                    }
                )
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let width = max(size.width, 1)
                        let fraction = min(max(value.location.x / width, 0), 1)
                        onSeek(fraction)
                    }
            )
        }
    }
}

/// The sound in colour. What was already played is dimmed, like on DJ players, so what is coming stands out.
private struct StillPlainWave: View, Equatable {
    static let bar: CGFloat = 1.5, space: CGFloat = 0.65
    static func count(_ width: CGFloat) -> Int { max(1, Int((width + space) / (bar + space))) }
    let samples: [Float]
    let underMix: ClosedRange<Double>?
    let played: Bool

    var body: some View {
        Canvas { context, size in
            guard !samples.isEmpty else { return }
            let count = Self.count(size.width), color = played ? MocaTheme.wavePlayed : MocaTheme.waveRemaining
            for (index, level) in WaveformResampler.resample(samples, to: count).enumerated() {
                let height = max(1, CGFloat(level) * size.height)
                let rect = CGRect(x: CGFloat(index) * (Self.bar + Self.space), y: (size.height - height) / 2, width: Self.bar, height: height)
                let faint = underMix?.contains((Double(index) + 0.5) / Double(count)) == true ? WavePaint.underMix : 1
                context.fill(Path(roundedRect: rect, cornerRadius: Self.bar / 2), with: .color(color.opacity(faint)))
            }
        }
    }
}

private struct StillWave: View, Equatable {
    let samples: [Float]
    let columns: [WaveformAnalyzer.ColoredWaveformData.Column]
    let look: WaveLook
    let underMix: ClosedRange<Double>?
    let played: Bool

    var body: some View {
        Canvas { context, size in
            let done = played ? size.width : 0
            guard let underMix else { return WavePaint.draw(context, size, levels: samples, columns: columns, look: look, played: done) }
            let from = size.width * CGFloat(underMix.lowerBound), to = size.width * CGFloat(underMix.upperBound)
            for (left, right, opacity) in [(0, from, 1), (from, to, WavePaint.underMix), (to, size.width, 1)] where right > left {
                var part = context
                part.clip(to: Path(CGRect(x: left, y: 0, width: right - left, height: size.height)))
                part.opacity = opacity
                WavePaint.draw(part, size, levels: samples, columns: columns, look: look, played: done)
            }
        }
    }
}

struct ColoredWaveformView: View {
    let samples: [Float]
    let columns: [WaveformAnalyzer.ColoredWaveformData.Column]
    let look: WaveLook
    let progress: Double
    let onSeek: (Double) -> Void

    @Environment(\.waveUnderMix) private var underMix
    @State private var hoverX: CGFloat? = nil

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                WaveProgress(progress: progress, width: proxy.size.width) { played in
                    StillWave(samples: samples, columns: columns, look: look, underMix: underMix, played: played).equatable()
                }
                if let hoverX {
                    Color.ink.opacity(0.35).frame(width: 1).offset(x: hoverX - 0.5).frame(maxWidth: .infinity, alignment: .leading)
                }
                MouseTrackingView(onMove: { hoverX = min(max($0, 0), proxy.size.width) }, onExit: { hoverX = nil })
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { onSeek(min(max($0.location.x / max(proxy.size.width, 1), 0), 1)) })
        }
    }
}

/// Draws a stretch of sound the way the player does.
@MainActor enum WavePaint {
    static let step: CGFloat = 2.15, bar: CGFloat = 1.5
    /// How much is left of a track under the end of the one before.
    static let underMix = 0.45

    /// `played` is in points; what is left of it is dimmed. `inverted` tells one track from another drawn under it.
    static func draw(_ context: GraphicsContext, _ size: CGSize, levels: [Float], columns: [WaveformAnalyzer.ColoredWaveformData.Column],
                     look: WaveLook, played: CGFloat, inverted: Bool = false) {
        let look = columns.isEmpty ? .plain : look
        var context = context
        // Grey turned over is still grey: there the two tones change places instead.
        if inverted, look != .plain { context.addFilter(.colorInvert()) }
        let count = max(1, Int((size.width + step - bar) / step)), played = min(max(played, 0), size.width)
        switch look {
        case .bands: bands(context, size, columns, count, played)
        case .rgb: rgb(context, size, levels, columns, count, played)
        case .plain:
            for (index, level) in WaveformResampler.resample(levels, to: count).enumerated() {
                let bar = rect(index, level, size)
                context.fill(Path(bar), with: .color((bar.midX < played) != inverted ? MocaTheme.wavePlayed : MocaTheme.waveRemaining))
            }
        }
    }

    private static func rect(_ index: Int, _ level: Float, _ size: CGSize) -> CGRect {
        let height = max(1, CGFloat(level) * size.height)
        return CGRect(x: CGFloat(index) * step, y: (size.height - height) / 2, width: bar, height: height)
    }

    /// Three shapes, the quieter kind in front: lows behind, then mids, then highs.
    private static func bands(_ context: GraphicsContext, _ size: CGSize, _ columns: [WaveformAnalyzer.ColoredWaveformData.Column], _ count: Int, _ played: CGFloat) {
        let low = WaveformResampler.resample(columns.map(\.low), to: count)
        let mid = WaveformResampler.resample(columns.map { $0.mid * 0.72 }, to: count)
        let high = WaveformResampler.resample(columns.map { $0.high * 0.38 }, to: count)
        for (part, opacity) in [(CGRect(x: 0, y: 0, width: played, height: size.height), 0.42),
                                (CGRect(x: played, y: 0, width: size.width - played, height: size.height), 1.0)] where part.width > 0 {
            var side = context
            side.clip(to: Path(part))
            side.opacity *= opacity
            // As one picture: faded one by one, the colours would mix where they overlap.
            side.drawLayer { layer in
                for (levels, color) in [(low, MocaTheme.Band.low), (mid, MocaTheme.Band.mid), (high, MocaTheme.Band.high)] {
                    var shape = Path()
                    for (index, level) in levels.enumerated() { shape.addRect(rect(index, level, size)) }
                    layer.fill(shape, with: .color(color))
                }
            }
        }
    }

    private static func rgb(_ context: GraphicsContext, _ size: CGSize, _ samples: [Float], _ columns: [WaveformAnalyzer.ColoredWaveformData.Column],
                            _ count: Int, _ played: CGFloat) {
        let levels = WaveformResampler.resample(samples, to: count), colors = WaveformResampler.resample(columns, to: count)
        for (index, (level, color)) in zip(levels, colors).enumerated() {
            let bar = rect(index, level, size), peak = max(color.red, color.green, color.blue)
            // The height already says how loud it is: quiet parts keep their colour, bright enough to see.
            let lift = peak < 0.65 ? 0.65 / max(peak, 0.001) : 1
            func part(_ value: Float) -> Double { peak < 0.001 ? 0.5 : Double(min(max(value * lift, 0), 1)) }
            context.fill(Path(bar), with: .color(Color(.sRGB, red: part(color.red), green: part(color.green), blue: part(color.blue),
                                                       opacity: bar.midX < played ? 0.42 : 1)))
        }
    }
}

struct PendingWaveformView: View {
    let progress: Double
    let onSeek: (Double) -> Void

    @State private var hoverX: CGFloat? = nil

    private let placeholderSamples = WaveformResampler.placeholderSamples(count: 320)

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0 / 30.0)) { timeline in
            GeometryReader { proxy in
                let size = proxy.size
                let time = timeline.date.timeIntervalSinceReferenceDate

                ZStack {
                    Canvas { context, size in
                        guard !placeholderSamples.isEmpty else { return }

                        let barWidth: CGFloat = 2
                        let barSpacing: CGFloat = 1
                        let barCount = max(1, Int((size.width + barSpacing) / (barWidth + barSpacing)))
                        let renderSamples = WaveformResampler.resample(placeholderSamples, to: barCount)
                        let clampedProgress = min(max(progress, 0), 1)
                        let progressIndex = min(Int(Double(barCount) * clampedProgress), barCount - 1)

                        for index in 0..<barCount {
                            let sample = animatedPlaceholderSample(
                                baseSample: CGFloat(renderSamples[index]),
                                index: index,
                                time: time
                            )
                            let barHeight = max(1, sample * size.height)
                            let x = CGFloat(index) * (barWidth + barSpacing)
                            let y = (size.height - barHeight) / 2
                            let rect = CGRect(x: x, y: y, width: barWidth, height: barHeight)
                            let shimmer = 0.08 + 0.08 * (0.5 + 0.5 * sin(time * 2.1 + Double(index) * 0.19))
                            let color = index <= progressIndex
                                ? Color.accentColor.opacity(0.84 + shimmer)
                                : Color.secondary.opacity(0.34 + shimmer * 0.35)
                            context.fill(
                                Path(roundedRect: rect, cornerRadius: barWidth / 2),
                                with: .color(color)
                            )
                        }

                        if let hx = hoverX, hx >= 0 {
                            let hoverIndex = min(Int(hx / (barWidth + barSpacing)), barCount - 1)

                            if hoverIndex > progressIndex {
                                for index in (progressIndex + 1)...hoverIndex {
                                    let x = CGFloat(index) * (barWidth + barSpacing)
                                    guard x + barWidth <= hx else { break }
                                    let sample = animatedPlaceholderSample(
                                        baseSample: CGFloat(renderSamples[index]),
                                        index: index,
                                        time: time
                                    )
                                    let barHeight = max(1, sample * size.height)
                                    let y = (size.height - barHeight) / 2
                                    let rect = CGRect(x: x, y: y, width: barWidth, height: barHeight)
                                    context.fill(
                                        Path(roundedRect: rect, cornerRadius: barWidth / 2),
                                        with: .color(Color.ink.opacity(0.15))
                                    )
                                }
                            } else if hoverIndex < progressIndex {
                                for index in hoverIndex...progressIndex {
                                    let x = CGFloat(index) * (barWidth + barSpacing)
                                    let sample = animatedPlaceholderSample(
                                        baseSample: CGFloat(renderSamples[index]),
                                        index: index,
                                        time: time
                                    )
                                    let barHeight = max(1, sample * size.height)
                                    let y = (size.height - barHeight) / 2
                                    let rect = CGRect(x: x, y: y, width: barWidth, height: barHeight)
                                    context.fill(
                                        Path(roundedRect: rect, cornerRadius: barWidth / 2),
                                        with: .color(Color.paper.opacity(0.3))
                                    )
                                }
                            }

                            let hoverSample = animatedPlaceholderSample(
                                baseSample: CGFloat(renderSamples[max(0, hoverIndex)]),
                                index: hoverIndex,
                                time: time
                            )
                            let lineHeight = max(1, hoverSample * size.height)
                            let lineY = (size.height - lineHeight) / 2
                            let lineRect = CGRect(x: hx - 0.5, y: lineY, width: 1, height: lineHeight)
                            context.fill(Path(lineRect), with: .color(Color.ink.opacity(0.25)))
                        }
                    }

                    MouseTrackingView(
                        onMove: { x in
                            hoverX = min(max(x, 0), size.width)
                        },
                        onExit: {
                            hoverX = nil
                        }
                    )
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let width = max(size.width, 1)
                            let fraction = min(max(value.location.x / width, 0), 1)
                            onSeek(fraction)
                        }
                )
            }
        }
    }

    private func animatedPlaceholderSample(baseSample: CGFloat, index: Int, time: TimeInterval) -> CGFloat {
        let normalizedIndex = Double(index) / 42.0
        let breathe = 0.72 + 0.28 * (0.5 + 0.5 * sin(time * 1.1))
        let travelingSwell = 0.78 + 0.34 * (0.5 + 0.5 * sin((time * 1.7) - normalizedIndex))
        let ripple = 0.90 + 0.14 * sin((time * 0.9) + normalizedIndex * 2.4)
        let animated = baseSample * breathe * travelingSwell * ripple
        return min(max(animated, 0.08), 0.98)
    }
}
