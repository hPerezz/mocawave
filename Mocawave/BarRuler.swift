import SwiftUI

/// Bar numbers along the bottom of the waveform, counted the way DJs count (bar 1 = first downbeat).
/// A short tick per bar, a taller one every 4, a number every N bars (N grows when bars get narrow).
/// Doesn't take clicks: seeking and cue dragging work through it.
struct BarRulerOverlay: View {
    let grid: BeatGrid
    let duration: Double

    /// Minimum room for a number before the label step doubles.
    static let minLabelSpacing: CGFloat = 26
    static let labelSteps = [1, 2, 4, 8, 16, 32, 64]

    var body: some View {
        Canvas { context, size in
            guard duration > 0, grid.barPeriod > 0, size.width > 0 else { return }
            let pxPerBar = size.width * grid.barPeriod / duration
            let step = Self.labelStep(pxPerBar: pxPerBar)
            let bottom = size.height - 2
            for bar in Self.bars(grid: grid, duration: duration) {
                let x = CGFloat(bar.time / duration) * size.width
                let labelled = (bar.number - 1) % step == 0
                let phrase = (bar.number - 1) % 4 == 0
                guard labelled || phrase || pxPerBar >= 4 else { continue }   // single-bar ticks only when there's room
                let height: CGFloat = labelled ? 7 : (phrase ? 5 : 3)
                var tick = Path()
                tick.move(to: CGPoint(x: x, y: bottom))
                tick.addLine(to: CGPoint(x: x, y: bottom - height))
                context.stroke(tick, with: .color(.white.opacity(labelled ? 0.55 : 0.28)), lineWidth: 1)
                if labelled {
                    context.draw(
                        Text("\(bar.number)")
                            .font(.system(size: 8, weight: .semibold, design: .monospaced))
                            .foregroundColor(.white.opacity(0.62)),
                        at: CGPoint(x: x + 2, y: bottom - 1),
                        anchor: .bottomLeading
                    )
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Smallest step (1, 2, 4, 8…) that keeps numbers `minLabelSpacing` apart.
    static func labelStep(pxPerBar: CGFloat) -> Int {
        labelSteps.first { CGFloat($0) * pxPerBar >= minLabelSpacing } ?? labelSteps.last!
    }

    /// Every bar from bar 1 (the first downbeat at or after 0 s) to the end of the track.
    static func bars(grid: BeatGrid, duration: Double) -> [(number: Int, time: Double)] {
        let first = grid.firstDisplayBarIndex                               // grid index of bar 1
        var out: [(Int, Double)] = []
        var index = first
        while true {
            let t = grid.time(ofBar: index)
            if t >= duration { break }
            out.append((index - first + 1, t))
            index += 1
        }
        return out
    }
}

extension BeatGrid {
    /// "bar.beat" at a time, DJ style ("49.1"); nil before bar 1 (the pickup before the first downbeat).
    func barBeatText(at time: Double) -> String? {
        let bar = displayBar(at: time)
        guard bar >= 1 else { return nil }
        let index = self.bar(at: time + 0.001)
        let start = self.time(ofBar: index)
        let beatLength = (self.time(ofBar: index + 1) - start) / Double(beatsPerBar)   // local: follows a tempo map
        let beat = min(beatsPerBar, Int(((time + 0.001 - start) / beatLength).rounded(.down)) + 1)
        return "\(bar).\(beat)"
    }
}
