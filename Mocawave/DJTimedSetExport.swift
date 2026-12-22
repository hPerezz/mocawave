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

    static func save(name: String, entries: [DJTimedSet.Entry], metadata: [URL: DJTrackMetadata],
                     cues: [URL: [Cue]], anchor: URL?, impact: Double, musicRoot: URL) throws -> URL {
        guard musicRoot.isFileURL, !entries.isEmpty, impact.isFinite else {
            throw ExportError.invalidSet
        }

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
            guard entry.start.isFinite, entry.start >= 0, entry.duration.isFinite, entry.duration > 0,
                  entry.overlap.isFinite, entry.overlap >= 0, entry.overlap <= entry.duration,
                  (entry.start + entry.duration).isFinite else {
                throw ExportError.invalidSet
            }

            let info = metadata[entry.url] ?? metadata[url]
            let title = info?.title ?? url.deletingPathExtension().lastPathComponent
            let artist = info?.artist ?? ""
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

            add(0, "IN")
            if index + 1 < entries.count {
                add(entries[index + 1].start - entry.start, "MIX")
            }
            if isAnchor {
                add(relativeImpact, "IMPACT")
                add(relativeImpact - 10, "10s TO IMPACT")
            }
            for cue in cues[entry.url] ?? cues[url] ?? [] {
                guard (0...1).contains(cue.confidence), cue.isManual || cue.confidence > 0.5,
                      cue.time.isFinite, cue.time >= 0, cue.time < duration else { continue }
                let milliseconds = (cue.time * 1000).rounded(.down)
                guard !marks.contains(where: { ($0.time * 1000).rounded(.down) == milliseconds }) else { continue }
                marks.append(cue)
            }

            paths.append(url.path)
            tracks.append(.init(url: url, title: title, artist: artist, duration: duration, cues: marks))
            schedule.append([String(index + 1), csv(title), csv(artist), seconds(entry.start),
                             seconds(entry.start + duration), seconds(duration), seconds(entry.overlap),
                             isAnchor ? seconds(impact) : ""].joined(separator: ","))
        }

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

    private static func safeName(_ name: String) -> String {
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
