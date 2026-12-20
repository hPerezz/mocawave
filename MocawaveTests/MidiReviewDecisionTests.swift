import CryptoKit
import Foundation
import XCTest
@testable import Mocawave

final class MidiReviewDecisionTests: XCTestCase {
    private struct Fixture: Sendable {
        let root: URL
        let music: URL
        let source: URL
        let guide: URL
        let request: URL
        let folder: URL
        let id = UUID().uuidString

        var state: URL { folder.appendingPathComponent("state.json") }
        var destination: URL { folder.deletingLastPathComponent() }
        var exports: URL { music.appendingPathComponent("Mocawave/MIDI/Exports", isDirectory: true) }

        init() throws {
            let temporary = try XCTUnwrap(realpath(FileManager.default.temporaryDirectory.path, nil))
            defer { free(temporary) }
            root = URL(fileURLWithPath: String(cString: temporary)).appendingPathComponent(UUID().uuidString)
            music = root.appendingPathComponent("Music")
            source = music.appendingPathComponent("song.wav")
            guide = music.appendingPathComponent("guide")
            request = music.appendingPathComponent("Mocawave/MIDI/Review/\(id).json")
            folder = music.appendingPathComponent("Mocawave/MIDI/Proposals/\(id)")
            for directory in [guide, request.deletingLastPathComponent(), folder.appendingPathComponent("versions")] {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            }
            try Data("synthetic audio".utf8).write(to: source)
            try Self.json(["id": id, "note": "Check this passage", "seconds": 0,
                           "source": source.path, "guide": guide.path]).write(to: request)
            try Self.midi(pitch: 35, channel: 0).write(to: base("bass"))
            try Self.midi(pitch: 35, channel: 1).write(to: base("vocals"))
        }

        func base(_ part: String) -> URL { guide.appendingPathComponent(part + ".mid") }

        func publish(pitch: UInt8, part: String = "bass") async throws -> MidiProposal {
            let channel = part == "bass" ? 0 : 1
            let midi = Self.midi(pitch: pitch, channel: channel)
            var info: [String: Any] = [
                "schema": 1, "requestId": id, "requestSha256": try Self.sha(Data(contentsOf: request)),
                "part": part, "duration": 1, "source": ["path": source.path, "sha256": try Self.sha(Data(contentsOf: source))],
                "base": ["path": base(part).path, "sha256": try Self.sha(Data(contentsOf: base(part)))],
                "midi": "proposal.mid", "validation": ["sha256": Self.sha(midi), "part": part, "notes": 1,
                    "duration": 1, "channel": channel, "tempo": 500_000, "ticks_per_beat": 480]
            ]
            let version = Self.sha(try Self.json(info))
            info["version"] = version
            let directory = folder.appendingPathComponent("versions/\(version)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Self.json(info).write(to: directory.appendingPathComponent("proposal.json"))
            try midi.write(to: directory.appendingPathComponent("proposal.mid"))
            let matches = await MidiProposalReader.proposals(for: source, guide: guide, part: part, musicRoot: music)
            return try XCTUnwrap(matches.first { $0.version == version })
        }

        func load(_ proposal: MidiProposal) async throws -> MidiReviewDecision {
            try await .load(for: proposal, source: source, guide: guide, musicRoot: music)
        }

        func accept(_ proposal: MidiProposal, _ revision: Int) async throws -> MidiReviewDecision {
            try await .accept(for: proposal, source: source, guide: guide, expectedRevision: revision, musicRoot: music)
        }

        func undo(_ proposal: MidiProposal, _ revision: Int) async throws -> MidiReviewDecision {
            try await .undo(for: proposal, source: source, guide: guide, expectedRevision: revision, musicRoot: music)
        }

        func export(_ proposal: MidiProposal, _ revision: Int) async throws -> URL {
            try await MidiReviewDecision.exportAccepted(for: proposal, source: source, guide: guide,
                                                        expectedRevision: revision, musicRoot: music)
        }

        func exportName(_ proposal: MidiProposal, suffix: String = "") -> String {
            "song - \(proposal.part.capitalized) - \(proposal.version.prefix(8))\(suffix).mid"
        }

        func writeState(revision: Int, accepted: String?, history: [String?]) throws {
            var payload: [String: Any] = ["schema": 1, "requestId": id, "revision": revision,
                "acceptedVersion": accepted.map { $0 as Any } ?? NSNull(),
                "history": history.map { $0.map { $0 as Any } ?? NSNull() }]
            payload["sha256"] = Self.sha(try Self.json(payload))
            try Self.json(payload).write(to: state)
        }

        static func sha(_ data: Data) -> String {
            SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }

        static func json(_ values: [String: Any]) throws -> Data {
            try JSONSerialization.data(withJSONObject: values, options: [.sortedKeys, .withoutEscapingSlashes])
        }

        static func midi(pitch: UInt8, channel: Int) -> Data {
            let ch = UInt8(channel)
            let track: [UInt8] = [0, 0xFF, 0x51, 3, 0x07, 0xA1, 0x20,
                                  0, 0x90 | ch, pitch, 60, 0x87, 0x40, 0x80 | ch, pitch, 0,
                                  0, 0xFF, 0x2F, 0]
            return Data([77, 84, 104, 100, 0, 0, 0, 6, 0, 0, 0, 1, 1, 0xE0,
                         77, 84, 114, 107, 0, 0, 0, UInt8(track.count)] + track)
        }
    }

    func testAcceptIdempotenceUndoAndOriginalBytes() async throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let first = try await fixture.publish(pitch: 40)
        let second = try await fixture.publish(pitch: 45)
        let base = try Data(contentsOf: fixture.base("bass"))
        let audio = try Data(contentsOf: fixture.source)
        let empty = try await fixture.load(first)
        XCTAssertEqual(empty.revision, 0)
        XCTAssertNil(empty.acceptedVersion)
        XCTAssertFalse(empty.canUndo)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.state.path))
        let accepted = try await fixture.accept(first, 0)
        XCTAssertEqual(accepted, .init(revision: 1, acceptedVersion: first.version))
        XCTAssertTrue(accepted.canUndo)
        let same = try await fixture.accept(first, 1)
        XCTAssertEqual(same, accepted)
        let replaced = try await fixture.accept(second, 1)
        XCTAssertEqual(replaced, .init(revision: 2, acceptedVersion: second.version))
        await assertError(.nothingToUndo) { try await fixture.undo(first, 2) }
        let previous = try await fixture.undo(second, 2)
        XCTAssertEqual(previous, .init(revision: 3, acceptedVersion: first.version))
        let original = try await fixture.undo(first, 3)
        XCTAssertEqual(original.revision, 4)
        XCTAssertNil(original.acceptedVersion)
        XCTAssertFalse(original.canUndo)
        let loaded = try await fixture.load(first)
        XCTAssertEqual(loaded, original)
        XCTAssertEqual(try Data(contentsOf: fixture.base("bass")), base)
        XCTAssertEqual(try Data(contentsOf: fixture.source), audio)
        XCTAssertEqual(try Data(contentsOf: first.midiURL), first.midiData)
        XCTAssertEqual(try Data(contentsOf: second.midiURL), second.midiData)
    }

    func testConcurrentAcceptUsesRevisionCAS() async throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let first = try await fixture.publish(pitch: 40)
        let second = try await fixture.publish(pitch: 45)
        let results = await withTaskGroup(of: Result<MidiReviewDecision, any Error>.self) { tasks in
            for proposal in [first, second] {
                tasks.addTask {
                    do { return .success(try await fixture.accept(proposal, 0)) }
                    catch { return .failure(error) }
                }
            }
            var results: [Result<MidiReviewDecision, any Error>] = []
            for await result in tasks { results.append(result) }
            return results
        }
        let successes = results.compactMap { try? $0.get() }
        let failures = results.compactMap { result -> MidiReviewDecision.Error? in
            if case .failure(let error) = result { return error as? MidiReviewDecision.Error }
            return nil
        }
        XCTAssertEqual(successes.count, 1)
        XCTAssertEqual(failures, [.staleRevision])
        let persisted = try await fixture.load(first)
        XCTAssertEqual(persisted, successes.first)
        XCTAssertEqual(persisted.revision, 1)
    }

    func testOriginAndProposalRevalidationBeforeMutation() async throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let first = try await fixture.publish(pitch: 40)
        let second = try await fixture.publish(pitch: 45)
        _ = try await fixture.accept(first, 0)
        let state = try Data(contentsOf: fixture.state)
        for path in [fixture.source, fixture.base("bass"), fixture.request, second.midiURL] {
            let original = try Data(contentsOf: path)
            try (original + Data([0])).write(to: path)
            await assertError(.invalidProposal) { try await fixture.accept(second, 1) }
            XCTAssertEqual(try Data(contentsOf: fixture.state), state)
            try original.write(to: path)
        }
        let otherSource = fixture.music.appendingPathComponent("other.wav")
        try Data(contentsOf: fixture.source).write(to: otherSource)
        await assertError(.invalidProposal) {
            try await MidiReviewDecision.accept(for: second, source: otherSource, guide: fixture.guide, expectedRevision: 1, musicRoot: fixture.music)
        }
        let otherGuide = fixture.music.appendingPathComponent("other-guide")
        try FileManager.default.copyItem(at: fixture.guide, to: otherGuide)
        await assertError(.invalidProposal) {
            try await MidiReviewDecision.accept(for: second, source: fixture.source, guide: otherGuide, expectedRevision: 1, musicRoot: fixture.music)
        }
        XCTAssertEqual(try Data(contentsOf: fixture.state), state)
    }

    func testMixedPartsInCurrentSelectionOrHistoryAreRejected() async throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let bass = try await fixture.publish(pitch: 40)
        let vocals = try await fixture.publish(pitch: 45, part: "vocals")
        _ = try await fixture.accept(bass, 0)
        await assertError(.incompatibleSelection) { try await fixture.accept(vocals, 1) }
        _ = try await fixture.undo(bass, 1)
        let switched = try await fixture.accept(vocals, 2)
        XCTAssertEqual(switched.acceptedVersion, vocals.version)
        // Simulate a canonical state with history from another part, as an older client could write.
        try fixture.writeState(revision: 2, accepted: vocals.version, history: [nil, bass.version])
        let tampered = try Data(contentsOf: fixture.state)
        await assertError(.incompatibleSelection) { try await fixture.load(vocals) }
        await assertError(.incompatibleSelection) { try await fixture.undo(vocals, 2) }
        XCTAssertEqual(try Data(contentsOf: fixture.state), tampered)
    }

    func testStateChecksumHistoryAndLinksAreRejected() async throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let proposal = try await fixture.publish(pitch: 40)
        _ = try await fixture.accept(proposal, 0)
        let original = try Data(contentsOf: fixture.state)
        let damaged = String(decoding: original, as: UTF8.self).replacingOccurrences(of: "\"revision\":1", with: "\"revision\":2")
        try Data(damaged.utf8).write(to: fixture.state)
        await assertError(.invalidState) { try await fixture.load(proposal) }
        try fixture.writeState(revision: 3, accepted: proposal.version, history: [nil, proposal.version, proposal.version])
        await assertError(.invalidState) { try await fixture.load(proposal) }
        try original.write(to: fixture.state)
        for path in [fixture.state, fixture.folder.appendingPathComponent(".lock")] {
            let outside = fixture.root.appendingPathComponent(UUID().uuidString)
            try FileManager.default.moveItem(at: path, to: outside)
            let bytes = try Data(contentsOf: outside)
            try FileManager.default.createSymbolicLink(at: path, withDestinationURL: outside)
            await assertError(.invalidLocation) { try await fixture.undo(proposal, 1) }
            XCTAssertEqual(try Data(contentsOf: outside), bytes)
            try FileManager.default.removeItem(at: path)
            try FileManager.default.linkItem(at: outside, to: path)
            await assertError(.invalidLocation) { try await fixture.undo(proposal, 1) }
            try FileManager.default.removeItem(at: path)
            try FileManager.default.moveItem(at: outside, to: path)
        }
        let moved = fixture.root.appendingPathComponent("outside-request")
        try FileManager.default.moveItem(at: fixture.folder, to: moved)
        try FileManager.default.createSymbolicLink(at: fixture.folder, withDestinationURL: moved)
        await assertError(.invalidLocation) { try await fixture.undo(proposal, 1) }
        XCTAssertEqual(try Data(contentsOf: moved.appendingPathComponent("state.json")), original)
    }

    func testExportAcceptedBytesAndDecisionSurviveUndo() async throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let first = try await fixture.publish(pitch: 40)
        let second = try await fixture.publish(pitch: 45)
        let origins = [fixture.source, fixture.base("bass"), fixture.request, first.midiURL, second.midiURL]
        let originalBytes = try origins.map { try Data(contentsOf: $0) }

        await assertError(.notAccepted) { try await fixture.export(first, 0) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.exports.path))
        let accepted = try await fixture.accept(first, 0)
        let state = try Data(contentsOf: fixture.state)
        await assertError(.staleRevision) { try await fixture.export(first, 0) }
        await assertError(.notAccepted) { try await fixture.export(second, 1) }
        let firstExport = try await fixture.export(first, 1)
        XCTAssertEqual(firstExport.path, fixture.exports.appendingPathComponent(fixture.exportName(first)).path)
        XCTAssertEqual(try Data(contentsOf: firstExport), first.midiData)
        XCTAssertEqual(try Data(contentsOf: fixture.state), state)
        let loaded = try await fixture.load(first)
        XCTAssertEqual(loaded, accepted)

        _ = try await fixture.accept(second, 1)
        await assertError(.staleRevision) { try await fixture.export(first, 1) }
        await assertError(.notAccepted) { try await fixture.export(first, 2) }
        let secondExport = try await fixture.export(second, 2)
        XCTAssertEqual(try Data(contentsOf: secondExport), second.midiData)

        _ = try await fixture.undo(second, 2)
        let previous = try await fixture.export(first, 3)
        XCTAssertNotEqual(previous, firstExport)
        XCTAssertEqual(try Data(contentsOf: previous), first.midiData)
        _ = try await fixture.undo(first, 3)
        let finalState = try Data(contentsOf: fixture.state)
        await assertError(.notAccepted) { try await fixture.export(first, 4) }
        XCTAssertEqual(try Data(contentsOf: fixture.state), finalState)
        XCTAssertEqual(try Data(contentsOf: firstExport), first.midiData)
        XCTAssertEqual(try Data(contentsOf: secondExport), second.midiData)
        XCTAssertEqual(try origins.map { try Data(contentsOf: $0) }, originalBytes)
    }

    func testExportRejectsChangedOrLinkedOriginsAndProposal() async throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let proposal = try await fixture.publish(pitch: 40)
        _ = try await fixture.accept(proposal, 0)
        let state = try Data(contentsOf: fixture.state)
        for path in [fixture.source, fixture.base("bass"), fixture.request, proposal.midiURL] {
            let original = try Data(contentsOf: path)
            try (original + Data([0])).write(to: path)
            await assertError(.invalidProposal) { try await fixture.export(proposal, 1) }
            try original.write(to: path)

            let outside = fixture.root.appendingPathComponent(UUID().uuidString)
            try FileManager.default.moveItem(at: path, to: outside)
            try FileManager.default.createSymbolicLink(at: path, withDestinationURL: outside)
            await assertError(.invalidProposal) { try await fixture.export(proposal, 1) }
            XCTAssertEqual(try Data(contentsOf: outside), original)
            try FileManager.default.removeItem(at: path)
            try FileManager.default.moveItem(at: outside, to: path)
        }
        let forged = MidiProposal(requestID: proposal.requestID, version: proposal.version, part: proposal.part,
                                  midiURL: proposal.midiURL, midiData: proposal.midiData + Data([0]),
                                  noteCount: proposal.noteCount, duration: proposal.duration, channel: proposal.channel)
        await assertError(.invalidProposal) { try await fixture.export(forged, 1) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.exports.path))
        XCTAssertEqual(try Data(contentsOf: fixture.state), state)
    }

    func testExportRejectsLinkedDirectoryAndNeverReplacesExistingEntries() async throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let proposal = try await fixture.publish(pitch: 40)
        _ = try await fixture.accept(proposal, 0)
        let state = try Data(contentsOf: fixture.state)
        let outside = fixture.root.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false)
        let sentinel = outside.appendingPathComponent("existing.mid")
        let sentinelBytes = Data("external file".utf8)
        try sentinelBytes.write(to: sentinel)
        try FileManager.default.createSymbolicLink(at: fixture.exports, withDestinationURL: outside)
        await assertError(.invalidLocation) { try await fixture.export(proposal, 1) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outside.path), ["existing.mid"])
        try FileManager.default.removeItem(at: fixture.exports)
        try FileManager.default.createDirectory(at: fixture.exports, withIntermediateDirectories: false)

        let first = fixture.exports.appendingPathComponent(fixture.exportName(proposal))
        let second = fixture.exports.appendingPathComponent(fixture.exportName(proposal, suffix: " (2)"))
        let third = fixture.exports.appendingPathComponent(fixture.exportName(proposal, suffix: " (3)"))
        let fourth = fixture.exports.appendingPathComponent(fixture.exportName(proposal, suffix: " (4)"))
        try FileManager.default.createSymbolicLink(at: first, withDestinationURL: sentinel)
        try FileManager.default.linkItem(at: sentinel, to: second)
        let existing = Data("existing export".utf8)
        try existing.write(to: third)
        try FileManager.default.createSymbolicLink(at: fourth, withDestinationURL: outside.appendingPathComponent("missing.mid"))

        async let a = fixture.export(proposal, 1)
        async let b = fixture.export(proposal, 1)
        let exported = try await [a, b]
        XCTAssertEqual(Set(exported.map(\.lastPathComponent)), Set([
            fixture.exportName(proposal, suffix: " (5)"),
            fixture.exportName(proposal, suffix: " (6)")
        ]))
        for url in exported {
            XCTAssertEqual(try Data(contentsOf: url), proposal.midiData)
        }
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: first.path), sentinel.path)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: fourth.path), outside.appendingPathComponent("missing.mid").path)
        XCTAssertEqual(try Data(contentsOf: sentinel), sentinelBytes)
        XCTAssertEqual(try Data(contentsOf: second), sentinelBytes)
        XCTAssertEqual(try Data(contentsOf: third), existing)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.exports.path).count, 6)
        XCTAssertEqual(try Data(contentsOf: fixture.state), state)
    }

    /// Set the same publisher environment as MidiProposalReaderTests to exercise actual Python state
    /// transitions in both directions. This runs entirely inside the test's temporary directory.
    func testPythonAndSwiftReadAndWriteTheSameState() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let python = env["MOCA_PROPOSAL_PYTHON"], let repository = env["MOCA_PROPOSAL_PYTHON_ROOT"] else {
            throw XCTSkip("Python publisher location not configured")
        }
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let first = try await fixture.publish(pitch: 40)
        let second = try await fixture.publish(pitch: 45)
        _ = try await fixture.accept(first, 0)

        func runPython(_ code: String) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: python)
            process.currentDirectoryURL = URL(fileURLWithPath: repository)
            process.arguments = ["-B", "-c", """
                import pathlib, sys
                from scripts.night import midi_proposal as p
                dest, music = map(pathlib.Path, sys.argv[1:3])
                request, first, second = sys.argv[3:6]
                """ + "\n" + code, fixture.destination.path, fixture.music.path, fixture.id, first.version, second.version]
            try process.run()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0)
        }
        try runPython("""
            assert p.load_state(dest, request)['acceptedVersion'] == first
            state = p.accept(dest, music, request, second, 1)
            assert state['revision'] == 2 and state['history'] == [None, first]
            """)
        let loaded = try await fixture.load(second)
        XCTAssertEqual(loaded, .init(revision: 2, acceptedVersion: second.version))
        let previous = try await fixture.undo(second, 2)
        XCTAssertEqual(previous, .init(revision: 3, acceptedVersion: first.version))
        try runPython("""
            state = p.load_state(dest, request)
            assert state['revision'] == 3 and state['acceptedVersion'] == first
            state = p.undo(dest, music, request, 3)
            assert state['revision'] == 4 and state['acceptedVersion'] is None and state['history'] == []
            """)
        let final = try await fixture.load(first)
        XCTAssertEqual(final, .init(revision: 4, acceptedVersion: nil))
    }

    private func assertError<T>(_ expected: MidiReviewDecision.Error, file: StaticString = #filePath, line: UInt = #line,
                                _ operation: () async throws -> T) async {
        do {
            _ = try await operation()
            XCTFail("Expected review decision error", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? MidiReviewDecision.Error, expected, file: file, line: line)
        }
    }
}
