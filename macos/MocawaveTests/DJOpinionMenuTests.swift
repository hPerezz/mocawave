import AppKit
import Combine
import SwiftUI
import XCTest
@testable import Mocawave

/// The comment under the stars: it opens with the rating, waits for the pointer to reach it, and goes when the pointer leaves.
@MainActor final class DJOpinionMenuTests: XCTestCase {
    private final class Book: ObservableObject {
        @Published var opinions: [String: DJOpinion] = [:]
        nonisolated deinit {}
    }
    private struct Host: View {
        @ObservedObject var book: Book
        let url: URL
        var body: some View {
            DJOpinionControl(url: url).padding(40)
                .environment(\.opinions, book.opinions)
                .environment(\.opine) { url, change in change(&book.opinions[url.path, default: DJOpinion()]) }
        }
    }

    func testMenuFollowsThePointer() async throws {
        let book = Book(), url = URL(fileURLWithPath: "/tmp/song.wav")
        let view = NSHostingView(rootView: Host(book: book, url: url))
        view.frame = CGRect(origin: .zero, size: view.fittingSize)
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: 300, y: 300), size: view.fittingSize), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.orderFront(nil)
        defer { window.close(); DJPointerSpot.pointer = { NSEvent.mouseLocation } }
        let star = NSPoint(x: view.frame.midX, y: view.frame.midY)
        DJPointerSpot.pointer = { window.convertPoint(toScreen: star) }
        let before = Set(NSApp.windows.map(ObjectIdentifier.init))
        // Nobody working on this Mac should see any of it.
        window.alphaValue = 0
        let hider = Timer.scheduledTimer(withTimeInterval: 0.005, repeats: true) { _ in
            MainActor.assumeIsolated { NSApp.windows.filter { !before.contains(ObjectIdentifier($0)) }.forEach { $0.alphaValue = 0 } }
        }
        defer { hider.invalidate() }
        func menu() -> NSWindow? { NSApp.windows.first { $0.isVisible && !before.contains(ObjectIdentifier($0)) } }
        func pause(_ seconds: Double) async throws { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
        func press() throws {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: star, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
            }
        }
        try await pause(0.3)
        XCTAssertNil(menu())
        try press()
        try await pause(1.5)
        XCTAssertEqual(book.opinions[url.path]?.stars, 3)
        let open = try XCTUnwrap(menu(), "Rating did not open the menu")
        let frame = open.frame
        DJPointerSpot.pointer = { NSPoint(x: frame.midX, y: frame.midY) }
        try await pause(1.2)
        XCTAssertNotNil(menu(), "It closed under the pointer")
        DJPointerSpot.pointer = { NSPoint(x: -9_000, y: -9_000) }
        try await pause(1.8)
        XCTAssertNil(menu(), "It stayed after the pointer left")
        // Pressing the same star clears the rating: nothing to comment on.
        DJPointerSpot.pointer = { window.convertPoint(toScreen: star) }
        try press()
        try await pause(0.8)
        XCTAssertNil(book.opinions[url.path]?.stars)
        XCTAssertNil(menu())
    }
}
