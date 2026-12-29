import Foundation

/// Writes an offline set package. Audio files are only referenced by their local paths.
nonisolated enum DJTimedSetExport {
    enum ExportError: LocalizedError {
        case invalidSet
        case invalidTrack(URL)

        var errorDescription: String? {
            switch self {
            case .invalidSet: return "The set has an invalid or missing schedule."
            case .invalidTrack(let url): return "Cannot export the track at \(url.path)."
            }
        }
    }

    /// Which cues go to rekordbox.
    enum Cues: String, CaseIterable, Sendable {
        case all, mix, none
        static let key = "DJExport.cues"
        static var chosen: Cues { UserDefaults.standard.string(forKey: key).flatMap(Cues.init) ?? .all }
    }

    /// The one file rekordbox is pointed at. Every export refreshes it, so the setup is done once.
    static func libraryFile(musicRoot: URL) -> URL {
        musicRoot.appendingPathComponent("Mocawave/rekordbox.xml")
    }

    static func playlistFile(in folder: URL) -> URL? {
        try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .first { $0.pathExtension == "m3u8" }
    }

    /// Rewrites the shared library with every exported set, the current one first.
    static func saveLibrary(_ playlists: [DJRekordboxXML.Playlist], musicRoot: URL) throws -> URL {
        let file = libraryFile(musicRoot: musicRoot)
        let data = try DJRekordboxXML.encode(playlists: playlists, folder: "Mocawave").data
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
        return file
    }

    /// The order alone, for any other player. A list exported again replaces its own file. The lists of one folder go together.
    static func saveList(name: String, paths: [String], tracks: [DJRekordboxXML.Track] = [], group: String? = nil, musicRoot: URL) throws -> URL {
        let base = safeName(name), folder = musicRoot.appendingPathComponent("Mocawave/Exports/\(group.map(safeName) ?? base)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if !tracks.isEmpty {
            let xml = try DJRekordboxXML.encode(name: name, tracks: tracks)
            try xml.write(to: folder.appendingPathComponent("\(base).xml"), options: .atomic)
        }
        try Data((paths.joined(separator: "\n") + "\n").utf8).write(to: folder.appendingPathComponent("\(base).m3u8"), options: .atomic)
        return folder
    }

    static func save(name: String, entries: [DJTimedSet.Entry], metadata: [URL: DJTrackMetadata],
                     cues: [URL: [Cue]], parts: [URL: DJTrackParts] = [:], anchor: URL?, impact: Double, musicRoot: URL, include: Cues = .all, copies: [URL: URL] = [:]) throws -> URL {
        guard musicRoot.isFileURL else { throw ExportError.invalidSet }
        let manager = FileManager.default
        let (tracks, paths, schedule) = try prepare(entries: entries, metadata: metadata, cues: cues, parts: parts,
                                                    anchor: anchor, impact: impact, include: include, copies: copies)
        let xml = try DJRekordboxXML.encode(name: name, tracks: tracks)
        let playlist = Data((paths.joined(separator: "\n") + "\n").utf8)
        let csv = Data((schedule.joined(separator: "\r\n") + "\r\n").utf8)
        let sets = musicRoot.appendingPathComponent("Mocawave/Sets", isDirectory: true)
        try manager.createDirectory(at: sets, withIntermediateDirectories: true)

        let base = safeName(name)
        var suffix = 1
        var folder: URL
        while true {
            folder = sets.appendingPathComponent(suffix == 1 ? base : "\(base) (\(suffix))", isDirectory: true)
            do {
                try manager.createDirectory(at: folder, withIntermediateDirectories: false)
                break
            } catch let error as NSError where error.domain == NSCocoaErrorDomain &&
                error.code == NSFileWriteFileExistsError {
                suffix += 1
            }
        }

        do {
            try playlist.write(to: folder.appendingPathComponent("\(base).m3u8"), options: .withoutOverwriting)
            try xml.write(to: folder.appendingPathComponent("Rekordbox.xml"), options: .withoutOverwriting)
            try csv.write(to: folder.appendingPathComponent("Schedule.csv"), options: .withoutOverwriting)
        } catch {
            // The directory was reserved by this call. Clean up only our newly created package.
            try? manager.removeItem(at: folder)
            throw error
        }
        return folder
    }

    /// The tracks of a set with their timing cues, for the package and the shared library. `copies` are the files to play
    /// instead of the originals, with every sample in the same place. A playlist is not `timed`: nothing is mixed yet, so
    /// only the first beat is marked, and a track whose length is not known goes without cues.
    static func prepare(entries: [DJTimedSet.Entry], metadata: [URL: DJTrackMetadata], cues: [URL: [Cue]],
                        parts: [URL: DJTrackParts] = [:], anchor: URL?, impact: Double, include: Cues = .all,
                        copies: [URL: URL] = [:], timed: Bool = true) throws
        -> (tracks: [DJRekordboxXML.Track], playlist: [String], schedule: [String]) {
        guard !entries.isEmpty, impact.isFinite else { throw ExportError.invalidSet }
        let manager = FileManager.default
        var tracks: [DJRekordboxXML.Track] = []
        var paths = ["#EXTM3U"]
        var schedule = ["Order,Track,Artist,Start (s),End (s),Duration (s),Incoming overlap (s),Impact (s)"]

        for (index, entry) in entries.enumerated() {
            try Task.checkCancellation()
            let url = entry.url.standardizedFileURL
            guard entry.url.isFileURL, url.path.hasPrefix("/"),
                  !url.path.contains(where: \.isNewline),
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  manager.isReadableFile(atPath: url.path) else {
                throw ExportError.invalidTrack(entry.url)
            }
            guard entry.start.isFinite, entry.start >= 0, entry.duration.isFinite, entry.duration > 0 || !timed,
                  entry.overlap.isFinite, entry.overlap >= 0, entry.overlap <= entry.duration,
                  (entry.start + entry.duration).isFinite else {
                throw ExportError.invalidSet
            }

            let played = (copies[url] ?? url).standardizedFileURL
            guard manager.isReadableFile(atPath: played.path) else { throw ExportError.invalidTrack(played) }
            let info = metadata[entry.url] ?? metadata[url]
            let name = DJTrackName(url, title: info?.title, artist: info?.artist)
            let title = name.title
            let artist = name.artist ?? ""
            let duration = entry.duration
            let isAnchor = anchor?.standardizedFileURL == url
            let relativeImpact = ((impact - entry.start) * 1000).rounded() / 1000
            guard !isAnchor || (relativeImpact >= 0 && relativeImpact < duration) else {
                throw ExportError.invalidSet
            }

            var marks: [Cue] = []
            func add(_ time: Double, _ label: String) {
                guard time.isFinite, time >= 0, time < duration else { return }
                let milliseconds = (time * 1000).rounded(.down)
                if let existing = marks.firstIndex(where: { ($0.time * 1000).rounded(.down) == milliseconds }) {
                    let labels = (marks[existing].label ?? "").components(separatedBy: " / ")
                    if !labels.contains(label) {
                        marks[existing].label = (labels + [label]).joined(separator: " / ")
                    }
                } else {
                    marks.append(Cue(kind: .cue, time: time, confidence: 1, isManual: true, label: label))
                }
            }

            var hot: [DJHotCue] = [], skipped: [DJHotCue] = []
            func pad(_ code: DJCueCode, _ time: Double, _ label: String? = nil, _ confidence: DJCueConfidence = .high) {
                let point = DJHotCue(code: code, time: time, label: label, confidence: confidence)
                if confidence == .low { skipped.append(point) }
                else if time.isFinite && time >= 0 && time < duration { hot.append(point) }
            }

            let mine = parts[url] ?? parts[entry.url]
            // "?" means the "1" was not certain: count it by ear before trusting it.
            var enter = entry.sureIn || mine?.onBar(entry.cueIn) != nil ? "IN" : "IN ?"
            if timed, index > 0, let low = mine?.low, let before = parts[entries[index - 1].url.standardizedFileURL]?.low, let gap = lowGap(before, low) {
                enter += " " + gap
            }
            let intro = (cues[entry.url] ?? cues[url] ?? []).first { $0.kind == .intro && $0.isManual && $0.time >= 0 && $0.time < duration }
            let start = (!timed ? intro?.time : nil) ?? mine?.onBar(entry.cueIn) ?? entry.cueIn
            if !timed && intro != nil { enter = intro?.label ?? "IN" }
            if start >= 0 && start < duration {
                add(start, enter)
                pad(.enter, start, enter, enter.contains("?") ? .medium : .high)
            }
            if timed, index + 1 < entries.count {
                let planned = entry.cueOut ?? entries[index + 1].start - entry.start
                // A way out past the end is no use on the player: the outro is the last good moment.
                let outro = (cues[entry.url] ?? cues[url] ?? []).last { $0.kind == .outro && $0.time < duration }?.time
                let late = planned >= duration, time = late ? outro ?? planned : planned
                let label = "OUT" + (entry.bars.map { " \($0) bars" } ?? "") + (entry.sureOut && !late ? "" : " ?")
                add(time, label)
                pad(.leave, time, label, label.contains("?") ? .medium : .high)
            }
            if isAnchor {
                add(relativeImpact, "IMPACT")
                add(relativeImpact - 10, "10s TO IMPACT")
            }
            if include == .all {
                let found = (cues[entry.url] ?? cues[url] ?? []).filter { $0.isManual || $0.confidence > 0.5 }.sorted { $0.time < $1.time }
                if let kick = mine?.drumKick ?? mine?.kick, kick > start + 1, kick < duration {
                    let agrees = mine?.kick.map { abs($0 - kick) <= 0.08 } ?? false
                    let trust: DJCueConfidence = mine?.drumKick != nil && !agrees ? .medium : .high
                    let label = trust.label("KICK")
                    add(kick, label)
                    pad(.kick, kick, label, trust)
                }
                if let first = found.first(where: { $0.kind == .breakdown && $0.time >= 0 && $0.time < duration }) {
                    let time = first.isManual ? first.time : mine?.grid?.snap(first.time, .breakdown) ?? first.time
                    let trust: DJCueConfidence = first.isManual || (mine?.grid?.sure == true && first.confidence >= 0.8) ? .high : .medium
                    pad(.breakdown, time, trust.label("BREAK"), trust)
                }
                for point in mine?.passageCues(duration: duration) ?? [] {
                    let cue = point.cue
                    if point.hot { pad(cue.code, cue.time, cue.label, cue.confidence) }
                    if cue.confidence != .low { add(cue.time, cue.label ?? cue.code.name) }
                }
            }
            for cue in include == .all ? cues[entry.url] ?? cues[url] ?? [] : [] {
                guard (0...1).contains(cue.confidence), cue.isManual || cue.confidence > 0.5,
                      cue.time.isFinite, cue.time >= 0, cue.time < duration else { continue }
                var cue = cue
                if !cue.isManual && cue.kind == .breakdown, let aligned = mine?.grid?.snap(cue.time, .breakdown) {
                    guard aligned < duration else { continue }
                    cue.time = aligned
                }
                let milliseconds = (cue.time * 1000).rounded(.down)
                guard !marks.contains(where: { ($0.time * 1000).rounded(.down) == milliseconds }) else { continue }
                marks.append(cue)
            }
            marks = include == .none ? [] : fitting(marks)

            let caption = (artist.isEmpty ? title : "\(artist) - \(title)").components(separatedBy: .newlines).joined(separator: " ")
            paths.append("#EXTINF:\(duration > 0 ? Int(duration.rounded()) : -1),\(caption)")
            paths.append(played.path)
            tracks.append(.init(url: played, title: title, artist: artist, duration: duration, cues: marks,
                                bytes: try? played.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                                key: info?.key.map { KeyNotation.current.text($0) }, hot: include == .none ? [] : hot, skippedPads: skipped))
            schedule.append([String(index + 1), csv(title), csv(artist), seconds(entry.start),
                             seconds(entry.start + duration), seconds(duration), seconds(entry.overlap),
                             isAnchor ? seconds(impact) : ""].joined(separator: ","))
        }
        return (tracks, paths, schedule)
    }

    /// Set to the same volume, this track's kick and bass are weaker or stronger than those before it. Under 1.5 dB nobody notices.
    static func lowGap(_ before: Double, _ now: Double) -> String? {
        let gap = now - before
        guard gap.isFinite, abs(gap) >= 1.5 else { return nil }
        return String(format: "low %+.0fdB", locale: Locale(identifier: "en_US_POSIX"), gap)
    }

    /// rekordbox and the players hold ten memory cues per track. The timing and hand-made cues stay;
    /// the found sections that say least about the mix go first.
    static let cueLimit = 10
    private static let extras: Set<String> = Set([DJCueCode.kick, .voice, .voiceEnds, .solo, .soloEnds].map(\.name))
    private static func fitting(_ marks: [Cue]) -> [Cue] {
        guard marks.count > cueLimit else { return marks }
        func rank(_ cue: Cue) -> Int {
            // Written here, unlike the artist's own, which never give way.
            if let label = cue.label, extras.contains(label.replacingOccurrences(of: " ?", with: "")) { return 1 }
            if cue.isManual { return 0 }
            switch cue.kind {
            case .drop, .chorus: return 2
            case .breakdown, .bridge: return 3
            case .outro: return 4
            case .build, .preChorus, .verse, .solo: return 5
            case .intro, .cue: return 6
            }
        }
        return Array(marks.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
            .prefix(cueLimit).map(\.element))
    }

    static func safeName(_ name: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/:\\").union(.controlCharacters)
        let sanitized = name.components(separatedBy: forbidden).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return sanitized.isEmpty ? "Timed Set" : String(sanitized.prefix(100))
    }

    private static func seconds(_ value: Double) -> String {
        String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    private static func csv(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
