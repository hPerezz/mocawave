import XCTest
@testable import Mocawave

@MainActor
final class DJExportProgressTests: XCTestCase {
    nonisolated deinit {}

    func testTheBarOfAWholeExportOnlyGoesForward() {
        // What the helper says, in the order it says it.
        func steps(_ names: [(String, Int)]) -> [DJExportReply.Step] {
            names.flatMap { name, total in total == 0 ? [.init(phase: name)] : (0...total).map { .init(phase: name, current: $0, total: total) } }
        }
        let local = steps([("prepare", 0), ("markers", 4), ("markers", 0), ("prepare", 0), ("rehearse", 4), ("rehearse", 0), ("confirm", 0), ("backup", 0), ("library", 4), ("verify", 0)])
        let wav = steps([("markers", 4), ("prepare", 0), ("confirm", 0), ("prepare", 0), ("wav", 4), ("analyze", 4), ("export", 4), ("copy", 4), ("database", 0), ("verify", 0), ("backup", 0), ("database", 0), ("publish", 4), ("verify", 0)])
        let plain = steps([("markers", 4), ("prepare", 0), ("confirm", 0), ("prepare", 4), ("analyze", 4), ("copy", 4), ("verify", 0), ("publish", 0)])
        for (destination, compatible, said) in [("local", false, local), ("usb1", true, wav), ("mac", false, plain)] {
            var progress = DJExportProgress(destination: destination, compatible: compatible), last = 0.0
            for step in said {
                progress.take(step)
                XCTAssertGreaterThanOrEqual(progress.fraction, last, "\(destination) went back at \(step.phase)")
                last = progress.fraction
            }
            XCTAssertGreaterThan(last, 0.85, destination)
            XCTAssertLessThan(last, 1, "only the answer says it is done")
        }
        // Copying the music for a drive moves the bar, although it has the name of a step that already went by.
        var drive = DJExportProgress(destination: "usb1", compatible: false)
        drive.take(.init(phase: "confirm"))
        let before = drive.fraction
        drive.take(.init(phase: "prepare", current: 3, total: 4))
        XCTAssertGreaterThan(drive.fraction, before)
        drive.take(.init(phase: "something new", current: 1, total: 1))
        XCTAssertLessThan(drive.fraction, 0.5, "an unknown step moves nothing")
    }

    func testAnExportThatFailsCanBeTriedAgainAndANoIsNotAFailure() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let session = DJBrowserSession(), store = TabStore(), song = root.appendingPathComponent("a.wav"), job = session.destinationExport
        try Data([1]).write(to: song)
        let list = try session.makePlaylist("Again night", [song])
        defer { session.discardPlaylist(list); try? FileManager.default.removeItem(at: root) }
        job.start(.list(list), destination: "local", compatible: false, lists: [["name": "Again night"]], session: session) { _ in throw DJSetAgent.Problem(code: "refused", message: "Cancelled. Nothing saved.") }
        for _ in 0..<100 where job.running { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(job.cancelled)
        job.export(.list(list), sources: [("Again night", [song])], name: "Again night", destination: "local", compatible: false, session: session, store: store)
        for _ in 0..<500 where job.running { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertFalse(job.running)
        XCTAssertNotNil(job.problem)
        XCTAssertFalse(job.cancelled)
        XCTAssertNotNil(job.again)
        job.again?()
        XCTAssertTrue(job.running)
        for _ in 0..<500 where job.running { try await Task.sleep(nanoseconds: 20_000_000) }
    }
}
