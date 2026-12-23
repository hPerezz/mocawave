import Foundation

nonisolated enum DJTimedSet {
    struct Entry { let url: URL; let start: Double; let duration: Double; let overlap: Double; var cueIn = 0.0; var cueOut: Double? = nil; var bars: Int? = nil; var sureIn = true; var sureOut = true }
}
nonisolated struct DJTrackMetadata {
    let title: String?
    let artist: String?
    let duration: Double?
}
nonisolated enum CueKind { case intro, build, drop, breakdown, outro, cue }
nonisolated struct Cue {
    var kind: CueKind
    var time: Double
    var confidence: Float
    var isManual: Bool = false
    var label: String? = nil
}

@main
struct Fixture {
    static func main() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: root) }
        let first = root.appendingPathComponent("One & Two.wav")
        let second = root.appendingPathComponent("Three.wav")
        try Data([1]).write(to: first)
        try Data([2]).write(to: second)
        let entries = [DJTimedSet.Entry(url: first, start: 0, duration: 100, overlap: 20),
                       .init(url: second, start: 80, duration: 60, overlap: 0)]
        let metadata = [first: DJTrackMetadata(title: "One, \"Two\"", artist: "Artist", duration: 100)]
        let cues = [first: [Cue(kind: .cue, time: 0, confidence: 1),
                            Cue(kind: .build, time: 30, confidence: 0.9),
                            Cue(kind: .drop, time: 40, confidence: 0.4)]]
        let folder = try DJTimedSetExport.save(name: "../Test", entries: entries, metadata: metadata,
                                                cues: cues, anchor: second, impact: 110, musicRoot: root)
        let playlist = try DJPlaylistFile.read(folder.appendingPathComponent("-Test.m3u8"), allowed: [first, second])
        precondition(playlist == [first, second])
        let xml = try String(contentsOf: folder.appendingPathComponent("Rekordbox.xml"), encoding: .utf8)
        precondition(xml.contains("Name=\"MIX\" Type=\"0\" Start=\"80.000\""))
        precondition(xml.contains("Name=\"IMPACT\" Type=\"0\" Start=\"30.000\""))
        precondition(xml.contains("Name=\"10s TO IMPACT\" Type=\"0\" Start=\"20.000\""))
        precondition(xml.contains("Name=\"Build\""))
        precondition(!xml.contains("Name=\"Drop\""))
        precondition(xml.components(separatedBy: "Name=\"IN\"").count == 3)
        let csv = try String(contentsOf: folder.appendingPathComponent("Schedule.csv"), encoding: .utf8)
        precondition(csv.contains("\"One, \"\"Two\"\"\""))
        // Ten memory cues at most: timing and hand-made ones stay, then drops before builds.
        let many = [first: (1...9).map { Cue(kind: .build, time: Double($0), confidence: 0.9) }
                         + (11...14).map { Cue(kind: .drop, time: Double($0), confidence: 0.9) }
                         + [Cue(kind: .cue, time: 50, confidence: 1, isManual: true, label: "Mine")]]
        let kept = try DJTimedSetExport.prepare(entries: entries, metadata: metadata, cues: many, anchor: nil, impact: 0).tracks[0].cues
        precondition(kept.count == 10 && kept.filter { $0.kind == .drop }.count == 4 && kept.filter { $0.kind == .build }.count == 3)
        precondition(Set(kept.compactMap(\.label)) == ["IN", "MIX", "Mine"])
        let beat = [DJTimedSet.Entry(url: first, start: 0, duration: 100, overlap: 20, cueOut: 81.5),
                    .init(url: second, start: 80, duration: 60, overlap: 0, cueIn: 1.5)]
        let onBeat = try DJTimedSetExport.prepare(entries: beat, metadata: metadata, cues: [:], anchor: nil, impact: 0).tracks
        precondition(onBeat[0].cues.first { $0.label == "MIX" }?.time == 81.5 && onBeat[1].cues.first { $0.label == "IN" }?.time == 1.5)
        let doubtful = [DJTimedSet.Entry(url: first, start: 0, duration: 100, overlap: 20, cueOut: 81.5, bars: 16, sureOut: false),
                        .init(url: second, start: 80, duration: 60, overlap: 0, cueIn: 1.5, sureIn: false)]
        let named = try DJTimedSetExport.prepare(entries: doubtful, metadata: metadata, cues: [:], anchor: nil, impact: 0).tracks.flatMap(\.cues).compactMap(\.label)
        precondition(named == ["IN", "MIX 16 bars ?", "IN ?"])
        let secondFolder = try DJTimedSetExport.save(name: "../Test", entries: entries, metadata: metadata,
                                                      cues: cues, anchor: second, impact: 110, musicRoot: root)
        precondition(folder != secondFolder)
        let originalFirst = try Data(contentsOf: first)
        precondition(originalFirst == Data([1]))
        do {
            _ = try DJTimedSetExport.save(name: "Invalid", entries: [.init(url: root.appendingPathComponent("missing.wav"), start: 0, duration: 60, overlap: 0)], metadata: [:], cues: [:], anchor: nil, impact: 0, musicRoot: root)
            preconditionFailure("Missing track was accepted")
        } catch DJTimedSetExport.ExportError.invalidTrack {}
        print("Timed set export fixture passed")
    }
}
