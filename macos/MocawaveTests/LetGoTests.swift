import XCTest
@testable import Mocawave

/// On older macOS a main-actor object without `nonisolated deinit` can bring the app down when it is let go.
@MainActor
final class LetGoTests: XCTestCase {
    nonisolated deinit {}

    func testTheLowEndListenerCanBeLetGo() {
        for _ in 0..<50 {
            weak var gone: LowEndListener?
            do { let listener = LowEndListener(sampleRate: 44100); listener.reset(); gone = listener }
            XCTAssertNil(gone)
        }
    }
}
