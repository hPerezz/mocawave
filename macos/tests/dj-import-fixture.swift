import AppKit
import Foundation
import UniformTypeIdentifiers

@main struct Fixture {
    static func main() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let audio = base.appendingPathComponent("A.wav")
        let invalid = base.appendingPathComponent("B.txt")
        let playlist = base.appendingPathComponent("set.m3u8")
        try Data().write(to: audio)
        try Data().write(to: invalid)
        try Data("#EXTM3U\nA.wav\n".utf8).write(to: playlist)

        let failing = NSItemProvider()
        failing.registerItem(forTypeIdentifier: UTType.fileURL.identifier) { completion, _, _ in
            completion?(nil, NSError(domain: "Mocawave.ImportFixture", code: 1))
        }
        let providers = [
            NSItemProvider(item: audio as NSURL, typeIdentifier: UTType.fileURL.identifier),
            NSItemProvider(item: base.dataRepresentation as NSData, typeIdentifier: UTType.fileURL.identifier),
            failing,
            NSItemProvider(item: playlist as NSURL, typeIdentifier: UTType.fileURL.identifier),
            NSItemProvider(item: audio.absoluteString as NSString, typeIdentifier: UTType.fileURL.identifier),
            NSItemProvider(item: invalid as NSURL, typeIdentifier: UTType.fileURL.identifier),
            NSItemProvider(item: "https://example.com" as NSString, typeIdentifier: UTType.fileURL.identifier)
        ]
        let results: [URL?] = await withCheckedContinuation { continuation in DJLibraryImport.collect(providers) { continuation.resume(returning: $0) } }
        precondition(results == [audio, base, nil, playlist, audio, invalid, nil])
        precondition(DJLibraryImport.kind(of: audio) == .audio)
        precondition(DJLibraryImport.kind(of: base) == .folder)
        precondition(DJLibraryImport.kind(of: playlist) == .playlist)
        precondition(DJLibraryImport.kind(of: invalid) == .unsupported)
        precondition(Set(results.compactMap { $0 }).count == 4)

        // Pass --appkit-pasteboard to include the integration test on macOS.
        // It requires access to the system private pasteboard service.
        if CommandLine.arguments.contains("--appkit-pasteboard") {
            // Simulate Finder's file URL payload using real AppKit pasteboard writers.
            // A unique private pasteboard avoids changing the user's clipboard.
            let draggedURLs = [base, playlist, audio]
            let draggingItems = draggedURLs.map { NSDraggingItem(pasteboardWriter: $0 as NSURL) }
            let pasteboard = NSPasteboard.withUniqueName()
            defer { pasteboard.releaseGlobally() }
            let writers = draggingItems.compactMap { $0.item as? NSPasteboardWriting }
            precondition(writers.count == draggedURLs.count)
            precondition(pasteboard.writeObjects(writers))
            let pastedItems = pasteboard.pasteboardItems ?? []
            precondition(pastedItems.count == draggedURLs.count)
            let draggedProviders = try pastedItems.map { item in
                guard let data = item.data(forType: .fileURL) else {
                    throw NSError(domain: "Mocawave.ImportFixture", code: 2)
                }
                return NSItemProvider(item: data as NSData, typeIdentifier: UTType.fileURL.identifier)
            }
            let droppedURLs: [URL?] = await withCheckedContinuation { continuation in
                DJLibraryImport.collect(draggedProviders) { continuation.resume(returning: $0) }
            }
            precondition(droppedURLs == draggedURLs.map(Optional.some))
            precondition(droppedURLs.compactMap { $0 }.map { DJLibraryImport.kind(of: $0) } == [.folder, .playlist, .audio])
            print("PASS: mixed AppKit dragging items through private pasteboard and production import collector")
        } else {
            print("SKIP: AppKit private pasteboard integration (run with --appkit-pasteboard)")
        }

        let suite = "Mocawave.ImportFixture." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let folders = DJFolderStore(defaults: defaults, storageKey: "folders")
        let files = DJFolderStore(defaults: defaults, storageKey: "files", directories: false)
        try files.remember(audio)
        try folders.remember(base)
        try files.remember(audio)
        precondition(defaults.data(forKey: "files") != nil && defaults.data(forKey: "folders") != nil)
        let restoredFiles = DJFolderStore(defaults: defaults, storageKey: "files", directories: false)
        let restoredFolders = DJFolderStore(defaults: defaults, storageKey: "folders")
        precondition(restoredFiles.restore().map { $0.resolvingSymlinksInPath().path } == [audio.resolvingSymlinksInPath().path])
        precondition(restoredFolders.restore().map { $0.resolvingSymlinksInPath().path } == [base.resolvingSymlinksInPath().path])
        precondition(restoredFiles.unavailableCount == 0 && restoredFolders.unavailableCount == 0)
        print("PASS: independent folder and file bookmark stores persisted, deduplicated, and restored")
        print("PASS: seven NSItemProviders, URL/Data/String, failed load, playlist, deduplication and classification")
    }
}
