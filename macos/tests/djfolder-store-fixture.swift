import Foundation

@main
struct Fixture {
    @MainActor
    static func main() throws {
        let suite = "DJFolderStore.fixture.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = "fixtures"
        let empty = DJFolderStore(defaults: defaults, storageKey: key)
        precondition(empty.restore().isEmpty)
        precondition(empty.unavailableCount == 0)

        // A malformed bookmark is preserved across restore calls and instances.
        let original: [[String: String]] = [["path": "/fixture/unmounted", "bookmark": Data([1, 2, 3]).base64EncodedString()]]
        defaults.set(try JSONSerialization.data(withJSONObject: original), forKey: key)
        let store = DJFolderStore(defaults: defaults, storageKey: key)
        precondition(store.restore().isEmpty)
        precondition(store.unavailableCount == 1)
        let reopened = DJFolderStore(defaults: defaults, storageKey: key)
        precondition(reopened.restore().isEmpty)
        precondition(reopened.unavailableCount == 1)
        do {
            try reopened.remember(URL(fileURLWithPath: "/fixture/nonexistent"))
            fatalError("Expected inaccessible directory")
        } catch {}
        precondition(reopened.restore().isEmpty)
        precondition(reopened.unavailableCount == 1)
        print("DJ folder persistence fixture passed")
    }
}
