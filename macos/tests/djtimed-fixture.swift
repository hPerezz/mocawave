import Foundation

@main struct Fixture {
    static func main() throws {
        let urls = (0..<23).map { URL(fileURLWithPath: "/fixture/\($0)") }
        let durations = Dictionary(uniqueKeysWithValues: urls.map { ($0, 240.0) })
        let result = try DJTimedSet.plan(urls: urls, durations: durations, target: 5080, anchor: urls[10], impact: 120, at: 2320)
        precondition(result.map(\.url) == urls)
        precondition(abs(result[10].start - 2200) < 1e-6)
        precondition(abs(result.last!.start + result.last!.duration - 5080) < 1e-6)
        for index in 1..<result.count {
            let previous = result[index - 1]
            let current = result[index]
            precondition(abs(previous.start + previous.duration - current.start - current.overlap) < 1e-6)
            precondition(current.overlap >= 0 && current.overlap <= 60)
        }
        for (seconds, displayed, expected) in [(0.0, "0.0 s", true), (9.94, "9.9 s", true), (9.96, "10.0 s", false), (10.0, "10.0 s", false), (20.0, "20.0 s", false)] {
            let entry = DJTimedSet.Entry(url: urls[0], start: 0, duration: 240, overlap: seconds)
            precondition(DJTimedSet.displayedOverlap(seconds) == displayed)
            precondition(DJTimedSet.needsRehearsal(entry, at: 1) == expected)
            precondition(!DJTimedSet.needsRehearsal(entry, at: 0))
        }
        let boundary = DJTimedSet.Entry(url: urls[0], start: 0, duration: 240, overlap: 9.95)
        precondition(DJTimedSet.needsRehearsal(boundary, at: 1) == (DJTimedSet.displayedOverlap(9.95) == "9.9 s"))
        print("DJTimedSet fixture passed")
    }
}
