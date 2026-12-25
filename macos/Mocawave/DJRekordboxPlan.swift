import Foundation

/// Resolves the selected playlist and its cue sources for offline Rekordbox export.
nonisolated enum DJRekordboxPlan {
    struct Source: Sendable {
        let duration: Double?
        let cues: [Cue]
    }

    typealias Report = DJRekordboxXML.Report

    static func make(name: String, urls: [URL], metadata: [URL: DJTrackMetadata],
                     open: [URL: Source], closed: [URL: Source]) throws -> Report {
        let open = try standardizedKeys(open)
        let closed = try standardizedKeys(closed)
        var tracks: [DJRekordboxXML.Track] = []
        for url in urls {
            try Task.checkCancellation()
            let key = url.standardizedFileURL
            let info = metadata[key] ?? metadata[url]
            let title = info?.title.flatMap {
                $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0
            }
            let source = open[key] ?? closed[key]
            tracks.append(.init(url: url,
                                title: title ?? key.deletingPathExtension().lastPathComponent,
                                artist: info?.artist ?? "",
                                duration: source?.duration,
                                cues: source?.cues ?? []))
        }
        return try DJRekordboxXML.encodeReporting(name: name, tracks: tracks)
    }

    private static func standardizedKeys<Value>(_ values: [URL: Value]) throws -> [URL: Value] {
        var result: [URL: Value] = [:]
        for (url, value) in values {
            try Task.checkCancellation()
            let key = url.standardizedFileURL
            if result[key] == nil || key == url {
                result[key] = value
            }
        }
        return result
    }
}
