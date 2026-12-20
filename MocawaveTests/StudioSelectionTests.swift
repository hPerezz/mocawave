import XCTest
@testable import Mocawave

final class StudioSelectionTests: XCTestCase {
    func testReopensValidExportOnlyForSameSourceAndCompleteFiles() async throws {
        let id = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        defer {
            defaults.removePersistentDomain(forName: id)
            try? FileManager.default.removeItem(at: root)
        }
        let source = root.appendingPathComponent("song.mp3")
        let store = StudioSelection(defaults: defaults, root: root)
        let dir = root.appendingPathComponent(String(repeating: "f", count: 64)).appendingPathComponent("song")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data([0]).write(to: source)
        let midi = Data([0x4D,0x54,0x68,0x64, 0,0,0,6, 0,0,0,1,3,0xC0,
                         0x4D,0x54,0x72,0x6B, 0,0,0,11, 0,0xFF,0x51,3,0x07,0xC2,0x3B, 0,0xFF,0x2F,0])
        let dna = Data(#"{"schema":1,"bpm":118,"duration":1,"counts":{"bass":0,"drums":0,"vocals":0},"parts":{"bass":{},"drums":{},"vocals":{}},"evidence":[],"uncertainty":[],"corrections":[]}"#.utf8)
        var manifest = MidiManifest(version: 26, bpm: 118, tick0Seconds: 0, gridConstant: true,
                                    source: .init(path: source.path, size: 1), parts: [:], files: [])
        for part in ["vocals","bass","drums"] {
            manifest.parts[part] = .init(midi: part + ".mid", notes: 0)
        }
        for name in ["vocals.mid","bass.mid","drums.mid","vocals.json","drums.json","bass.json","dna.json"] {
            let data = name == "dna.json" ? dna : name.hasSuffix(".mid") ? midi : Data("[]".utf8)
            try data.write(to: dir.appendingPathComponent(name))
            manifest.files.append(.init(name: name, kind: "test", part: "fixture", bytes: data.count))
        }
        try StemManifest.encoder.encode(manifest).write(to: dir.appendingPathComponent("manifest.json"))
        let set = MidiSet(directory: dir, manifest: manifest)
        XCTAssertNil(store.restored(for: source))
        store.remember(set, for: source)
        XCTAssertEqual(store.restored(for: source)?.manifest, manifest)
        try Data().write(to: dir.appendingPathComponent("drums.mid"))
        XCTAssertNil(store.restored(for: source))
        let drum = dir.appendingPathComponent("drums.mid")
        try Data(repeating: 0, count: midi.count).write(to: drum)
        XCTAssertNil(store.restored(for: source))
        try FileManager.default.removeItem(at: drum)
        try FileManager.default.createSymbolicLink(at: drum, withDestinationURL: dir.appendingPathComponent("bass.mid"))
        XCTAssertNil(store.restored(for: source))
        try FileManager.default.removeItem(at: drum)
        try midi.write(to: drum)
        XCTAssertNotNil(store.restored(for: source))
        XCTAssertNil(MidiClient.validatedStudio(directory: dir, source: source, expectedBPM: 120))
        var duplicate = manifest
        duplicate.files[0] = duplicate.files[1]
        XCTAssertFalse(MidiClient.validStudioManifest(duplicate, source: source))
        let dnaURL = dir.appendingPathComponent("dna.json")
        try Data(repeating: 32, count: dna.count).write(to: dnaURL)
        XCTAssertNil(store.restored(for: source))
        try dna.write(to: dnaURL)
        let cancelled = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return MidiClient.validatedStudio(directory: dir, source: source)
        }.value
        XCTAssertNil(cancelled)
        XCTAssertNotNil(store.restored(for: source))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1234)], ofItemAtPath: source.path)
        XCTAssertNil(store.restored(for: source))
    }
}
