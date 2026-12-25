#if MOCA_LIVE_DEV
import Foundation

/// Identity of one opened evidence panel. A reopened panel receives a new callback token.
struct StudioEvidenceRoute: Identifiable, Equatable {
    let id = UUID()
    let source: URL
    let set: MidiSet
    let tabID: UUID

    func matches(source: URL?, set: MidiSet?, tabID: UUID) -> Bool {
        source == self.source && set == self.set && tabID == self.tabID
    }

    /// Four bars, beginning one bar before the evidence when the track allows it.
    static func window(at seconds: Double, duration: Double, grid: BeatGrid?, bpm: Double) -> Range<Double>? {
        guard seconds.isFinite, duration.isFinite, duration > 0,
              seconds >= 0, seconds <= duration, (20...400).contains(bpm) else { return nil }
        let fallback = BeatGrid(bpm: bpm, downbeat: 0)
        let usableGrid = grid.flatMap {
            (20...400).contains($0.bpm) && (1...32).contains($0.beatsPerBar) &&
                $0.downbeat.isFinite && abs($0.downbeat) <= 86_400 &&
                ($0.downbeats?.allSatisfy { $0.isFinite && abs($0) <= 86_400 } ?? true) ? $0 : nil
        } ?? fallback
        let bar = usableGrid.bar(at: seconds)
        var start = usableGrid.time(ofBar: bar - 1)
        var end = usableGrid.time(ofBar: bar + 3)
        if start < 0 {
            let firstBar = usableGrid.bar(at: 0)
            let firstBoundary = usableGrid.time(ofBar: firstBar)
            let firstCompleteBar = firstBoundary < 0 ? firstBar + 1 : firstBar
            start = seconds < usableGrid.time(ofBar: firstCompleteBar) ? 0 : usableGrid.time(ofBar: firstCompleteBar)
            end = usableGrid.time(ofBar: firstCompleteBar + 4)
        }
        if end > duration {
            let lastBar = usableGrid.bar(at: duration)
            let boundary = usableGrid.time(ofBar: lastBar)
            let endsAtBoundary = seconds < boundary && boundary > 0
            let firstBar = lastBar - ((endsAtBoundary || duration == boundary) ? 4 : 3)
            start = min(start, usableGrid.time(ofBar: firstBar))
            end = endsAtBoundary ? boundary : duration
        }
        start = max(0, start)
        end = min(duration, end)
        guard start < end else { return nil }
        return (start / duration)..<(end / duration)
    }

    static func loopSeconds(for range: Range<Double>, duration: Double) -> Range<Double>? {
        guard duration.isFinite, duration > 0,
              range.lowerBound >= 0, range.upperBound <= 1 else { return nil }
        let start = range.lowerBound * duration
        let end = range.upperBound * duration
        guard end - start >= 0.25 else { return nil }
        return start..<end
    }

    static func reveal(_ range: Range<Double>, viewport: inout StemViewport) {
        let length = range.upperBound - range.lowerBound
        let center = (range.lowerBound + range.upperBound) / 2
        let scale = min(16, max(1, 0.8 / length))
        viewport.zoom(scale / viewport.scale, around: center)
    }
}
#endif
