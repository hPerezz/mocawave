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

    /// The export panel opens over the timeline, and the timeline kept showing the names of its moments on top of it.
    func testWhatIsBehindAPanelKeepsQuiet() {
        func window(_ x: CGFloat) -> NSWindow {
            let window = NSWindow(contentRect: NSRect(x: x, y: -9_000, width: 200, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.backgroundColor = .black
            window.orderFrontRegardless()
            return window
        }
        let behind = window(-9_000), panel = window(-8_900)
        defer { behind.close(); panel.close() }
        let shared = NSPoint(x: -8_850, y: -8_900), alone = NSPoint(x: -8_950, y: -8_900)
        XCTAssertTrue(MocaTips.covered(behind, at: shared))
        XCTAssertFalse(MocaTips.covered(panel, at: shared))
        XCTAssertFalse(MocaTips.covered(behind, at: alone))
        XCTAssertFalse(MocaTips.covered(nil, at: shared))
    }

    /// Every program has its mark, also on a Mac where it is not installed.
    func testEveryProgramHasItsMark() {
        for program in DJProgram.allCases {
            XCTAssertNotNil(NSImage(named: "Brand" + program.name.replacingOccurrences(of: " ", with: "")), program.name)
        }
    }
}
