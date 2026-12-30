import CryptoKit
import Foundation
import SwiftUI

/// Structural markers on the track. Raw values are persisted — do not rename.
nonisolated enum CueKind: String, Codable, CaseIterable, Sendable {
    case intro, build, drop, breakdown, outro, cue
    /// What songs have, heard by Astra.
    case verse, preChorus, chorus, bridge, solo

    /// As Astra names them.
    init?(heard name: String) {
        if name == "pre-chorus" { self = .preChorus } else if name != "cue", let kind = CueKind(rawValue: name) { self = kind } else { return nil }
    }

    /// Single letter on the flag (colour is never the only signal).
    var letter: String {
        switch self {
        case .intro: return "I"
        case .build: return "B"
        case .drop: return "D"
        case .breakdown: return "R"
        case .outro: return "O"
        case .cue: return "C"
        case .verse: return "V"
        case .preChorus: return "P"
        case .chorus: return "H"
        case .bridge: return "G"
        case .solo: return "S"
        }
    }

    var title: String {
        switch self {
        case .intro: return "Intro"
        case .build: return "Build"
        case .drop: return "Drop"
        case .breakdown: return "Break"
        case .outro: return "Outro"
        case .cue: return "Cue"
        case .verse: return "Verse"
        case .preChorus: return "Pre-chorus"
        case .chorus: return "Chorus"
        case .bridge: return "Bridge"
        case .solo: return "Solo"
        }
    }

    @MainActor var color: Color {
        switch self {
        case .intro, .outro: return MocaTheme.Cue.introOutro
        case .build, .preChorus: return MocaTheme.Cue.build
        case .drop, .chorus: return MocaTheme.Cue.drop
        case .breakdown, .bridge: return MocaTheme.Cue.breakdown
        case .verse, .solo: return MocaTheme.Cue.verse
        case .cue: return Color.primary.opacity(0.85)
        }
    }

    /// Keyboard letter that creates this kind at the playhead (K stays with the Camelot wheel).
    static func forShortcut(_ character: String) -> CueKind? {
        switch character.lowercased() {
        case "i": return .intro
        case "b": return .build
        case "d": return .drop
        case "r": return .breakdown
        case "o": return .outro
        case "c": return .cue
        default: return nil
        }
    }
}

nonisolated struct Cue: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var kind: CueKind
    /// Seconds from the start of the file.
    var time: Double
    /// 0–1. Below `suggestionThreshold` the flag is drawn hollow and nothing downstream (CO2) uses it.
    var confidence: Float
    /// Placed or moved by the user. Manual cues always count as confident.
    var isManual: Bool = false
    /// Why the marker is there ("vocals in", "harmony change"…), shown on hover. Optional: older cues have none.
    var label: String? = nil

    static let suggestionThreshold: Float = 0.5
    var isSuggestion: Bool { !isManual && confidence < Self.suggestionThreshold }
}

/// Bar grid. Constant tempo (`bpm` + one `downbeat`) as fitted over the whole track — electronic music is
/// effectively fixed-tempo — or, when `downbeats` is set, the real bar lines of a track whose tempo moves (a live
/// band): bar i starts at `downbeats[i]`, and the grid extends past both ends at the bar period.
nonisolated struct BeatGrid: Codable, Equatable, Sendable {
    var bpm: Double
    /// Time of a downbeat (beat 1 of a bar); any bar can be reached from it.
    var downbeat: Double
    var beatsPerBar: Int = 4
    /// Real bar lines in seconds, ascending, the first one being bar 1 (first downbeat at or after 0 s).
    /// nil = constant tempo. Optional so older caches decode unchanged.
    var downbeats: [Double]? = nil
    /// 0–1, how sure the detector is of the beat and of the "1". nil = never measured, or a tempo map.
    var confidence: Double? = nil

    /// The artist said where the "1" is. No later reading moves it.
    var isMarked: Bool? = nil

    /// Above this, a mix can lean on the grid. Among tracks it had not seen, the "1" was right in 97 of 100.
    static let sureConfidence = 0.8
    var isSure: Bool { isMarked == true || downbeats?.isEmpty == false || (confidence ?? 0) >= Self.sureConfidence }

    /// This grid counted from the beat nearest to `time`.
    func marking(one time: Double) -> BeatGrid {
        guard downbeats?.isEmpty != false, bpm > 0, time.isFinite else { return self }
        var grid = self
        grid.downbeat += ((time - downbeat) / beatPeriod).rounded() * beatPeriod
        // Kept near the start of the file, where the first bar is.
        grid.downbeat -= (grid.downbeat / barPeriod).rounded(.down) * barPeriod
        grid.isMarked = true
        return grid
    }

    /// Where in the bar these times fall together, in beats from its "1", more than -2 and up to 2. Nil when they are spread
    /// over it: then either they or the bars do not follow the track.
    func place(of times: [Double]) -> Double? {
        guard downbeats?.isEmpty != false, bpm > 0, !times.isEmpty else { return nil }
        let turns = times.map { 2 * Double.pi * ($0 - downbeat) / barPeriod }, count = Double(times.count)
        let x = turns.map { cos($0) }.reduce(0, +) / count, y = turns.map { sin($0) }.reduce(0, +) / count
        return (x * x + y * y).squareRoot() < 0.9 ? nil : atan2(y, x) / (2 * .pi) * Double(beatsPerBar)
    }

    /// The beat of the bar where sections were heard to begin, from 0. The first is left out: it is where the music starts,
    /// on whatever beat. Nil when there are too few, or they fall between two beats.
    func beat(of starts: [Double]) -> Int? {
        guard starts.count > 5, let place = place(of: Array(starts.dropFirst())), abs(place - place.rounded()) < 0.35 else { return nil }
        return (Int(place.rounded()) + beatsPerBar) % beatsPerBar
    }

    var beatPeriod: Double { 60 / bpm }
    var barPeriod: Double { beatPeriod * Double(beatsPerBar) }

    /// Start of grid bar `bar` (an index: 0 = `downbeat`, or `downbeats[0]` with a tempo map).
    func time(ofBar bar: Int) -> Double {
        guard let map = downbeats, let first = map.first, let last = map.last else {
            return downbeat + Double(bar) * barPeriod
        }
        if bar < 0 { return first + Double(bar) * barPeriod }
        if bar >= map.count { return last + Double(bar - map.count + 1) * barPeriod }
        return map[bar]
    }

    /// Index of the grid bar containing `time` (same numbering as `time(ofBar:)`).
    func bar(at time: Double) -> Int {
        guard let map = downbeats, let first = map.first, let last = map.last else {
            return Int(((time - downbeat) / barPeriod).rounded(.down))
        }
        if time < first { return Int(((time - first) / barPeriod).rounded(.down)) }
        if time >= last { return map.count - 1 + Int(((time - last) / barPeriod).rounded(.down)) }
        var lo = 0, hi = map.count - 1                    // last index with map[i] <= time
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if map[mid] <= time { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    func nearestBarTime(to time: Double) -> Double {
        let b = bar(at: time)
        let start = self.time(ofBar: b), next = self.time(ofBar: b + 1)
        return time - start <= next - time ? start : next
    }

    /// 1-based bar number as DJs count it (bar 1 starts at the first downbeat at or after 0 s).
    func displayBar(at time: Double) -> Int {
        if downbeats?.isEmpty == false { return bar(at: time + 0.001) + 1 }
        let firstBar = Int((-downbeat / barPeriod).rounded(.up))
        return bar(at: time + 0.001) - firstBar + 1
    }

    /// Grid index of bar 1.
    var firstDisplayBarIndex: Int {
        downbeats?.isEmpty == false ? 0 : Int((-downbeat / barPeriod).rounded(.up))
    }
}

nonisolated struct CueAnalysis: Codable, Equatable, Sendable {
    var grid: BeatGrid?
    var cues: [Cue]
    /// Why the detector withheld its cues (short track, non-dance tempo, no clear sections); nil = shown.
    var skippedReason: String? = nil
    /// What Astra heard. The sections in `cues` then come from here, put on the bars, and not from the detector.
    var heard: DJHeardSections? = nil

    /// Astra's sections in place of the detected ones. What the artist placed stays. Without bars yet, it waits for them.
    func hearing(_ found: DJHeardSections) -> CueAnalysis {
        var next = self
        next.heard = found
        let marks = found.sections.compactMap { mark in CueKind(heard: mark.name).map { (kind: $0, mark: mark) } }
            .filter { $0.mark.start.isFinite && $0.mark.start >= 0 }.sorted { $0.mark.start < $1.mark.start }
        guard var grid, grid.bpm > 0, marks.count > 1 else { return next }
        let starts = marks.map(\.mark.start)
        // One hearing may be a beat off itself, so the "1" nobody was sure of only moves when two say the same.
        if !grid.isSure, let beat = grid.beat(of: starts), beat != 0, let again = found.again, grid.beat(of: again) == beat {
            grid.downbeat += Double(beat) * grid.beatPeriod
            grid.downbeat -= (grid.downbeat / grid.barPeriod).rounded(.down) * grid.barPeriod
            next.grid = grid
        }
        // Sections begin with a bar. Heard all a little early or late, they move together. Bars that say something else than
        // the ears are no help: then the times stay as they were heard.
        let mapped = grid.downbeats?.isEmpty == false, off = grid.place(of: Array(starts.dropFirst())) ?? grid.place(of: starts)
        var cues: [Cue] = []
        for (kind, mark) in marks {
            let time = mapped || off != nil ? max(0, grid.nearestBarTime(to: mark.start - (mapped ? 0 : off ?? 0) * grid.beatPeriod)) : mark.start
            if let last = cues.last, time - last.time < grid.barPeriod / 2 { cues.removeLast() }
            if cues.last?.kind != kind { cues.append(Cue(kind: kind, time: time, confidence: 0.9, label: mark.why)) }
        }
        next.cues = cues
        next.skippedReason = nil
        return next.merging(manual: self.cues)
    }

    /// The artist's "1". Sections found on the old bar lines move along; hand-made cues stay.
    func marking(one time: Double) -> CueAnalysis {
        guard let old = grid else { return self }
        let new = old.marking(one: time)
        var moved = self
        moved.grid = new
        moved.cues = cues.map { cue in
            guard !cue.isManual, cue.kind != .cue else { return cue }
            var cue = cue
            cue.time = max(0, new.nearestBarTime(to: cue.time))
            return cue
        }
        return moved
    }

    /// A fresh reading that keeps what the artist decided in the one before: their "1" and their cues.
    func keeping(_ old: CueAnalysis?) -> CueAnalysis {
        let marked = old?.grid?.isMarked == true ? old?.grid.map { marking(one: $0.downbeat) } : nil
        let fresh = marked ?? self
        return (old?.heard.map(fresh.hearing) ?? fresh).merging(manual: old?.cues ?? [])
    }

    /// Detector result plus the user's manual cues. A manual cue wins over a detected one within half a bar.
    func merging(manual: [Cue]) -> CueAnalysis {
        let keep = manual.filter(\.isManual)
        guard !keep.isEmpty else { return self }
        let tolerance = (grid?.barPeriod ?? 2) / 2
        let detected = cues.filter { cue in !keep.contains { abs($0.time - cue.time) < tolerance } }
        var merged = self
        merged.cues = (detected + keep).sorted { $0.time < $1.time }
        return merged
    }
}

/// Cues live in their own small file so the main analysis cache (waveforms) never has to be invalidated
/// when the cue detector changes. Detector-made entries are re-detected when `detectorVersion` bumps;
/// entries the user edited are kept.
actor CueStore {
    static let shared = CueStore()
    static let detectorVersion = 12  // v12: beats sit on the kick, and the grid says how sure it is of the "1"

    private struct Entry: Codable {
        var analysis: CueAnalysis
        var detectorVersion: Int
        var edited: Bool
        var fileSize: UInt64
        var modificationDate: Date
        /// When it was detected or last corrected. nil from before this was written down.
        var at: Date? = nil
    }

    private var entries: [String: Entry]
    private let fileURL: URL

    init(directory: URL? = nil) {
        let folder = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("mocawave", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        fileURL = folder.appendingPathComponent("cues.json")
        entries = (try? JSONDecoder().decode([String: Entry].self, from: Data(contentsOf: fileURL))) ?? [:]
    }

    /// Stored cues for the file. `isCurrent` is false when they came from an older detector: the caller
    /// re-detects and keeps only the user's manual cues from them.
    func analysis(for url: URL) -> (analysis: CueAnalysis, isCurrent: Bool)? {
        guard let (key, size, date) = Self.identity(of: url), let entry = entries[key],
              entry.fileSize == size, entry.modificationDate == date else { return nil }
        return (entry.analysis, entry.detectorVersion == Self.detectorVersion)
    }

    func store(_ analysis: CueAnalysis, edited: Bool, for url: URL) {
        guard let (key, size, date) = Self.identity(of: url) else { return }
        entries[key] = Entry(analysis: analysis, detectorVersion: Self.detectorVersion,
                             edited: edited || (entries[key]?.edited ?? false), fileSize: size, modificationDate: date, at: Date())
        save()
        NotificationCenter.default.post(name: .cuesStored, object: url)
    }

    /// Keeps what Astra heard in a track. One the artist corrected section by section is left as they want it.
    /// Before the bars are known it only waits: the next reading puts it on them.
    func hear(_ heard: DJHeardSections, in url: URL) {
        guard heard.sections.count > 1, let (key, size, date) = Self.identity(of: url) else { return }
        let old = entries[key].flatMap { $0.fileSize == size && $0.modificationDate == date ? $0 : nil }
        if let old, old.edited, old.analysis.grid?.isMarked != true || old.analysis.cues.contains(where: \.isManual) { return }
        let known = old?.analysis ?? CueAnalysis(grid: nil, cues: [])
        entries[key] = Entry(analysis: known.hearing(heard), detectorVersion: known.grid == nil ? 0 : old?.detectorVersion ?? 0,
                             edited: old?.edited ?? false, fileSize: size, modificationDate: date, at: Date())
        save()
        NotificationCenter.default.post(name: .cuesStored, object: url)
    }

    private func save() {
        if let data = try? JSONEncoder().encode(entries) { try? data.write(to: fileURL, options: .atomic) }
    }

    enum Ears { case first, second(DJHeardSections, BeatGrid) }

    /// What Astra may still be asked about this track: its sections, or to hear them again when they do not begin on a "1" nobody was sure of.
    func wantsEars(_ url: URL) -> Ears? {
        guard let (key, size, date) = Self.identity(of: url), let entry = entries[key], entry.fileSize == size, entry.modificationDate == date else { return .first }
        if entry.edited, entry.analysis.grid?.isMarked != true || entry.analysis.cues.contains(where: \.isManual) { return nil }
        guard let heard = entry.analysis.heard else { return .first }
        guard heard.again == nil, heard.sections.count > 5, let grid = entry.analysis.grid, !grid.isSure, grid.beat(of: heard.sections.map(\.start)) != 0 else { return nil }
        return .second(heard, grid)
    }

    private static func identity(of url: URL) -> (String, UInt64, Date)? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? UInt64, let date = attrs[.modificationDate] as? Date else { return nil }
        let digest = SHA256.hash(data: Data(url.path.utf8))
        return (digest.map { String(format: "%02x", $0) }.joined(), size, date)
    }
}

nonisolated extension Notification.Name {
    /// A track's cues or grid were stored. The object is its URL.
    static let cuesStored = Notification.Name("mocawave.cuesStored")
    /// A track has been open for a moment and its sections are only the detector's. The object is its URL.
    static let cuesOpened = Notification.Name("mocawave.cuesOpened")
}
