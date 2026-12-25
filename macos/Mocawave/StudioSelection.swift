import Foundation
import CryptoKit

/// Remember only a validated Studio export. Never scan a user's music folders on launch.
struct StudioSelection {
    static var local: Self {
        Self(defaults: .standard, root: MidiClient.root.appendingPathComponent("Studio-26"))
    }

    let defaults: UserDefaults
    let root: URL

    private func preference(for source: URL) -> String? {
        let url = source.resolvingSymlinksInPath()
        guard let attrs = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
              let size = attrs.fileSize, let date = attrs.contentModificationDate else { return nil }
        let identity = "\(url.path)|\(size)|\(date.timeIntervalSince1970.bitPattern)"
        let digest = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        return "studio.guide." + digest
    }

    private func directory(_ key: String, source: URL) -> URL? {
        guard key.count == 64, key.allSatisfy({ $0.isHexDigit }) else { return nil }
        let name = source.deletingPathExtension().lastPathComponent.replacingOccurrences(of: ":", with: "-")
        guard !name.isEmpty, name != ".", name != ".." else { return nil }
        let dir = root.appendingPathComponent(key).appendingPathComponent(name, isDirectory: true)
        guard dir.resolvingSymlinksInPath().path.hasPrefix(root.resolvingSymlinksInPath().path + "/") else { return nil }
        return dir
    }

    func remember(_ set: MidiSet, for source: URL) {
        let key = set.directory.deletingLastPathComponent().lastPathComponent
        guard set.manifest.version == 26, directory(key, source: source)?.path == set.directory.path,
              let pref = preference(for: source) else { return }
        defaults.set(key, forKey: pref)
    }

    func restored(for source: URL) -> MidiSet? {
        guard let pref = preference(for: source), let key = defaults.string(forKey: pref),
              let dir = directory(key, source: source) else { return nil }
        return MidiClient.validatedStudio(directory: dir, source: source)
    }
}
