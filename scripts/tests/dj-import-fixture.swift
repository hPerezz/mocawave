import Foundation
import UniformTypeIdentifiers

@main struct Fixture {
    static func main() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let audio = base.appendingPathComponent("A.wav")
        let invalid = base.appendingPathComponent("B.txt")
        try Data().write(to: audio)
        try Data().write(to: invalid)
        let providers = [
            NSItemProvider(item: audio as NSURL, typeIdentifier: UTType.fileURL.identifier),
            NSItemProvider(item: base.dataRepresentation as NSData, typeIdentifier: UTType.fileURL.identifier),
            NSItemProvider(item: audio.absoluteString as NSString, typeIdentifier: UTType.fileURL.identifier),
            NSItemProvider(item: invalid as NSURL, typeIdentifier: UTType.fileURL.identifier),
            NSItemProvider(item: "https://example.com" as NSString, typeIdentifier: UTType.fileURL.identifier)
        ]
        let results: [URL?] = await withCheckedContinuation { continuation in DJLibraryImport.collect(providers) { continuation.resume(returning: $0) } }
        precondition(results.count == 5)
        precondition(results[0] == audio && results[1] == base && results[2] == audio && results[3] == invalid && results[4] == nil)
        precondition(DJLibraryImport.kind(of: audio) == .audio)
        precondition(DJLibraryImport.kind(of: base) == .folder)
        precondition(DJLibraryImport.kind(of: invalid) == .unsupported)
        precondition(Set(results.compactMap { $0 }).count == 3)
        let defaults = UserDefaults(suiteName: "Mocawave.ImportFixture." + UUID().uuidString)!
        let folders = DJFolderStore(defaults: defaults, storageKey: "folders")
        let files = DJFolderStore(defaults: defaults, storageKey: "files", directories: false)
        do {
            try files.remember(audio)
            try folders.remember(base)
            try files.remember(audio)
            precondition(defaults.data(forKey: "files") != nil && defaults.data(forKey: "folders") != nil)
            let restoredFiles = DJFolderStore(defaults: defaults, storageKey: "files", directories: false)
            let restoredFolders = DJFolderStore(defaults: defaults, storageKey: "folders")
            precondition(restoredFiles.restore().count == 1 && restoredFolders.restore().count == 1)
            print("PASS: independent folder and file bookmark stores persisted, deduplicated, and restored")
        } catch {
            throw error
        }
        print("PASS: five NSItemProviders, URL/Data/String, deduplication and classification")
    }
}
