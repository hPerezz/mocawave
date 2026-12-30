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

    /// A song pulled out of a list: another app gets its file, may only copy it, and the lists here take it as before.
    func testASongPulledOutOfAListIsItsFileAndCanOnlyBeCopied() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let songs = try ["Pull A", "Pull B", "Pull C"].enumerated().map { index, name in
            let file = home.appendingPathComponent(name + ".wav")
            try Data(repeating: UInt8(index + 90), count: 140 + index).write(to: file)
            return file
        }
        let session = DJBrowserSession(), list = try session.makePlaylist("Pulled " + UUID().uuidString, songs)
        defer { session.discardPlaylist(list) }
        session.source = .folder(list)
        let host = ReadyHost(rootView: DJBrowserView(store: TabStore(), session: session, onAnalyze: {}).frame(width: 1200, height: 700))
        let window = ReadyWindow(contentRect: CGRect(x: -6000, y: 0, width: 1200, height: 700), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        window.orderFrontRegardless()
        defer { window.contentView = nil; window.close() }
        wait(0.8)

        DJCopyOnly.install()
        // What the app calls to really begin.
        let original = try XCTUnwrap(class_getInstanceMethod(NSView.self, #selector(NSView.mocaBeginDragging(with:event:source:))))
        let spy = try XCTUnwrap(class_getInstanceMethod(NSView.self, #selector(NSView.pulled(with:event:source:))))
        method_exchangeImplementations(original, spy)
        defer { method_exchangeImplementations(original, spy) }
        Pulled.shared = Pulled()
        let line = try row(0, in: host)
        for (step, kind) in [(0, NSEvent.EventType.leftMouseDown), (4, .leftMouseDragged), (12, .leftMouseDragged), (30, .leftMouseDragged), (60, .leftMouseDragged), (60, .leftMouseUp)] {
            window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: kind, location: CGPoint(x: line.minX + 30 + CGFloat(step), y: line.midY), modifierFlags: [],
                                                              timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                                                              eventNumber: step, clickCount: 1, pressure: 1)))
            wait(0.1)
        }
        let source = try XCTUnwrap(Pulled.shared.source, "no drag began")
        let mask = { (context: NSDraggingContext) -> NSDragOperation in source.draggingSession(NSDraggingSession(), sourceOperationMaskFor: context) }
        XCTAssertTrue(DJCopyOnly.on)
        XCTAssertEqual(mask(.outsideApplication), .copy)
        XCTAssertTrue(mask(.withinApplication).contains(.move))
        XCTAssertEqual(Pulled.shared.files.map(\.standardizedFileURL), [songs[0].standardizedFileURL])

        // The same drag, inside the app: under the songs it is not a file to add, and on a song it only changes the order.
        let board = try XCTUnwrap(Pulled.shared.board)
        let names = { (session.folders[list] ?? []).map { $0.deletingPathExtension().lastPathComponent } }
        XCTAssertEqual(offer(FinderDrag(board, from: source, at: CGPoint(x: 700, y: 120), in: window), to: host), [])
        XCTAssertEqual(names(), ["Pull A", "Pull B", "Pull C"])
        XCTAssertNotEqual(offer(FinderDrag(board, from: source, at: CGPoint(x: 700, y: try row(2, in: host).minY + 4), in: window), to: host), [])
        XCTAssertEqual(names(), ["Pull B", "Pull C", "Pull A"])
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
        if offer(FinderDrag(files, at: point, in: window), to: host) == [] { XCTFail("refused \(files.map(\.lastPathComponent)) at \(point)") }
    }

    /// What the view in front answers, and the drop itself unless it refuses.
    @discardableResult private func offer(_ drag: FinderDrag, to host: NSView) -> NSDragOperation {
        let point = drag.draggingLocation
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        guard let front = all(host).last(where: { !$0.registeredDraggedTypes.isEmpty && $0.convert($0.bounds, to: nil).contains(point) }) else { XCTFail("nobody at \(point)"); return [] }
        _ = front.draggingEntered(drag)
        let answer = front.draggingUpdated(drag)
        guard answer != [], front.prepareForDragOperation(drag), front.performDragOperation(drag) else { front.draggingExited(drag); return [] }
        front.concludeDragOperation(drag)
        wait(0.9)
        return answer
    }
}

/// What macOS hands a window while files are dragged over it.
private final class FinderDrag: NSObject, NSDraggingInfo {
    let draggingDestinationWindow: NSWindow?
    let draggingLocation: NSPoint
    let draggingPasteboard: NSPasteboard
    let draggingSource: Any?
    init(_ board: NSPasteboard, from source: Any?, at point: NSPoint, in window: NSWindow) {
        (draggingPasteboard, draggingSource, draggingDestinationWindow, draggingLocation) = (board, source, window, point)
        super.init()
    }
    convenience init(_ files: [URL], at point: NSPoint, in window: NSWindow) {
        let board = NSPasteboard(name: .init("drop-" + UUID().uuidString))
        board.clearContents()
        board.writeObjects(files as [NSURL])
        self.init(board, from: nil, at: point, in: window)
    }
    nonisolated deinit {}
    var draggingSourceOperationMask: NSDragOperation { [.copy, .move, .generic, .link] }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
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

/// What a drag that begins would hand to macOS.
private final class Pulled {
    static var shared = Pulled()
    var source: NSDraggingSource?, files: [URL] = [], board: NSPasteboard?
    nonisolated deinit {}
}

private extension NSView {
    @objc func pulled(with items: [NSDraggingItem], event: NSEvent, source: NSDraggingSource) -> NSDraggingSession {
        Pulled.shared.source = source
        let board = NSPasteboard(name: .init("pull-" + UUID().uuidString))
        board.clearContents()
        board.writeObjects(items.compactMap { $0.item as? NSPasteboardWriting })
        Pulled.shared.board = board
        Pulled.shared.files = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        return NSDraggingSession()
    }
}

/// Takes the mouse without coming to the front.
private final class ReadyWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var isKeyWindow: Bool { true }
    nonisolated deinit {}
}

private final class ReadyHost<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    nonisolated deinit {}
}
