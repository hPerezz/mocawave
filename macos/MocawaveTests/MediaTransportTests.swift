import XCTest
@testable import Mocawave

@MainActor
final class MediaTransportTests: XCTestCase {
    func testPlayAndPauseAreIdempotentAndToggleReversesState() {
        XCTAssertTrue(MediaTransport.Command.play.shouldPlay(isPlaying: false))
        XCTAssertTrue(MediaTransport.Command.play.shouldPlay(isPlaying: true))
        XCTAssertFalse(MediaTransport.Command.pause.shouldPlay(isPlaying: false))
        XCTAssertFalse(MediaTransport.Command.pause.shouldPlay(isPlaying: true))
        XCTAssertTrue(MediaTransport.Command.toggle.shouldPlay(isPlaying: false))
        XCTAssertFalse(MediaTransport.Command.toggle.shouldPlay(isPlaying: true))
    }

    func testMediaTargetFollowsPlaybackAndRetainsPausedTabUntilClosed() {
        let first = MediaTransport.Target(id: UUID(), url: URL(fileURLWithPath: "/first.wav"))
        let second = MediaTransport.Target(id: UUID(), url: URL(fileURLWithPath: "/second.wav"))
        let available = [first, second]
        XCTAssertNil(MediaTransport.selectTarget(playing: nil, available: available, previous: nil))
        XCTAssertEqual(MediaTransport.selectTarget(playing: second, available: available, previous: first), second)
        XCTAssertEqual(MediaTransport.selectTarget(playing: nil, available: available, previous: second), second)
        XCTAssertNil(MediaTransport.selectTarget(playing: nil, available: [first], previous: second))
        let replaced = MediaTransport.Target(id: second.id, url: URL(fileURLWithPath: "/replacement.wav"))
        XCTAssertNil(MediaTransport.selectTarget(playing: nil, available: [first, replaced], previous: second))
    }
}
