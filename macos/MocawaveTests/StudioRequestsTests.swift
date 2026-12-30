import XCTest
@testable import Mocawave

final class StudioRequestsTests: XCTestCase {
    func testStudioIdentityAndTempo() throws {
        let api = AgentAPI(base: AgentAPI.studio, midiBase: AgentAPI.studio, studioTempo: 119.999)
        let path = "/Music/A+B.mp3"
        let post = api.makeMidi(path: path)
        let poll = api.midiStatus(path: path)
        for req in [post, poll, api.status(path: path), api.separate(path: path),
                    api.stemFile(key: "k", name: "bass"), api.midiFile(key: "k", name: "bass.mid")] {
            XCTAssertEqual(req.value(forHTTPHeaderField: "X-Mocawave"), "studio-v1")
        }
        let obj = try JSONSerialization.jsonObject(with: XCTUnwrap(post.httpBody)) as? [String: Any]
        XCTAssertEqual(obj?["bpm"] as? Double, 119.999)
        XCTAssertTrue(poll.url!.absoluteString.contains("A%2BB.mp3"))
        XCTAssertTrue(poll.url!.absoluteString.contains("bpm=119.999"))
        XCTAssertNil(AgentAPI().makeMidi(path: path).value(forHTTPHeaderField: "X-Mocawave"))
    }
}
