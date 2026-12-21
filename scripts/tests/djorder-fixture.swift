import Foundation

@main
struct Fixture {
    @MainActor
    static func main() {
        let suite = "DJPlaylistOrder.fixture.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let folder = URL(fileURLWithPath: "/fixture/music", isDirectory: true)
        let a = folder.appendingPathComponent("A.wav")
        let b = folder.appendingPathComponent("B.wav")
        let c = folder.appendingPathComponent("sub/C.wav")
        let d = folder.appendingPathComponent("D.wav")
        let sibling = URL(fileURLWithPath: "/fixture/music-other", isDirectory: true)
        let outside = sibling.appendingPathComponent("outside.wav")

        let order = DJPlaylistOrder(defaults: defaults)
        precondition(order.restore(folder: folder, scanned: [a, b, c, a, outside]) == [a, b, c])
        precondition(order.move(folder: folder, tracks: [a, b, c], source: a, target: c, after: true) == [b, c, a])
        precondition(order.move(folder: folder, tracks: [b, c, a], source: a, target: b, after: false) == [a, b, c])
        precondition(order.move(folder: folder, tracks: [a, b, c], source: c, target: a, after: false) == [c, a, b])
        precondition(order.move(folder: folder, tracks: [c, a, b], source: outside, target: a, after: false) == [c, a, b])
        precondition(order.move(folder: folder, tracks: [c, a, b], source: a, target: a, after: true) == [c, a, b])
        precondition(order.restore(folder: sibling, scanned: [outside]) == [outside])

        let reopened = DJPlaylistOrder(defaults: defaults)
        precondition(reopened.restore(folder: folder, scanned: [a, d, b]) == [a, b, d])
        precondition(reopened.move(folder: folder, tracks: [a, b, d], source: d, target: b, after: false) == [a, d, b])
        let restored = DJPlaylistOrder(defaults: defaults)
        precondition(restored.restore(folder: folder, scanned: []) == [])
        precondition(restored.restore(folder: folder, scanned: [a, b, c, d]) == [c, a, d, b])
        precondition(restored.restore(folder: sibling, scanned: [outside]) == [outside])
        print("DJ playlist order fixture passed")
    }
}
