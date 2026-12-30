import CryptoKit
import Foundation
import XCTest
@testable import Mocawave

final class MidiPreviewPairTests: XCTestCase {
    private struct Fixture {
        let root: URL
        let source: URL
        let guide: URL
        let preview: URL
        let metadata: [String: Any]

        init() throws {
            let temp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            root = temp.appendingPathComponent(UUID().uuidString)
            source = root.appendingPathComponent("song.wav")
            guide = root.appendingPathComponent("guide")
            let id = UUID().uuidString
            let queue = root.appendingPathComponent("Mocawave/MIDI/Review")
            let request = queue.appendingPathComponent(id + ".json")
            for directory in [guide, queue] {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            }
            let original = Data("audio original".utf8)
            let base = Self.midi(40)
            let proposal = Self.midi(45)
            try original.write(to: source)
            try base.write(to: guide.appendingPathComponent("bass.mid"))
            let requestBytes = try Self.json(["id": id, "note": "Compare", "seconds": 0, "source": source.path, "guide": guide.path])
            try requestBytes.write(to: request)
            let manifest = try Self.json([
                "schema": 1, "requestId": id, "requestSha256": Self.sha(requestBytes),
                "part": "bass", "duration": 1,
                "source": ["path": source.path, "sha256": Self.sha(original)],
                "base": ["path": guide.appendingPathComponent("bass.mid").path, "sha256": Self.sha(base)],
                "midi": "proposal.mid",
                "validation": ["sha256": Self.sha(proposal), "part": "bass", "notes": 1,
                               "duration": 1, "channel": 0, "tempo": 500_000, "ticks_per_beat": 480]
            ])
            let version = Self.sha(manifest)
            let directory = root.appendingPathComponent("Mocawave/MIDI/Proposals/\(id)/versions/\(version)")
            preview = directory.appendingPathComponent("preview-v1")
            try FileManager.default.createDirectory(at: preview, withIntermediateDirectories: true)
            let published = Data(manifest.dropLast()) + Data(",\"version\":\"\(version)\"}".utf8)
            try published.write(to: directory.appendingPathComponent("proposal.json"))
            try proposal.write(to: directory.appendingPathComponent("proposal.mid"))
            // One second of 24-bit 44.1 kHz stereo silence, with distinct metadata tags.
            let baseAudio = Data(base64Encoded: "ZkxhQwAAACISABIAAAAQAAASCsRDcAAArETp4vwq0RAWUDR6Y/W7OwwNhAAALAwAAABMYXZmNjIuMy4xMDABAAAAFAAAAGVuY29kZXI9TGF2ZjYyLjMuMTAw//hZHAA/AAAAAAAAAABRuf/4WRwBOAAAAAAAAAAAIo3/+FkcAjEAAAAAAAAAALfR//hZHAM2AAAAAAAAAADE5f/4WRwEIwAAAAAAAAAAHWz/+FkcBSQAAAAAAAAAAG5Y//hZHAYtAAAAAAAAAAD7BP/4WRwHKgAAAAAAAAAAiDD/+FkcCAcAAAAAAAAAAMgT//h5HAkKQygAAAAAAAAAAGAU")!
            let proposalAudio = Data(base64Encoded: "ZkxhQwAAACISABIAAAAQAAASCsRDcAAArETp4vwq0RAWUDR6Y/W7OwwNhAAAPgwAAABMYXZmNjIuMy4xMDACAAAADgAAAHRpdGxlPXByb3Bvc2FsFAAAAGVuY29kZXI9TGF2ZjYyLjMuMTAw//hZHAA/AAAAAAAAAABRuf/4WRwBOAAAAAAAAAAAIo3/+FkcAjEAAAAAAAAAALfR//hZHAM2AAAAAAAAAADE5f/4WRwEIwAAAAAAAAAAHWz/+FkcBSQAAAAAAAAAAG5Y//hZHAYtAAAAAAAAAAD7BP/4WRwHKgAAAAAAAAAAiDD/+FkcCAcAAAAAAAAAAMgT//h5HAkKQygAAAAAAAAAAGAU")!
            try baseAudio.write(to: preview.appendingPathComponent("base.flac"))
            try proposalAudio.write(to: preview.appendingPathComponent("proposal.flac"))
            metadata = ["schema": 1, "requestId": id, "version": version, "part": "bass",
                        "sourceSha256": Self.sha(original), "baseSha256": Self.sha(base),
                        "proposalSha256": Self.sha(proposal), "sampleRate": 44100,
                        "frames": 44100, "gain": 0.8, "baseAudioSha256": Self.sha(baseAudio),
                        "proposalAudioSha256": Self.sha(proposalAudio)]
            try updateMetadata()
        }

        func updateMetadata(_ changes: [String: Any] = [:]) throws {
            let updated = metadata.merging(changes) { _, value in value }
            try Self.json(updated).write(to: preview.appendingPathComponent("preview.json"))
        }

        func proposal() async throws -> MidiProposal {
            let found = await MidiProposalReader.proposals(for: source, guide: guide, part: "bass", musicRoot: root)
            return try XCTUnwrap(found.first)
        }

        func read(_ proposal: MidiProposal, source: URL? = nil) async -> MidiPreviewPair? {
            await MidiPreviewPairReader.pair(for: proposal, source: source ?? self.source, guide: guide, musicRoot: root)
        }

        private static func json(_ object: [String: Any]) throws -> Data {
            try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        }

        static func sha(_ data: Data) -> String {
            SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }

        private static func midi(_ pitch: UInt8) -> Data {
            let track: [UInt8] = [0, 0xFF, 0x51, 3, 0x07, 0xA1, 0x20,
                                  0, 0x90, pitch, 60, 0x87, 0x40, 0x80, pitch, 0, 0, 0xFF, 0x2F, 0]
            return Data([77, 84, 104, 100, 0, 0, 0, 6, 0, 0, 0, 1, 1, 0xE0,
                         77, 84, 114, 107, 0, 0, 0, UInt8(track.count)] + track)
        }
    }

    func testReadsPublishedPairAndRejectsDivergentMetadata() async throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let proposal = try await fixture.proposal()
        let result = await fixture.read(proposal)
        let pair = try XCTUnwrap(result)
        XCTAssertEqual(pair.frames, 44100)
        XCTAssertEqual(pair.duration, 1)
        XCTAssertEqual(pair.gain, 0.8)
        XCTAssertEqual(pair.baseURL, fixture.preview.appendingPathComponent("base.flac"))
        XCTAssertEqual(pair.proposalURL, fixture.preview.appendingPathComponent("proposal.flac"))
        for change: [String: Any] in [
            ["frames": 44099], ["gain": 0], ["sampleRate": 48000], ["part": "vocals"],
            ["requestId": UUID().uuidString], ["version": "other"],
            ["baseSha256": fixture.metadata["proposalSha256"]!],
            ["proposalSha256": fixture.metadata["baseSha256"]!],
            ["sourceSha256": fixture.metadata["baseSha256"]!],
            ["baseAudioSha256": fixture.metadata["proposalAudioSha256"]!],
            ["proposalAudioSha256": fixture.metadata["baseAudioSha256"]!]
        ] {
            try fixture.updateMetadata(change)
            let invalid = await fixture.read(proposal)
            XCTAssertNil(invalid, "\(change.keys)")
        }
    }

    func testRejectsChangedAudioFormatAndLinks() async throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let proposal = try await fixture.proposal()
        let base = fixture.preview.appendingPathComponent("base.flac")
        let original = try Data(contentsOf: base)
        var incompatible = original
        incompatible[20] ^= 0x02 // Change the channel count in STREAMINFO.
        try incompatible.write(to: base)
        try fixture.updateMetadata(["baseAudioSha256": Fixture.sha(incompatible)])
        let badFormat = await fixture.read(proposal)
        XCTAssertNil(badFormat)
        let truncated = Data(original.prefix(90))
        try truncated.write(to: base)
        try fixture.updateMetadata(["baseAudioSha256": Fixture.sha(truncated)])
        let badAudio = await fixture.read(proposal)
        XCTAssertNil(badAudio)
        try original.write(to: base)
        try fixture.updateMetadata()
        for url in [base, fixture.preview.appendingPathComponent("preview.json"), fixture.preview] {
            let replacement = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
            try FileManager.default.moveItem(at: url, to: replacement)
            try FileManager.default.createSymbolicLink(at: url, withDestinationURL: replacement)
            let invalid = await fixture.read(proposal)
            XCTAssertNil(invalid)
            try FileManager.default.removeItem(at: url)
            try FileManager.default.moveItem(at: replacement, to: url)
        }
        let mismatchedSource = await fixture.read(proposal, source: fixture.root.appendingPathComponent("other.wav"))
        XCTAssertNil(mismatchedSource)
        try Data("changed".utf8).write(to: fixture.source)
        let changedSource = await fixture.read(proposal)
        XCTAssertNil(changedSource)
    }
}
