#if MOCA_LIVE_DEV
import Foundation

nonisolated struct StudioEvidence: Sendable {
    let bpm: Double
    let duration: Double
    let rows: [Row]
    let uncertainty: [String]
    var coincidences: [Row] = []

    nonisolated struct Row: Identifiable, Sendable {
        let id: String
        let title: String
        let detail: String
        let seconds: Double
    }

    private enum InvalidGuide: Error {
        case inconsistentEvidence
    }

    private struct DNA: Decodable {
        let schema: Int
        let bpm: Double
        let duration: Double
        let counts: [String: Int]
        let parts: [String: Part]
        let uncertainty: [String]
    }

    private struct Part: Decodable {
        let sha256: String
        let notes: Int
        let median_ms: Int?
        let near_kick_40ms: Int?
        let pitched_pct: Double?
        let gm: [String: Int]?
    }

    private struct Event: Decodable {
        let start: Double
        let end: Double
        let note: Int
    }

    private struct Voice: Decodable {
        struct Note: Decodable {
            let start: Double
            let end: Double
            let midi: Int
        }
        let duration: Double
        let sha256: String
        let notes: [Note]
    }

    static func load(set: MidiSet, source: URL) async throws -> StudioEvidence {
        try await Task.detached(priority: .userInitiated) {
            guard MidiClient.validatedStudio(directory: set.directory, source: source,
                                             expectedManifest: set.manifest) != nil else {
                throw InvalidGuide.inconsistentEvidence
            }
            return try read(directory: set.directory)
        }.value
    }

    static func read(directory: URL) throws -> StudioEvidence {
        let decoder = JSONDecoder()
        func decode<T: Decodable>(_ name: String, as type: T.Type) throws -> T {
            try decoder.decode(type, from: Data(contentsOf: directory.appendingPathComponent(name)))
        }

        let dna = try decode("dna.json", as: DNA.self)
        let bass = try decode("bass.json", as: [Event].self).sorted { $0.start < $1.start }
        let drums = try decode("drums.json", as: [Event].self).sorted { $0.start < $1.start }
        let voice = try decode("vocals.json", as: Voice.self)
        let vocals = voice.notes.sorted { $0.start < $1.start }
        func valid(_ start: Double, _ end: Double, _ pitch: Int) -> Bool {
            start.isFinite && end.isFinite && start >= 0 && start < end &&
            end <= dna.duration && (0...127).contains(pitch)
        }

        guard dna.schema == 1, dna.bpm.isFinite, dna.bpm > 0,
              dna.duration.isFinite, dna.duration >= 0.1,
              let bassPart = dna.parts["bass"], let drumPart = dna.parts["drums"],
              let voicePart = dna.parts["vocals"],
              voice.duration == dna.duration, voice.sha256 == voicePart.sha256,
              dna.counts == ["bass": bass.count, "drums": drums.count, "vocals": vocals.count],
              bassPart.notes == bass.count, drumPart.notes == drums.count, voicePart.notes == vocals.count,
              bass.allSatisfy({ valid($0.start, $0.end, $0.note) }),
              drums.allSatisfy({ valid($0.start, $0.end, $0.note) }),
              vocals.allSatisfy({ valid($0.start, $0.end, $0.midi) }) else {
            throw InvalidGuide.inconsistentEvidence
        }

        let kicks = drums.filter { $0.note == 36 }
        var matches: [(seconds: Double, offset: Double)] = []
        if !kicks.isEmpty {
            var kickIndex = 0
            for event in bass {
                while kickIndex + 1 < kicks.count &&
                    abs(kicks[kickIndex + 1].start - event.start) <= abs(kicks[kickIndex].start - event.start) {
                    kickIndex += 1
                }
                let offset = event.start - kicks[kickIndex].start
                if abs(offset) < 0.040 {
                    matches.append((event.start, offset))
                }
            }
        }

        guard (drumPart.gm?["36"] ?? 0) == kicks.count,
              bassPart.near_kick_40ms == matches.count else {
            throw InvalidGuide.inconsistentEvidence
        }

        let coincidences = matches.map { match in
            let direction = match.offset < 0 ? "earlier" : "later"
            let timing = match.offset == 0 ? "at the nearest kick" :
                String(format: "%.1f ms %@ than nearest kick", abs(match.offset * 1000), direction)
            return Row(id: "groove", title: "Bass / kick coincidence",
                       detail: "Bass \(timing) · \(matches.count) of \(bass.count) bass notes within 40 ms of a kick",
                       seconds: match.seconds)
        }

        var rows: [Row] = []
        if let first = kicks.first {
            rows.append(Row(id: "kick", title: "First kick",
                            detail: "\(kicks.count) estimated GM 36 kicks", seconds: first.start))
        }
        if let first = bass.first {
            let durations = bass.map { ($0.end - $0.start) * 1000 }.sorted()
            let middle = durations.count / 2
            let median = durations.count.isMultiple(of: 2)
                ? (durations[middle - 1] + durations[middle]) / 2 : durations[middle]
            guard let reported = bassPart.median_ms, abs(median - Double(reported)) <= 1 else {
                throw InvalidGuide.inconsistentEvidence
            }
            rows.append(Row(id: "bass", title: "First bass note",
                            detail: "\(reported) ms median note duration", seconds: first.start))
        }
        if let first = coincidences.first {
            rows.append(Row(id: first.id, title: "First bass / kick coincidence",
                            detail: first.detail, seconds: first.seconds))
        }
        if let first = vocals.first {
            guard let pitched = voicePart.pitched_pct, pitched.isFinite, (0...100).contains(pitched) else {
                throw InvalidGuide.inconsistentEvidence
            }
            rows.append(Row(id: "vocals", title: "First pitched vocal note",
                            detail: String(format: "%.1f%% pitched", pitched), seconds: first.start))
        }
        return StudioEvidence(bpm: dna.bpm, duration: dna.duration, rows: rows,
                              uncertainty: dna.uncertainty, coincidences: coincidences)
    }
}
#endif
