import XCTest
@testable import Mocawave

final class DJSearchTests: XCTestCase {
    private func track(_ name: String, artist: String? = nil, genres: [String] = [], tags: [String] = [], bpm: Int? = nil, key: String? = nil,
                       energy: Int? = nil, stars: Int? = nil, comments: [String] = [], about: String? = nil) -> DJSearch.Track {
        .init(url: URL(fileURLWithPath: "/music/\(name).mp3"), title: name, artist: artist, genres: genres, tags: tags, bpm: bpm, key: key,
              energy: energy, seconds: 300, stars: stars, comments: comments, about: about)
    }
    private lazy var library = [
        track("Night Bus", artist: "Ana Sol", genres: ["Melodic House"], tags: ["Hypnotic", "Vocal"], bpm: 122, key: "8A", energy: 6, stars: 5, comments: ["Ótima para abrir a pista"]),
        track("Push It", artist: "Lume", genres: ["Tech House"], tags: ["Groovy"], bpm: 128, key: "4B", energy: 8),
        track("Quiet Sea", artist: "Night Crew", genres: ["Melodic House"], tags: ["Hypnotic"], bpm: 121, key: "9A", energy: 5, about: "Slow pads and a falsetto that pushes forward"),
        track("Sand", artist: "Ana Sol", genres: ["Deep House"], tags: ["Hypnotic", "Vocal"], bpm: 120, key: "8A", energy: 4),
        track("Iron", artist: "Forge", genres: ["Techno"], tags: ["Aggressive"], bpm: 138, key: "1A", energy: 9)]
    private func names(_ query: String) -> [String] { DJSearch.find(query, in: library).map { $0.url.deletingPathExtension().lastPathComponent } }

    func testEveryWordMustBeFoundSomewhere() {
        XCTAssertEqual(names("night"), ["Night Bus", "Quiet Sea"])      // the title before the artist
        XCTAssertEqual(names("ana hypnotic"), ["Night Bus", "Sand"])    // artist and tag together
        XCTAssertEqual(names("ana techno"), [])
        XCTAssertEqual(names("push"), ["Push It", "Quiet Sea"])         // the title before what was heard
        XCTAssertEqual(names("  "), [])
    }

    func testNumbersKeysEnergyAndStars() {
        XCTAssertEqual(names("8a"), ["Night Bus", "Sand"])
        XCTAssertEqual(names("Am"), ["Night Bus", "Sand"])
        XCTAssertEqual(names("128"), ["Push It"])
        XCTAssertEqual(names("melodic 120-122"), ["Night Bus", "Quiet Sea"])
        XCTAssertEqual(names("energia 9"), ["Iron"])
        XCTAssertEqual(names("e5"), ["Quiet Sea"])
        XCTAssertEqual(names("5 estrelas"), ["Night Bus"])
        XCTAssertEqual(names("4★"), ["Night Bus"])
    }

    func testCommentsAreFoundWithoutAccentsAndQuoted() {
        let hit = DJSearch.find("otima", in: library)
        XCTAssertEqual(hit.map(\.place), [.comment])
        XCTAssertEqual(hit.first?.quote, "Ótima para abrir a pista")
        XCTAssertEqual(DJSearch.find("falsetto", in: library).first?.quote, "Slow pads and a falsetto that pushes forward")
        XCTAssertEqual(DJSearch.around("forward", in: "Slow pads and a falsetto that pushes forward"), "…a falsetto that pushes forward")
        XCTAssertNil(DJSearch.find("night", in: library).first?.quote)
    }

    func testSummarySaysWhatTheyShare() {
        let sum = DJSearch.summary([library[0], library[2], library[3]], library: library)
        XCTAssertEqual(sum.count, 3)
        XCTAssertEqual(sum.bpm, 120...122)
        XCTAssertEqual(sum.energy, 4...6)
        XCTAssertEqual(sum.keys.first, "8A")
        XCTAssertEqual(sum.genres.first, .init(name: "Melodic House", count: 2))
        XCTAssertEqual(Set(sum.common), ["Hypnotic", "Vocal"])
        XCTAssertEqual(sum.loved, 1)
        XCTAssertEqual(DJSearch.summary([], library: library), .init())
    }

    func testAlikeLeavesOutWhatWasFoundAndWhatSharesNothing() {
        let alike = DJSearch.alike([library[0]], in: library)
        XCTAssertEqual(Set(alike.map { $0.url.lastPathComponent }), ["Quiet Sea.mp3", "Sand.mp3"])
        XCTAssertTrue(alike.allSatisfy { $0.shares.contains("Hypnotic") })
        XCTAssertEqual(DJSearch.alike([], in: library), [])
    }
}
