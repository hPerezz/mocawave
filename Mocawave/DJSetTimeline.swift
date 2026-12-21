import Foundation

nonisolated struct DJSetTimeline {
    struct Segment {
        let url: URL
        let start: Double?
        let duration: Double?
        let genre: String?
        let lower: Double
        let upper: Double
    }

    struct Block {
        let genre: String?
        let lower: Double
        let upper: Double
        let range: Range<Int>
    }

    let totalDuration: Double?
    let missingDurationCount: Int
    let segments: [Segment]
    let blocks: [Block]

    init(urls: [URL], metadata: [URL: DJTrackMetadata]) {
        let durations = urls.map { url -> Double? in
            guard let duration = metadata[url]?.duration, duration.isFinite, duration > 0 else {
                return nil
            }
            return duration
        }
        missingDurationCount = durations.filter { $0 == nil }.count
        let sum = durations.compactMap { $0 }.reduce(0, +)
        let total = missingDurationCount == 0 && sum.isFinite ? sum : nil
        totalDuration = total

        var start: Double? = 0
        var segments: [Segment] = []
        var blocks: [Block] = []
        for (index, url) in urls.enumerated() {
            let duration = durations[index]
            let trimmed = metadata[url]?.fileGenre?.trimmingCharacters(in: .whitespacesAndNewlines)
            let genre = trimmed.flatMap { $0.isEmpty ? nil : $0 }
            let end: Double?
            if let start, let duration, (start + duration).isFinite {
                end = start + duration
            } else {
                end = nil
            }

            let lower: Double
            let upper: Double
            if let total, total > 0, let start, let end {
                lower = start / total
                upper = end / total
            } else {
                lower = Double(index) / Double(urls.count)
                upper = Double(index + 1) / Double(urls.count)
            }
            segments.append(Segment(url: url, start: start, duration: duration, genre: genre, lower: lower, upper: upper))
            if let genre, let previous = blocks.last,
               previous.genre?.caseInsensitiveCompare(genre) == .orderedSame {
                blocks[blocks.count - 1] = Block(genre: previous.genre, lower: previous.lower, upper: upper,
                                                 range: previous.range.lowerBound..<(index + 1))
            } else {
                blocks.append(Block(genre: genre, lower: lower, upper: upper, range: index..<(index + 1)))
            }
            start = end
        }
        self.segments = segments
        self.blocks = blocks
    }
}
