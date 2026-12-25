import CryptoKit
import Foundation
import SwiftUI

/// Structural markers on the track. Raw values are persisted — do not rename.
enum CueKind: String, Codable, CaseIterable, Sendable {
    case intro, build, drop, breakdown, outro, cue

    /// Single letter on the flag (colour is never the only signal).
    var letter: String {
        switch self {
        case .intro: return "I"
        case .build: return "B"
        case .drop: return "D"
        case .breakdown: return "R"
        case .outro: return "O"
        case .cue: return "C"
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
        }
    }

    var color: Color {
        switch self {
        case .intro, .outro: return MocaTheme.Cue.introOutro
        case .build: return MocaTheme.Cue.build
        case .drop: return MocaTheme.Cue.drop
        case .breakdown: return MocaTheme.Cue.breakdown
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

struct Cue: Codable, Identifiable, Equatable, Sendable {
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
struct BeatGrid: Codable, Equatable, Sendable {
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

struct CueAnalysis: Codable, Equatable, Sendable {
    var grid: BeatGrid?
    var cues: [Cue]
    /// Why the detector withheld its cues (short track, non-dance tempo, no clear sections); nil = shown.
    var skippedReason: String? = nil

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
        return (marked ?? self).merging(manual: old?.cues ?? [])
    }

    /// Detector result plus the user's manual cues. A manual cue wins over a detected one within half a bar.
    func merging(manual: [Cue]) -> CueAnalysis {
        let keep = manual.filter(\.isManual)
        guard !keep.isEmpty else { return self }
        let tolerance = (grid?.barPeriod ?? 2) / 2
        let detected = cues.filter { cue in !keep.contains { abs($0.time - cue.time) < tolerance } }
        return CueAnalysis(grid: grid, cues: (detected + keep).sorted { $0.time < $1.time }, skippedReason: skippedReason)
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
        if let data = try? JSONEncoder().encode(entries) {
            try? data.write(to: fileURL, options: .atomic)
        }
        NotificationCenter.default.post(name: .cuesStored, object: url)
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
}
