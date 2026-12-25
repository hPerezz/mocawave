import Foundation
import Darwin

nonisolated enum DJRekordboxWriter {
    static func save(_ data: Data, name: String, musicRoot: URL) throws -> URL {
        guard !data.isEmpty else { throw CocoaError(.fileWriteUnknown) }
        guard musicRoot.isFileURL, musicRoot.path.hasPrefix("/"),
              musicRoot.host == nil || musicRoot.host == "" || musicRoot.host == "localhost"
        else { throw CocoaError(.fileWriteInvalidFileName) }

        try Task.checkCancellation()
        let root = open(musicRoot.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard root >= 0 else { throw posixError() }
        defer { close(root) }
        let mocawave = try openDirectory("Mocawave", in: root)
        defer { close(mocawave) }
        let rekordbox = try openDirectory("Rekordbox", in: mocawave)
        defer { close(rekordbox) }

        let temporaryName = ".export-\(UUID().uuidString).tmp"
        let file = openat(rekordbox, temporaryName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw posixError() }
        var published = false
        defer {
            close(file)
            if !published { unlinkat(rekordbox, temporaryName, 0) }
        }

        try data.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { throw CocoaError(.fileWriteUnknown) }
            var offset = 0
            while offset < buffer.count {
                try Task.checkCancellation()
                let written = Darwin.write(file, base.advanced(by: offset), min(buffer.count - offset, 64 * 1024))
                if written < 0 {
                    if errno == EINTR { continue }
                    throw posixError()
                }
                guard written > 0 else { throw CocoaError(.fileWriteUnknown) }
                offset += written
            }
        }
        guard fsync(file) == 0 else { throw posixError() }

        let stem = sanitizedStem(name)
        var number = 1
        while true {
            try Task.checkCancellation()
            let filename = number == 1 ? "\(stem).xml" : "\(stem) \(number).xml"
            if renameatx_np(rekordbox, temporaryName, rekordbox, filename, UInt32(RENAME_EXCL)) == 0 {
                published = true
                return musicRoot.appendingPathComponent("Mocawave", isDirectory: true)
                    .appendingPathComponent("Rekordbox", isDirectory: true)
                    .appendingPathComponent(filename, isDirectory: false)
            }
            guard errno == EEXIST else { throw posixError() }
            number += 1
        }
    }

    private static func openDirectory(_ name: String, in parent: Int32) throws -> Int32 {
        if mkdirat(parent, name, 0o700) != 0, errno != EEXIST {
            throw posixError()
        }
        let directory = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw posixError() }
        return directory
    }

    private static func sanitizedStem(_ name: String) -> String {
        let converted = name.unicodeScalars.map { scalar in
            scalar == "/" || scalar == ":" || CharacterSet.controlCharacters.contains(scalar) ? "-" : String(scalar)
        }.joined()
        let trimmed = converted.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        var result = ""
        var bytes = 0
        for character in trimmed {
            let size = String(character).utf8.count
            guard bytes + size <= 200 else { break }
            result.append(character)
            bytes += size
        }
        result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty || result == "." || result == ".." ? "Playlist" : result
    }

    private static func posixError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
