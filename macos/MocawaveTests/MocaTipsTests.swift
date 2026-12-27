import SwiftUI
import XCTest
@testable import Mocawave

@MainActor final class MocaTipsTests: XCTestCase {
    /// SwiftUI's `help` brought the app down when its view went away under the pointer: no view of the app may use it.
    func testNoViewUsesTheHelpOfSwiftUI() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Mocawave")
        let files = (FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "swift" }
        guard !files.isEmpty else { throw XCTSkip("The sources are out of reach here") }
        for file in files {
            XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains(".help("), file.lastPathComponent)
        }
    }

    func testTheWordsGoWithTheirOwner() {
        let tips = MocaTips(), mine = UUID(), other = UUID()
        tips.enter(mine, Text("Close"))
        tips.show(Text("Close"), at: NSPoint(x: -20_000, y: -20_000))
        XCTAssertTrue(tips.isShown)
        tips.leave(other)
        XCTAssertTrue(tips.isShown, "another view leaving does not hide them")
        tips.leave(mine)
        XCTAssertFalse(tips.isShown)
    }
}
