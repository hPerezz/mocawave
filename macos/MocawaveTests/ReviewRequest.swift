import Foundation

/// A bass request as the local queue keeps it, for the tests of what reads that queue.
enum ReviewRequest {
    static func save(source: URL, guide: URL, seconds: Double, range: [Double], in folder: URL) throws -> URL {
        let id = UUID().uuidString, file = folder.appendingPathComponent(id + ".json")
        let request: [String: Any] = ["id": id, "source": source.path, "guide": guide.path, "part": "bass", "note": "Inspect the bass", "seconds": seconds,
                                      "rangeSeconds": range, "created": ISO8601DateFormatter().string(from: Date())]
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: request, options: .sortedKeys).write(to: file)
        return file
    }
}
