import SwiftUI
import XCTest
@testable import Mocawave

@MainActor
final class DroppedFilesTests: XCTestCase {
    func testFilesFromTheFinderGoIntoTheListAndTheLibraryOnce() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        let pack = home.appendingPathComponent("Pack/Inside")
        try FileManager.default.createDirectory(at: pack, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let one = home.appendingPathComponent("One.wav"), two = pack.appendingPathComponent("Two.mp3"), text = home.appendingPathComponent("notes.txt")
        for (index, file) in [one, two, text].enumerated() { try Data(repeating: UInt8(index), count: 10 + index).write(to: file) }
        let session = DJBrowserSession(), before = session.allTracks.count
        let list = try session.makePlaylist("Dropped " + UUID().uuidString, [])
        defer { session.discardPlaylist(list) }
        XCTAssertTrue(session.takesFiles(.folder(list)))
        XCTAssertFalse(session.takesFiles(.all) || session.takesFiles(.discover) || session.takesFiles(.liveSet(UUID())))

        await session.take([one, home.appendingPathComponent("Pack"), text, one], into: .folder(list))
        XCTAssertEqual(session.folders[list]?.map(\.lastPathComponent), ["One.wav", "Two.mp3"])
        XCTAssertEqual(session.allTracks.count, before + 2)
        await session.take([one], into: .folder(list))
        XCTAssertEqual(session.folders[list]?.count, 2)
        XCTAssertTrue(session.importFeedback?.contains("Dropped") == true)
        // What is not music changes nothing.
        await session.take([text], into: .folder(list))
        XCTAssertEqual(session.folders[list]?.count, 2)
        XCTAssertEqual(session.importsInProgress, 0)
    }

    /// The real page, with files let go on a song of the list, under the songs, and on the list while it is sorted.
    func testFilesLetGoOnTheListOnScreenGoIntoIt() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let songs = try ["A", "B", "C", "On a song", "Under", "Sorted", "Next"].enumerated().map { index, name in
            let file = home.appendingPathComponent(name + ".wav")
            try Data(repeating: UInt8(index + 40), count: 90 + index).write(to: file)
            return file
        }
        let session = DJBrowserSession(), list = try session.makePlaylist("On screen " + UUID().uuidString, Array(songs[0...2]))
        defer { session.discardPlaylist(list) }
        session.source = .folder(list)
        let host = NSHostingView(rootView: DJBrowserView(store: TabStore(), session: session, onAnalyze: {}).frame(width: 1200, height: 700))
        let window = NSWindow(contentRect: CGRect(x: -6000, y: 0, width: 1200, height: 700), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        defer { window.contentView = nil; window.close() }
        wait(0.8)
        let names = { (session.folders[list] ?? []).map { $0.deletingPathExtension().lastPathComponent } }

        drop([songs[3], songs[6]], on: host, at: CGPoint(x: 700, y: try row(1, in: host).maxY - 4))
        XCTAssertEqual(names(), ["A", "On a song", "Next", "B", "C"])
        drop([songs[4]], on: host, at: CGPoint(x: 700, y: 120))
        XCTAssertEqual(names(), ["A", "On a song", "Next", "B", "C", "Under"])
        var sort = DJTrackSort()
        sort.pick(.title)
        session.sorts[.folder(list)] = sort
        wait(0.3)
        drop([songs[5]], on: host, at: CGPoint(x: 700, y: try row(1, in: host).midY))
        XCTAssertEqual(names(), ["A", "On a song", "Next", "B", "C", "Under", "Sorted"])
        XCTAssertEqual(session.source, .folder(list))
    }

    private func wait(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    /// Where the song in this place of the list is, in the window.
    private func row(_ index: Int, in host: NSView) throws -> CGRect {
        func spots(_ view: NSView) -> [DJPeekSpot.Spot] { (view as? DJPeekSpot.Spot).map { [$0] } ?? view.subviews.flatMap(spots) }
        let rows = spots(host).map { $0.convert($0.bounds, to: nil) }.sorted { $0.maxY > $1.maxY }
        return try XCTUnwrap(rows.indices.contains(index) ? rows[index] : nil, "\(rows)")
    }

    /// As macOS does: the view in front that takes files answers, and when it refuses nobody else is asked.
    private func drop(_ files: [URL], on host: NSView, at point: CGPoint) {
        guard let window = host.window else { return XCTFail("no window") }
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        guard let front = all(host).last(where: { !$0.registeredDraggedTypes.isEmpty && $0.convert($0.bounds, to: nil).contains(point) }) else { return XCTFail("nobody at \(point)") }
        let drag = FinderDrag(files, at: point, in: window)
        _ = front.draggingEntered(drag)
        let answer = front.draggingUpdated(drag)
        guard answer != [], front.prepareForDragOperation(drag), front.performDragOperation(drag) else { return XCTFail("refused \(files.map(\.lastPathComponent)) at \(point)") }
        front.concludeDragOperation(drag)
        wait(0.9)
    }
}

/// What macOS hands a window while files are dragged over it.
private final class FinderDrag: NSObject, NSDraggingInfo {
    let draggingDestinationWindow: NSWindow?
    let draggingLocation: NSPoint
    let draggingPasteboard = NSPasteboard(name: .init("drop-" + UUID().uuidString))
    init(_ files: [URL], at point: NSPoint, in window: NSWindow) {
        (draggingDestinationWindow, draggingLocation) = (window, point)
        super.init()
        draggingPasteboard.clearContents()
        draggingPasteboard.writeObjects(files as [NSURL])
    }
    nonisolated deinit {}
    var draggingSourceOperationMask: NSDragOperation { [.copy, .move, .generic, .link] }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 7 }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    // AppKit asks its own drags for these.
    private var last: NSDragOperation = []
    @objc(_lastDragDestinationOperation) func lastOperation() -> NSDragOperation { last }
    @objc(_setLastDragDestinationOperation:) func setLastOperation(_ operation: NSDragOperation) { last = operation }
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}
