import Foundation

nonisolated enum DJTimedSet {
    struct Entry { let url: URL; let start: Double; let duration: Double; let overlap: Double; var cueIn = 0.0; var cueOut: Double? = nil; var bars: Int? = nil; var sureIn = true; var sureOut = true }
}
nonisolated struct DJTrackMetadata {
    let title: String?
    let artist: String?
    let duration: Double?
    var key: String? = nil
}
nonisolated enum CueKind { case intro, build, drop, breakdown, outro, cue, verse, preChorus, chorus, bridge, solo }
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
        precondition(xml.contains("Name=\"OUT\" Type=\"0\" Start=\"80.000\""))
        precondition(xml.contains("Name=\"IMPACT\" Type=\"0\" Start=\"30.000\""))
        precondition(xml.contains("Name=\"10s TO IMPACT\" Type=\"0\" Start=\"20.000\""))
        precondition(xml.contains("Name=\"Build\""))
        precondition(!xml.contains("Name=\"Drop\""))
        precondition(xml.components(separatedBy: "Name=\"IN\"").count == 5)
        let csv = try String(contentsOf: folder.appendingPathComponent("Schedule.csv"), encoding: .utf8)
        precondition(csv.contains("\"One, \"\"Two\"\"\""))
        // Ten memory cues at most: timing and hand-made ones stay, then drops before builds.
        let many = [first: (1...9).map { Cue(kind: .build, time: Double($0), confidence: 0.9) }
                         + (11...14).map { Cue(kind: .drop, time: Double($0), confidence: 0.9) }
                         + [Cue(kind: .cue, time: 50, confidence: 1, isManual: true, label: "Mine")]]
        let kept = try DJTimedSetExport.prepare(entries: entries, metadata: metadata, cues: many, anchor: nil, impact: 0).tracks[0].cues
        precondition(kept.count == 10 && kept.filter { $0.kind == .drop }.count == 4 && kept.filter { $0.kind == .build }.count == 3)
        precondition(Set(kept.compactMap(\.label)) == ["IN", "OUT", "Mine"])
        let beat = [DJTimedSet.Entry(url: first, start: 0, duration: 100, overlap: 20, cueOut: 81.5),
                    .init(url: second, start: 80, duration: 60, overlap: 0, cueIn: 1.5)]
        let onBeat = try DJTimedSetExport.prepare(entries: beat, metadata: metadata, cues: [:], anchor: nil, impact: 0).tracks
        precondition(onBeat[0].cues.first { $0.label == "OUT" }?.time == 81.5 && onBeat[1].cues.first { $0.label == "IN" }?.time == 1.5)
        let doubtful = [DJTimedSet.Entry(url: first, start: 0, duration: 100, overlap: 20, cueOut: 81.5, bars: 16, sureOut: false),
                        .init(url: second, start: 80, duration: 60, overlap: 0, cueIn: 1.5, sureIn: false)]
        let named = try DJTimedSetExport.prepare(entries: doubtful, metadata: metadata, cues: [:], anchor: nil, impact: 0).tracks.flatMap(\.cues).compactMap(\.label)
        precondition(named == ["IN", "OUT 16 bars ?", "IN ?"])
        // The pads: one letter and colour per moment, the same on every track.
        let grid = DJTrackParts.Grid(lines: [0], period: 2, sure: true)
        let parts = [first: DJTrackParts(voice: [.init(from: 10.4, to: 20, confidence: .high), .init(from: 70.1, to: 85, confidence: .high), .init(from: 90, to: 93)], kick: 5.04, low: 3, grid: grid, drumKick: 5),
                     second: DJTrackParts(solo: [.init(from: 30.9, to: 49.9)], low: 1, grid: grid)]
        let keyed = [first: DJTrackMetadata(title: "One", artist: nil, duration: 100, key: "6A")]
        let padded = try DJTimedSetExport.prepare(entries: entries, metadata: keyed, cues: [:], parts: parts, anchor: nil, impact: 0).tracks
        precondition(padded[0].hot.map(\.code) == [.enter, .leave, .kick, .voice, .voiceEnds] && padded[0].hot.map(\.time) == [0, 80, 5, 10, 86])
        precondition(padded[0].cues.filter { $0.label == "VOX OUT" }.map(\.time).sorted() == [20, 86])
        precondition(padded[1].hot.suffix(2).map(\.time) == [30, 50] && padded[1].hot.last?.label == "SOLO OUT ?")
        let map = DJTrackParts.Grid(lines: [0.3, 2.5, 4.7, 6.6], period: 2, sure: false)
        precondition(map.snap(3.7, .voice) == 2.5 && map.snap(3.7, .voiceEnds) == 4.7)
        precondition(map.snap(4.7, .soloEnds) == 4.7 && map.snap(4.1, .breakdown) == 4.7)
        precondition(map.snap(0.1, .voice) == 0 && map.snap(0.1, .voiceEnds) == 0.3)
        var test = DJTrackParts(voice: [.init(from: 3, to: 20, confidence: .high)],
                                solo: [.init(from: 1, to: 15, confidence: .low)], grid: map)
        let uncertain = try DJTimedSetExport.prepare(entries: entries, metadata: metadata, cues: [:], parts: [first:test], anchor:nil, impact:0).tracks[0]
        precondition(uncertain.hot.last?.label == "VOX OUT ?" && uncertain.skippedPads.map(\.code) == [.solo,.soloEnds])
        precondition(!uncertain.cues.contains { $0.label?.contains("SOLO") == true })
        test.grid = grid
        test.stemVoice = [.init(from: 2.8, to: 18, confidence: .high)]
        let merged = test.passageCues(duration: 100).map(\.cue)
        precondition(merged[0].time == 2 && merged[0].confidence == .high && merged[1].time == 20 && merged[1].confidence == .medium)
        test.grid = nil
        precondition(test.passageCues(duration: 100).allSatisfy { $0.cue.confidence == .low })
        precondition(padded[1].hot.first?.label == "IN low -2dB" && padded[1].hot.map(\.code.letter) == ["A", "E", "F"])
        let pads = String(decoding: try DJRekordboxXML.encode(name: "Pads", tracks: padded), as: UTF8.self)
        precondition(pads.contains("Tonality=\"6A\"") && pads.contains("Name=\"IN\" Type=\"0\" Start=\"0.000\" Num=\"0\" Red=\"40\""))
        precondition(pads.contains("Name=\"OUT\" Type=\"0\" Start=\"80.000\" Num=\"7\" Red=\"230\""))
        // A copy at another volume takes the place of the file, with the same cues.
        let louder = first.deletingLastPathComponent().appendingPathComponent("copy of one.wav")
        try Data("copy".utf8).write(to: louder)
        let copied = try DJTimedSetExport.prepare(entries: entries, metadata: keyed, cues: [:], parts: parts, anchor: nil, impact: 0, copies: [first.standardizedFileURL: louder])
        precondition(copied.tracks[0].url == louder.standardizedFileURL && copied.tracks[0].title == "One" && copied.tracks[0].cues.map(\.time) == padded[0].cues.map(\.time) && copied.tracks[1].url == padded[1].url)
        precondition(copied.playlist.contains(louder.standardizedFileURL.path) && !copied.playlist.contains(first.standardizedFileURL.path))
        // Ten at most, and the artist's own are the last to go.
        let own = [first: (1...8).map { Cue(kind: .cue, time: 60 + Double($0), confidence: 1, isManual: true, label: "Mine \($0)") }]
        let crowded = try DJTimedSetExport.prepare(entries: entries, metadata: keyed, cues: own, parts: parts, anchor: nil, impact: 0).tracks[0].cues
        precondition(crowded.count == 10 && crowded.filter { $0.label?.hasPrefix("Mine") == true }.count == 8)
        // No beat to count by: the way in lands whole bars before the first kick.
        precondition(DJTrackParts(kick: 49.3, bar: 2).onBar(4.2) == 49.3 - 48 && DJTrackParts(kick: 3.5, bar: 2).onBar(0) == 1.5)
        let ending = [first: [Cue(kind: .outro, time: 90, confidence: 1)]]
        let late = try DJTimedSetExport.prepare(entries: [.init(url: first, start: 0, duration: 100, overlap: 0), .init(url: second, start: 100, duration: 60, overlap: 0)], metadata: keyed, cues: ending, anchor: nil, impact: 0).tracks[0]
        precondition(late.hot.last?.label == "OUT ?" && late.hot.last?.time == 90)
        precondition(DJTrackParts(kick: 0.4, bar: 2).onBar(0) == nil && DJTrackParts(kick: 9).onBar(0) == nil)
        let bare = try DJTimedSetExport.prepare(entries: entries, metadata: keyed, cues: [:], parts: parts, anchor: nil, impact: 0, include: .mix).tracks[0]
        precondition(bare.hot.map(\.code) == [.enter, .leave] && bare.cues.count == 2)
        precondition(DJTimedSetExport.lowGap(2.8, 0.8) == "low -2dB" && DJTimedSetExport.lowGap(1, 2) == nil)
        // A playlist has no mixes: the first beat when it is known, the found sections, and nothing about leaving.
        let zero = try DJTimedSetExport.prepare(entries: [.init(url: first, start: 0, duration: 100, overlap: 0, sureIn: false)],
            metadata: keyed, cues: [:], anchor: nil, impact: 0, timed: false).tracks[0].deviceCues(offset: 0)
        precondition(zero.count == 2 && zero[0]["timeMs"] as? Int == 0 && zero[1]["slot"] as? String == "A")
        let loose = [DJTimedSet.Entry(url: first, start: 0, duration: 100, overlap: 0, cueIn: 0.4), .init(url: second, start: 0, duration: 0, overlap: 0, sureIn: false)]
        let list = try DJTimedSetExport.prepare(entries: loose, metadata: keyed, cues: cues, parts: parts, anchor: nil, impact: 0, timed: false)
        precondition(list.tracks.count == 2 && list.tracks.flatMap(\.cues).contains { $0.label == "IN" } && !list.tracks.flatMap(\.cues).contains { ($0.label ?? "").hasPrefix("OUT") })
        precondition(!list.tracks.flatMap(\.hot).contains { $0.code == .leave } && list.tracks[1].cues.isEmpty && list.playlist.contains { $0.hasPrefix("#EXTINF:-1,") })
        for _ in 0..<2 {
            let place = try DJTimedSetExport.saveList(name: "Sun/set", paths: list.playlist, tracks: list.tracks, musicRoot: root)
            let xml = try String(contentsOf: place.appendingPathComponent("Sun-set.xml"), encoding: .utf8)
            precondition(xml.contains("Num=\"0\"") && xml.contains("Num=\"-1\""))
            precondition(place.path.hasSuffix("Mocawave/Exports/Sun-set") && DJTimedSetExport.playlistFile(in: place)?.lastPathComponent == "Sun-set.m3u8")
        }
        let exported = try manager.contentsOfDirectory(atPath: root.appendingPathComponent("Mocawave/Exports").path)
        precondition(exported == ["Sun-set"])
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
