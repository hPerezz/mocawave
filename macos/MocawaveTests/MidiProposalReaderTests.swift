import CryptoKit
import Foundation
import XCTest
@testable import Mocawave

final class MidiProposalReaderTests: XCTestCase {
    private struct Fixture {
        let root: URL
        let music: URL
        let source: URL
        let guide: URL
        let request: URL
        let proposals: URL
        let id = UUID().uuidString

        init() throws {
            root = canonicalTemporaryDirectory().appendingPathComponent(UUID().uuidString)
            music = root.appendingPathComponent("Music")
            source = music.appendingPathComponent("song.wav")
            guide = music.appendingPathComponent("guide")
            let midiRoot = music.appendingPathComponent("Mocawave/MIDI")
            request = midiRoot.appendingPathComponent("Review/\(id).json")
            proposals = midiRoot.appendingPathComponent("Proposals")
            for directory in [guide, request.deletingLastPathComponent(), proposals] {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            }
            try Data("synthetic audio".utf8).write(to: source)
            try json(["id": id, "note": "Check this passage", "seconds": 0,
                      "source": source.path, "guide": guide.path]).write(to: request)
            for (part, channel) in [("bass", 0), ("vocals", 1), ("drums", 9)] {
                try writeMidi(pitch: 40, channel: channel).write(to: base(part))
            }
        }

        func base(_ part: String) -> URL { guide.appendingPathComponent(part + ".mid") }

        func publish(part: String = "bass", channel: Int = 0, pitch: UInt8 = 45,
                     mutate: ((inout [String: Any]) -> Void)? = nil) throws -> URL {
            let data = writeMidi(pitch: pitch, channel: channel)
            var info: [String: Any] = [
                "schema": 1, "requestId": id, "requestSha256": sha(try Data(contentsOf: request)),
                "part": part, "duration": 1, "source": ["path": source.path, "sha256": sha(try Data(contentsOf: source))],
                "base": ["path": base(part).path, "sha256": sha(try Data(contentsOf: base(part)))],
                "midi": "proposal.mid", "validation": ["sha256": sha(data), "part": part, "notes": 1,
                    "duration": 1, "channel": channel, "tempo": 500_000, "ticks_per_beat": 480]
            ]
            mutate?(&info)
            return try store(json(info), midi: data)
        }

        func store(_ metadata: Data, midi: Data) throws -> URL {
            let version = sha(metadata)
            let directory = proposals.appendingPathComponent(id + "/versions/" + version)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var manifest = Data(metadata.dropLast())
            manifest.append(contentsOf: ",\"version\":\"\(version)\"}".utf8)
            try manifest.write(to: directory.appendingPathComponent("proposal.json"))
            try midi.write(to: directory.appendingPathComponent("proposal.mid"))
            return directory
        }

        func scan(part: String = "bass", source: URL? = nil, guide: URL? = nil) async -> [MidiProposal] {
            await MidiProposalReader.proposals(for: source ?? self.source, guide: guide ?? self.guide, part: part, musicRoot: music)
        }
    }

    #if MOCA_LIVE_DEV
    @MainActor
    func testAsyncPanelPublicationAndLatePairLifecycle() async throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let context = MidiProposalComparison.Context(
            source: fixture.source,
            set: MidiSet(directory: fixture.guide, manifest: MidiManifest(
                version: 26, bpm: 120, tick0Seconds: 0,
                source: .init(path: fixture.source.path, size: 1),
                parts: ["bass": .init(midi: "bass.mid")], files: [])),
            kind: .bass)
        var comparison = MidiProposalComparison()
        var publications = MidiProposalPolling()
        var renders = MidiProposalPolling()
        let token = comparison.begin(context)

        let firstFolder = try fixture.publish()
        let firstStamp = await MidiProposalReader.publicationStamp(source: fixture.source, guide: fixture.guide,
                                                                    part: "bass", musicRoot: fixture.music)
        XCTAssertTrue(publications.changed(firstStamp))
        let first = await MidiProposalPreview.prepare(await fixture.scan(), guideBPM: 120)
        comparison.finish(first, token: token)
        let selected = try XCTUnwrap(first.first)
        XCTAssertNil(comparison.selected(for: context))
        comparison.select(selected.id, for: context)

        let pairContext = try XCTUnwrap(comparison.pairContext(for: context))
        let missingStamp = await MidiProposalReader.previewStamp(for: selected.proposal)
        XCTAssertTrue(renders.changed(missingStamp))
        let missingToken = try XCTUnwrap(comparison.beginPairCheck(pairContext))
        let missing = await MidiPreviewPairReader.pair(for: selected.proposal, source: fixture.source,
                                                        guide: fixture.guide, musicRoot: fixture.music)
        XCTAssertNil(missing)
        comparison.finishPairCheck(missing, token: missingToken)
        XCTAssertEqual(comparison.pairAvailability(for: context), .visualOnly)
        XCTAssertFalse(renders.changed(missingStamp))

        let folder = firstFolder.appendingPathComponent("preview-v1")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let baseAudio = try XCTUnwrap(Data(base64Encoded: "ZkxhQwAAACISABIAAAAQAAASCsRDcAAArETp4vwq0RAWUDR6Y/W7OwwNhAAALAwAAABMYXZmNjIuMy4xMDABAAAAFAAAAGVuY29kZXI9TGF2ZjYyLjMuMTAw//hZHAA/AAAAAAAAAABRuf/4WRwBOAAAAAAAAAAAIo3/+FkcAjEAAAAAAAAAALfR//hZHAM2AAAAAAAAAADE5f/4WRwEIwAAAAAAAAAAHWz/+FkcBSQAAAAAAAAAAG5Y//hZHAYtAAAAAAAAAAD7BP/4WRwHKgAAAAAAAAAAiDD/+FkcCAcAAAAAAAAAAMgT//h5HAkKQygAAAAAAAAAAGAU"))
        let proposalAudio = try XCTUnwrap(Data(base64Encoded: "ZkxhQwAAACISABIAAAAQAAASCsRDcAAArETp4vwq0RAWUDR6Y/W7OwwNhAAAPgwAAABMYXZmNjIuMy4xMDACAAAADgAAAHRpdGxlPXByb3Bvc2FsFAAAAGVuY29kZXI9TGF2ZjYyLjMuMTAw//hZHAA/AAAAAAAAAABRuf/4WRwBOAAAAAAAAAAAIo3/+FkcAjEAAAAAAAAAALfR//hZHAM2AAAAAAAAAADE5f/4WRwEIwAAAAAAAAAAHWz/+FkcBSQAAAAAAAAAAG5Y//hZHAYtAAAAAAAAAAD7BP/4WRwHKgAAAAAAAAAAiDD/+FkcCAcAAAAAAAAAAMgT//h5HAkKQygAAAAAAAAAAGAU"))
        try baseAudio.write(to: folder.appendingPathComponent("base.flac"))
        try proposalAudio.write(to: folder.appendingPathComponent("proposal.flac"))
        try json(["schema": 1, "requestId": fixture.id, "version": selected.version, "part": "bass",
                  "sourceSha256": sha(try Data(contentsOf: fixture.source)),
                  "baseSha256": sha(try Data(contentsOf: fixture.base("bass"))),
                  "proposalSha256": sha(selected.proposal.midiData), "sampleRate": 44100,
                  "frames": 44100, "gain": 0.8, "baseAudioSha256": sha(baseAudio),
                  "proposalAudioSha256": sha(proposalAudio)]).write(to: folder.appendingPathComponent("preview.json"))
        let lateStamp = await MidiProposalReader.previewStamp(for: selected.proposal)
        XCTAssertTrue(renders.changed(lateStamp))
        let lateToken = try XCTUnwrap(comparison.beginPairCheck(pairContext))

        _ = try fixture.publish(pitch: 49)
        let newStamp = await MidiProposalReader.publicationStamp(source: fixture.source, guide: fixture.guide,
                                                                  part: "bass", musicRoot: fixture.music)
        XCTAssertTrue(publications.changed(newStamp))
        let refreshed = await MidiProposalPreview.prepare(await fixture.scan(), guideBPM: 120)
        comparison.finish(refreshed, token: token)
        XCTAssertEqual(comparison.previews(for: context).count, 2)
        XCTAssertEqual(comparison.selected(for: context)?.id, selected.id)
        let result = await MidiPreviewPairReader.pair(for: selected.proposal, source: fixture.source,
                                                       guide: fixture.guide, musicRoot: fixture.music)
        let verified = try XCTUnwrap(result)
        comparison.finishPairCheck(verified, token: lateToken)
        XCTAssertEqual(comparison.pairAvailability(for: context), .ready(verified))

        let obsoleteToken = try XCTUnwrap(comparison.beginPairCheck(pairContext))
        let newContext = MidiProposalComparison.Context(source: fixture.music.appendingPathComponent("other.wav"),
                                                        set: context.set, kind: .bass)
        _ = comparison.begin(newContext)
        comparison.finish(refreshed, token: token)
        comparison.finishPairCheck(verified, token: obsoleteToken)
        XCTAssertTrue(comparison.previews(for: newContext).isEmpty)
        XCTAssertEqual(comparison.pairAvailability(for: newContext), .none)
    }
    #endif

    func testVerifiedReviewRangeUsesSourceTimelineAndIgnoresPlayhead() async throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        _ = try fixture.publish()
        let initial = await fixture.scan()
        let withoutRange = try XCTUnwrap(initial.first)
        XCTAssertNil(withoutRange.reviewRange)
        XCTAssertNil(withoutRange.reviewLoop(trackDuration: 10))

        var request = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fixture.request)) as? [String: Any])
        request["seconds"] = 0
        request["rangeSeconds"] = [2.0, 4.0]
        try json(request).write(to: fixture.request)
        let published = try fixture.publish()
        let results = await fixture.scan()
        XCTAssertEqual(results.map(\.version), [published.lastPathComponent])
        let proposal = try XCTUnwrap(results.first)
        XCTAssertEqual(proposal.reviewRange, 2.0..<4.0)
        XCTAssertEqual(proposal.reviewLoop(trackDuration: 4), 2.0..<4.0)
        XCTAssertEqual(proposal.duration, 1)
        XCTAssertNil(proposal.reviewLoop(trackDuration: 3.99))
        XCTAssertNil(proposal.reviewLoop(trackDuration: .infinity))
        XCTAssertNil(proposal.reviewLoop(trackDuration: .nan))

        request["rangeSeconds"] = [2.0, 2.125]
        try json(request).write(to: fixture.request)
        _ = try fixture.publish()
        let short = await fixture.scan()
        XCTAssertEqual(short.first?.reviewRange, 2.0..<2.125)
        XCTAssertNil(short.first?.reviewLoop(trackDuration: 10))

        for invalidRange in [[-1.0, 2.0], [2.0, 1.0], [2.0, 2.0], [2.0]] {
            request["rangeSeconds"] = invalidRange
            try json(request).write(to: fixture.request)
            _ = try fixture.publish()
            let invalid = await fixture.scan()
            XCTAssertTrue(invalid.isEmpty)
        }
    }

    func testPublicationStampAndExplicitPart() async throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let initial = await MidiProposalReader.publicationStamp(source: fixture.source, guide: fixture.guide, part: "bass", musicRoot: fixture.music)
        var request = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fixture.request)) as? [String: Any])
        request["part"] = "bass"
        try json(request).write(to: fixture.request)
        let version = try fixture.publish()
        _ = try fixture.publish(part: "vocals", channel: 1)
        let updated = await MidiProposalReader.publicationStamp(source: fixture.source, guide: fixture.guide, part: "bass", musicRoot: fixture.music)
        XCTAssertNotEqual(initial, updated)
        let bass = await fixture.scan()
        XCTAssertEqual(bass.map(\.version), [version.lastPathComponent])
        let vocals = await fixture.scan(part: "vocals")
        XCTAssertTrue(vocals.isEmpty)
        let same = await MidiProposalReader.publicationStamp(source: fixture.source, guide: fixture.guide, part: "bass", musicRoot: fixture.music)
        XCTAssertEqual(updated, same)
        let beforeRender = await MidiProposalReader.previewStamp(for: try XCTUnwrap(bass.first))
        let folder = version.appendingPathComponent("preview-v1")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("synthetic".utf8).write(to: folder.appendingPathComponent("preview.json"))
        let afterRender = await MidiProposalReader.previewStamp(for: try XCTUnwrap(bass.first))
        XCTAssertNotEqual(beforeRender, afterRender)
        request["part"] = NSNull()
        try json(request).write(to: fixture.request)
        _ = try fixture.publish(pitch: 50)
        let invalid = await fixture.scan()
        XCTAssertTrue(invalid.isEmpty)
    }

    func testFiltersSourceGuidePartAndNeverSelectsAProposal() async throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let first = try fixture.publish()
        let second = try fixture.publish(pitch: 47)
        let vocals = try fixture.publish(part: "vocals", channel: 1)
        let drums = try fixture.publish(part: "drums", channel: 9)
        let state = fixture.proposals.appendingPathComponent(fixture.id + "/state.json")
        let fakeSelection = Data("{\"acceptedVersion\":\"\(first.lastPathComponent)\"}".utf8)
        try fakeSelection.write(to: state)
        let bassResults = await fixture.scan()
        XCTAssertEqual(bassResults.map(\.version), [first, second].map(\.lastPathComponent).sorted())
        XCTAssertEqual(bassResults.map(\.noteCount), [1, 1])
        for proposal in bassResults {
            XCTAssertEqual(proposal.requestID, fixture.id)
            XCTAssertEqual(proposal.channel, 0)
            XCTAssertEqual(proposal.part, "bass")
            XCTAssertEqual(proposal.midiData, try Data(contentsOf: proposal.midiURL))
        }
        let vocalResults = await fixture.scan(part: "vocals")
        let drumResults = await fixture.scan(part: "drums")
        XCTAssertEqual(vocalResults.map(\.version), [vocals.lastPathComponent])
        XCTAssertEqual(vocalResults.map(\.channel), [1])
        XCTAssertEqual(drumResults.map(\.version), [drums.lastPathComponent])
        XCTAssertEqual(drumResults.map(\.channel), [9])
        let otherSource = fixture.music.appendingPathComponent("other.wav")
        try Data(contentsOf: fixture.source).write(to: otherSource)
        let otherGuide = fixture.music.appendingPathComponent("other-guide")
        try FileManager.default.copyItem(at: fixture.guide, to: otherGuide)
        let noSource = await fixture.scan(source: otherSource)
        let noGuide = await fixture.scan(guide: otherGuide)
        let noPart = await fixture.scan(part: "other")
        XCTAssertTrue(noSource.isEmpty)
        XCTAssertTrue(noGuide.isEmpty)
        XCTAssertTrue(noPart.isEmpty)
        XCTAssertEqual(try Data(contentsOf: state), fakeSelection)
        XCTAssertEqual(try Data(contentsOf: fixture.base("bass")), writeMidi(pitch: 40, channel: 0))
    }

    func testChangesToSourceRequestBaseManifestAndProposalAreRejected() async throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let folder = try fixture.publish()
        let initial = await fixture.scan()
        XCTAssertEqual(initial.count, 1)
        for path in [fixture.source, fixture.request, fixture.base("bass"),
                     folder.appendingPathComponent("proposal.json"), folder.appendingPathComponent("proposal.mid")] {
            let original = try Data(contentsOf: path)
            var changed = original
            changed.append(0x20)
            try changed.write(to: path)
            let results = await fixture.scan()
            XCTAssertTrue(results.isEmpty, path.lastPathComponent)
            try original.write(to: path)
        }
        let restored = await fixture.scan()
        XCTAssertEqual(restored, initial)
    }

    func testRehashedAmbiguousMetadataWrongChannelAndUntrustedPathsAreRejected() async throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let valid = try fixture.publish()
        let wrong = try fixture.publish(channel: 1) { info in
            var validation = info["validation"] as! [String: Any]
            validation["channel"] = 0  // Version and file hash are correct, but MIDI notes are on the wrong channel.
            info["validation"] = validation
        }
        _ = try fixture.publish(pitch: 46) { $0["midi"] = "../proposal.mid" }
        _ = try fixture.publish(pitch: 47) { $0["source"] = ["path": "/tmp/song.wav", "sha256": String(repeating: "0", count: 64)] }
        let manifest = try Data(contentsOf: valid.appendingPathComponent("proposal.json"))
        let raw = try XCTUnwrap(String(data: manifest, encoding: .utf8))
        let metadata = try XCTUnwrap(raw.components(separatedBy: ",\"version\":").first) + "}"
        let duplicate = metadata.replacingOccurrences(of: "\"schema\":1", with: "\"schema\":1,\"schem\\u0061\":1")
        XCTAssertNotEqual(duplicate, metadata)
        _ = try fixture.store(Data(duplicate.utf8), midi: writeMidi(pitch: 45, channel: 0))
        let results = await fixture.scan()
        XCTAssertEqual(results.map(\.version), [valid.lastPathComponent], wrong.path)
    }

    func testRejectsSymlinksAtEveryLevel() async throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let folder = try fixture.publish()
        let paths = [fixture.music, fixture.music.appendingPathComponent("Mocawave"), fixture.proposals,
                     fixture.proposals.appendingPathComponent(fixture.id), folder.deletingLastPathComponent(), folder,
                     folder.appendingPathComponent("proposal.json"), folder.appendingPathComponent("proposal.mid"),
                     fixture.request.deletingLastPathComponent(), fixture.request, fixture.source,
                     fixture.guide, fixture.base("bass")]
        for path in paths {
            let alternate = path.deletingLastPathComponent().appendingPathComponent("displaced-" + UUID().uuidString)
            try FileManager.default.moveItem(at: path, to: alternate)
            try FileManager.default.createSymbolicLink(at: path, withDestinationURL: alternate)
            let results = await fixture.scan()
            XCTAssertTrue(results.isEmpty, path.path)
            try FileManager.default.removeItem(at: path)
            try FileManager.default.moveItem(at: alternate, to: path)
        }
        let restored = await fixture.scan()
        XCTAssertEqual(restored.count, 1)
    }

    /// Run against the actual Python publisher by setting MOCA_PROPOSAL_PYTHON and
    /// MOCA_PROPOSAL_PYTHON_ROOT (the Python repository root) in an unsandboxed test process.
    func testPythonPublishedFixtureWithUnicodeAndFractionalDuration() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let python = env["MOCA_PROPOSAL_PYTHON"], let repository = env["MOCA_PROPOSAL_PYTHON_ROOT"] else {
            throw XCTSkip("Python publisher location not configured")
        }
        let root = canonicalTemporaryDirectory().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: python)
        process.currentDirectoryURL = URL(fileURLWithPath: repository)
        process.arguments = ["-B", "-c", """
            import hashlib, json, pathlib, sys, uuid, mido
            from scripts.night import midi_proposal
            music = pathlib.Path(sys.argv[1]) / 'Music'
            guide = music / 'guia_é_🎶'
            guide.mkdir(parents=True)
            source = music / 'música_🎵.wav'
            source.write_bytes(b'synthetic audio')
            request_id = str(uuid.uuid4()).upper()
            request = music / 'Mocawave' / 'MIDI' / 'Review' / (request_id + '.json')
            request.parent.mkdir(parents=True)
            request.write_text(json.dumps(dict(id=request_id, note='Revisão', seconds=0.25, source=str(source), guide=str(guide))))
            def sha(path): return hashlib.sha256(path.read_bytes()).hexdigest()
            def midi(path, channel, pitch):
                mid = mido.MidiFile(type=0, ticks_per_beat=480)
                track = mid.add_track()
                track.append(mido.MetaMessage('set_tempo', tempo=510001))
                track.append(mido.Message('note_on', channel=channel, note=pitch, velocity=60))
                track.append(mido.Message('note_off', channel=channel, note=pitch, time=960))
                mid.save(path)
            for part, channel in [('bass', 0), ('vocals', 1), ('drums', 9)]:
                base = guide / (part + '.mid')
                midi(base, channel, 40)
                candidate = music / 'candidate.mid'
                midi(candidate, channel, 45)
                midi_proposal.publish_proposal(music / 'Mocawave/MIDI/Proposals', music, request_id,
                    sha(request), sha(source), sha(base), part, 1.020002, candidate)
            """, root.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let music = root.appendingPathComponent("Music")
        for (part, channel) in [("bass", 0), ("vocals", 1), ("drums", 9)] {
            let results = await MidiProposalReader.proposals(for: music.appendingPathComponent("música_🎵.wav"),
                guide: music.appendingPathComponent("guia_é_🎶"), part: part, musicRoot: music)
            let result = try XCTUnwrap(results.first)
            XCTAssertEqual(results.count, 1)
            XCTAssertEqual(result.duration, 1.020002, accuracy: 0.000001)
            XCTAssertEqual(result.channel, channel)
            XCTAssertEqual(result.noteCount, 1)
        }
    }
}

private func sha(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

private func json(_ values: [String: Any]) throws -> Data {
    try JSONSerialization.data(withJSONObject: values, options: [.sortedKeys, .withoutEscapingSlashes])
}

private func writeMidi(pitch: UInt8, channel: Int) -> Data {
    let ch = UInt8(channel)
    let track: [UInt8] = [0, 0xFF, 0x51, 3, 0x07, 0xA1, 0x20,
                          0, 0x90 | ch, pitch, 60, 0x87, 0x40, 0x80 | ch, pitch, 0,
                          0, 0xFF, 0x2F, 0]
    return Data([77, 84, 104, 100, 0, 0, 0, 6, 0, 0, 0, 1, 1, 0xE0,
                 77, 84, 114, 107, 0, 0, 0, UInt8(track.count)] + track)
}

private func canonicalTemporaryDirectory() -> URL {
    // Foundation may shorten /private/var to the symlink /var. The reader intentionally
    // refuses symlinks, so these fixtures use the actual path returned by realpath.
    let path = FileManager.default.temporaryDirectory.path
    guard let canonical = realpath(path, nil) else { return URL(fileURLWithPath: path) }
    defer { free(canonical) }
    return URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
}
