import XCTest
@testable import Mocawave

/// The arrows by the title: back and forward through what the library showed.
@MainActor
final class DJPagesTests: XCTestCase {
    private let folder = URL(fileURLWithPath: "/tmp/pages/House"), other = URL(fileURLWithPath: "/tmp/pages/Indie")
    private let song = URL(fileURLWithPath: "/tmp/pages/House/Song.wav")

    nonisolated deinit {}

    private func session() -> DJBrowserSession {
        let session = DJBrowserSession()
        session.folders = [folder: [song], other: []]
        return session
    }

    private func settle() async throws { try await Task.sleep(nanoseconds: 30_000_000) }

    func testBackAndForwardGoThroughThePages() async throws {
        let session = session()
        XCTAssertNil(session.previousPage)
        session.open(.folder(folder)); try await settle()
        session.selection = song
        session.open(.folder(other)); try await settle()
        XCTAssertEqual(session.previousPage?.source, .folder(folder))
        session.goBack()
        XCTAssertEqual(session.source, .folder(folder))
        XCTAssertEqual(session.selection, song)
        XCTAssertEqual(session.nextPage?.source, .folder(other))
        session.goBack(); try await settle()
        XCTAssertEqual(session.source, .all)
        XCTAssertNil(session.previousPage)
        session.goForward(); session.goForward()
        XCTAssertEqual(session.source, .folder(other))
        XCTAssertNil(session.nextPage)
        session.goBack()
        session.open(.organize); try await settle()
        XCTAssertNil(session.nextPage, "Another way starts here")
        XCTAssertEqual(session.previousPage?.source, .folder(folder))
    }

    func testBackBringsTheSearchAndOneGestureIsOneStep() async throws {
        let session = session()
        session.query = "new wave"
        session.open(.folder(folder)); try await settle()
        XCTAssertEqual(session.query, "")
        session.goBack()
        XCTAssertEqual(session.source, .all)
        XCTAssertEqual(session.query, "new wave")
        session.query = ""; try await settle()
        XCTAssertNil(session.previousPage, "Clearing a search is not a page")
        // Adding music shows everything and goes back in one go.
        session.open(.folder(other)); try await settle()
        session.source = .all; session.source = .folder(other); try await settle()
        XCTAssertEqual(session.previousPage?.source, .all)
        session.goBack()
        XCTAssertNil(session.previousPage)
    }

    func testWhatIsGoneIsSkipped() async throws {
        let session = session()
        session.open(.folder(folder)); try await settle()
        session.open(.liveSet(UUID())); try await settle()
        session.open(.folder(other)); try await settle()
        XCTAssertEqual(session.previousPage?.source, .folder(folder))
        session.folders[folder] = nil
        session.goBack()
        XCTAssertEqual(session.source, .all)
        XCTAssertNil(session.previousPage)
    }

    func testTheFilterNarrowsTheLibraryAndIsLeftWithIt() async throws {
        let session = session(), second = URL(fileURLWithPath: "/tmp/pages/House/Second.wav")
        session.folders = [folder: [song, second]]
        session.signals.opine(second) { $0.stars = 5 }
        defer { session.signals.opine(second) { $0 = DJOpinion() } }
        session.filter.favorites = true
        XCTAssertEqual(session.library(session.filter), [second])
        session.filter.analyzed = true
        XCTAssertEqual(session.library(session.filter), [], "Nobody read it yet")
        session.filter = .init(analyzed: false)
        XCTAssertEqual(Set(session.library(session.filter)), [song, second])
        XCTAssertEqual(session.library(.init(genres: ["Drum & Bass"])), [])
        XCTAssertEqual(Set(session.library(.init(genres: ["House", "Drum & Bass"]))), [song, second], "Any of them, and the folder is called House")
        session.open(.folder(folder)); try await settle()
        XCTAssertFalse(session.filter.isOn, "Another page starts without it")
        session.goBack()
        XCTAssertEqual(session.filter, .init(analyzed: false))
        session.open(.all)
        XCTAssertFalse(session.filter.isOn, "All tracks is all of them")
        session.open(found: .tag("House"))
        XCTAssertEqual(session.source, .all)
        XCTAssertEqual(session.filter.genres, ["House"])
        session.open(found: .tag("Groovy"))
        XCTAssertEqual(session.source, .tag("Groovy"))
    }
}
