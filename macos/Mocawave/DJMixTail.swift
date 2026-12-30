import SwiftUI

/// What is still heard of the track before while the next one is already in the player: its wave, sinking as it fades
/// and in inverted colours, over the stretch of the new track it plays under.
nonisolated struct DJMixTail: Equatable, Sendable {
    /// The track it is drawn over.
    let on: URL
    /// Seconds of that track.
    let start: Double, end: Double
    let levels: [Float]
    let columns: [WaveformAnalyzer.ColoredWaveformData.Column]

    /// `heard` is in seconds of the track that leaves, and `side` what the mix does to it, from 0 to 1 of that stretch.
    init?(levels: [Float], columns: [WaveformAnalyzer.ColoredWaveformData.Column], duration: Double, heard: ClosedRange<Double>,
          side: (Double) -> DJHandover.Side, on: URL, start: Double, end: Double) {
        func part<T>(_ all: [T], _ change: (T, DJHandover.Side) -> T) -> [T] {
            guard duration > 0, !all.isEmpty else { return [] }
            let first = min(all.count - 1, max(0, Int(heard.lowerBound / duration * Double(all.count))))
            let last = min(all.count, max(first + 1, Int((heard.upperBound / duration * Double(all.count)).rounded(.up))))
            return (first..<last).map { change(all[$0], side((Double($0 - first) + 0.5) / Double(last - first))) }
        }
        self.levels = part(levels) { $0 * $1.level }
        self.columns = part(columns) { column, side in
            .init(height: column.height * side.level, red: column.red, green: column.green, blue: column.blue,
                  low: column.low * side.level * pow(10, side.low / 20), mid: column.mid * side.level, high: column.high * side.level)
        }
        guard end > start, !self.levels.isEmpty else { return nil }
        self.on = on; self.start = start; self.end = end
    }

    /// The stretch as fractions of the track, where that track itself is drawn fainter.
    func stretch(of duration: Double) -> ClosedRange<Double>? {
        guard duration > 0 else { return nil }
        let from = min(1, max(0, start / duration))
        return from...min(1, max(from, end / duration))
    }
}

struct DJMixTailWave: View {
    let tail: DJMixTail
    let stretch: ClosedRange<Double>
    let progress: Double
    let look: WaveLook

    var body: some View {
        Canvas { context, size in
            let from = size.width * CGFloat(stretch.lowerBound), room = CGSize(width: size.width * CGFloat(stretch.upperBound) - from, height: size.height)
            guard room.width > 1 else { return }
            let played = size.width * CGFloat(progress)
            var place = context
            place.translateBy(x: from, y: 0)
            place.clip(to: Path(CGRect(origin: .zero, size: room)))
            WavePaint.draw(place, room, levels: tail.levels, columns: tail.columns, look: look, played: played - from, inverted: true)
            context.fill(Path(CGRect(x: played - 0.75, y: 0, width: 1.5, height: size.height)), with: .color(MocaTheme.wavePlayed))
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}
