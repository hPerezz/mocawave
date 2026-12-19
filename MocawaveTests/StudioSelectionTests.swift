import XCTest
@testable import Mocawave

final class StudioSelectionTests: XCTestCase {
    func testReopensValidExportOnlyForSameSourceAndCompleteFiles() throws {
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
        var manifest = MidiManifest(version: 26, bpm: 118, tick0Seconds: 0,
                                    source: .init(path: source.path, size: 1), parts: [:], files: [])
        for part in ["vocals","bass","drums"] { manifest.parts[part] = .init(midi: part + ".mid") }
        for name in ["vocals.mid","bass.mid","drums.mid","vocals.json","drums.json","bass.json","dna.json"] {
            try Data([0]).write(to: dir.appendingPathComponent(name))
            manifest.files.append(.init(name: name, kind: "test", part: "fixture", bytes: 1))
        }
        try StemManifest.encoder.encode(manifest).write(to: dir.appendingPathComponent("manifest.json"))
        let set = MidiSet(directory: dir, manifest: manifest)
        XCTAssertNil(store.restored(for: source))
        store.remember(set, for: source)
        XCTAssertEqual(store.restored(for: source)?.manifest, manifest)
        try Data().write(to: dir.appendingPathComponent("drums.mid"))
        XCTAssertNil(store.restored(for: source))
        try Data([0]).write(to: dir.appendingPathComponent("drums.mid"))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1234)], ofItemAtPath: source.path)
        XCTAssertNil(store.restored(for: source))
    }
}
