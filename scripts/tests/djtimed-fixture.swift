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
        print("DJTimedSet fixture passed")
    }
}
