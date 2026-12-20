import CryptoKit
import Darwin
import Foundation

/// The request's private selection state. The selected proposal is never applied to the guide.
nonisolated struct MidiReviewDecision: Sendable, Equatable {
    let revision: Int
    let acceptedVersion: String?
    var canUndo: Bool { acceptedVersion != nil }

    enum Error: LocalizedError, Equatable {
        case invalidLocation, invalidState, staleRevision, invalidProposal, incompatibleSelection, nothingToUndo
        case storage

        var errorDescription: String? {
            switch self {
            case .invalidLocation: "Review location is unavailable or linked."
            case .invalidState: "Review selection state is invalid or has changed."
            case .staleRevision: "Review state revision changed. Refresh and try again."
            case .invalidProposal: "The proposal, original audio or guide has changed."
            case .incompatibleSelection: "The selection history contains a different or unavailable guide part."
            case .nothingToUndo: "Only the currently accepted version can be undone."
            case .storage: "Unable to access or save the private review state."
            }
        }
    }

    static func load(for proposal: MidiProposal, source: URL, guide: URL,
                     musicRoot: URL? = nil) async throws -> Self {
        try await perform(.load, proposal: proposal, source: source, guide: guide, musicRoot: musicRoot)
    }

    static func accept(for proposal: MidiProposal, source: URL, guide: URL, expectedRevision: Int,
                       musicRoot: URL? = nil) async throws -> Self {
        try await perform(.accept(expectedRevision), proposal: proposal, source: source, guide: guide, musicRoot: musicRoot)
    }

    static func undo(for proposal: MidiProposal, source: URL, guide: URL, expectedRevision: Int,
                     musicRoot: URL? = nil) async throws -> Self {
        try await perform(.undo(expectedRevision), proposal: proposal, source: source, guide: guide, musicRoot: musicRoot)
    }

    private enum Operation: Sendable {
        case load, accept(Int), undo(Int)
    }

    private static func perform(_ operation: Operation, proposal: MidiProposal, source: URL,
                                guide: URL, musicRoot: URL?) async throws -> Self {
        let task = Task.detached(priority: .utility) {
            try await transact(operation, proposal: proposal, source: source, guide: guide, musicRoot: musicRoot)
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private static func transact(_ operation: Operation, proposal: MidiProposal, source: URL,
                                 guide: URL, musicRoot: URL?) async throws -> Self {
        // The production Music directory may be a system sandbox alias. Explicit test roots and
        // all descendants must be ordinary directories, as in MidiProposalReader.
        guard let uuid = UUID(uuidString: proposal.requestID),
              uuid.uuidString.lowercased() == proposal.requestID.lowercased(),
              isDigest(proposal.version) else { throw Error.invalidProposal }
        let root: URL
        if let musicRoot {
            root = musicRoot
        } else {
            guard let location = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first,
                  let actual = realpath(location.path, nil) else { throw Error.invalidLocation }
            defer { free(actual) }
            root = URL(fileURLWithPath: String(cString: actual), isDirectory: true)
        }
        let directory = try Directory.request(root: root, requestID: proposal.requestID, trustedRoot: musicRoot == nil)
        let lock = try await directory.openLock()
        defer { close(lock) }
        try directory.checkFile(lock, named: ".lock")
        // A Python publisher may hold this lock, or another Swift task may be awaiting validation.
        // Suspend instead of blocking a cooperative executor thread while waiting for flock.
        let lockDeadline = DispatchTime.now().uptimeNanoseconds + 10_000_000_000
        while flock(lock, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK || errno == EINTR else { throw Error.storage }
            guard DispatchTime.now().uptimeNanoseconds < lockDeadline else { throw Error.storage }
            try await Task.sleep(nanoseconds: 15_000_000)
        }
        defer { flock(lock, LOCK_UN) }
        try directory.checkFile(lock, named: ".lock")
        let state = try directory.readState(requestID: proposal.requestID)
        var next = state
        switch operation {
        case .load: break
        case .accept(let expected), .undo(let expected):
            guard state.revision == expected else { throw Error.staleRevision }
        }

        // Validate the exact snapshot being reviewed and all selection history against the active
        // source and guide. A request has one state.json, even if it has proposals for many parts.
        let verified = await MidiProposalReader.proposals(for: source, guide: guide, part: proposal.part, musicRoot: musicRoot)
        try Task.checkCancellation()
        guard verified.contains(proposal) else { throw Error.invalidProposal }
        let versions = Set(verified.filter { $0.requestID == proposal.requestID }.map(\.version))
        guard (state.history + [state.acceptedVersion]).compactMap({ $0 }).allSatisfy(versions.contains) else {
            throw Error.incompatibleSelection
        }
        switch operation {
        case .load:
            break
        case .accept:
            if state.acceptedVersion != proposal.version {
                next.history.append(state.acceptedVersion)
                next.acceptedVersion = proposal.version
            }
        case .undo:
            guard state.acceptedVersion == proposal.version, !state.history.isEmpty else { throw Error.nothingToUndo }
            next.acceptedVersion = next.history.removeLast()
        }

        // Reopen the directory and check both inode and lock to detect a displaced request while
        // validation was in flight. All writes are relative to the descriptor we actually locked.
        let current = try Directory.request(root: root, requestID: proposal.requestID, trustedRoot: musicRoot == nil)
        try directory.checkSameDirectory(current)
        try current.checkFile(lock, named: ".lock")
        guard try current.readState(requestID: proposal.requestID) == state else { throw Error.invalidState }
        if next != state {
            guard next.revision < Int.max else { throw Error.invalidState }
            next.revision += 1
            try directory.writeState(next)
        }
        return Self(revision: next.revision, acceptedVersion: next.acceptedVersion)
    }

    private static func isDigest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private struct State: Decodable, Equatable {
        let schema: Int
        let requestId: String
        var revision: Int
        var acceptedVersion: String?
        var history: [String?]

        private struct Document: Decodable {
            let sha256: String
        }

        static func empty(_ id: String) -> State {
            State(schema: 1, requestId: id, revision: 0, acceptedVersion: nil, history: [])
        }

        static func parse(_ data: Data, requestID: String) throws -> State {
            guard let state = try? JSONDecoder().decode(State.self, from: data),
                  let document = try? JSONDecoder().decode(Document.self, from: data),
                  state.schema == 1, state.requestId == requestID, state.revision > 0,
                  state.isValid, data == state.data, document.sha256 == state.checksum else { throw Error.invalidState }
            return state
        }

        private var isValid: Bool {
            guard revision >= history.count, (revision - history.count).isMultiple(of: 2),
                  (acceptedVersion == nil) == history.isEmpty,
                  (history + [acceptedVersion]).compactMap({ $0 }).allSatisfy(MidiReviewDecision.isDigest) else { return false }
            if history.isEmpty { return true }
            guard history[0] == nil, history.dropFirst().allSatisfy({ $0 != nil }) else { return false }
            let chain = history + [acceptedVersion]
            return zip(chain, chain.dropFirst()).allSatisfy { $0 != $1 }
        }

        // Every variable in the payload is a previously validated UUID, SHA-256, integer or null.
        // Writing the exact Python spelling also rejects ambiguous/duplicate keys and type changes.
        private func json(_ version: String?) -> String { version.map { "\"\($0)\"" } ?? "null" }

        private var content: String {
            "{\"acceptedVersion\":\(json(acceptedVersion)),\"history\":[\(history.map(json).joined(separator: ","))],\"requestId\":\"\(requestId)\",\"revision\":\(revision),\"schema\":1}"
        }

        private var checksum: String {
            SHA256.hash(data: Data(content.utf8)).map { String(format: "%02x", $0) }.joined()
        }

        var data: Data { Data((content.dropLast() + ",\"sha256\":\"\(checksum)\"}").utf8) }
    }

    private final class Directory {
        let fd: Int32
        private init(_ fd: Int32) { self.fd = fd }
        deinit { close(fd) }

        static func request(root: URL, requestID: String, trustedRoot: Bool) throws -> Directory {
            guard root.isFileURL, root.pathComponents.first == "/" else { throw Error.invalidLocation }
            let components = trustedRoot ? [] : Array(root.pathComponents.dropFirst())
            let start = open(trustedRoot ? root.path : "/", O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
            guard start >= 0 else { throw Error.invalidLocation }
            var directory = Directory(start)
            for component in components + ["Mocawave", "MIDI", "Proposals", requestID] {
                guard !component.isEmpty, component != ".", component != "..", !component.contains("/"),
                      !component.utf8.contains(0) else { throw Error.invalidLocation }
                let fd = openat(directory.fd, component, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
                guard fd >= 0 else { throw Error.invalidLocation }
                directory = Directory(fd)
            }
            return directory
        }

        func openLock() async throws -> Int32 {
            let flags = O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK
            // Two first-time reviewers may open the absent lock together. Darwin can return
            // ENOENT when an O_CREAT | O_NOFOLLOW open races another creation. Separate the
            // existing-file open from exclusive creation, and retry only expected race errors.
            for _ in 0..<20 {
                let existing = openat(fd, ".lock", flags)
                if existing >= 0 { return existing }
                guard errno == ENOENT else { throw Error.invalidLocation }
                let created = openat(fd, ".lock", flags | O_CREAT | O_EXCL, 0o600)
                if created >= 0 { return created }
                guard errno == EEXIST || errno == ENOENT else { throw Error.invalidLocation }
                try await Task.sleep(nanoseconds: 15_000_000)
            }
            throw Error.invalidLocation
        }

        func checkSameDirectory(_ other: Directory) throws {
            var a = stat(), b = stat()
            guard fstat(fd, &a) == 0, fstat(other.fd, &b) == 0,
                  a.st_dev == b.st_dev, a.st_ino == b.st_ino else { throw Error.invalidLocation }
        }

        func checkFile(_ descriptor: Int32, named name: String) throws {
            var file = stat(), entry = stat()
            guard fstat(descriptor, &file) == 0, file.st_mode & S_IFMT == S_IFREG, file.st_nlink == 1,
                  fstatat(fd, name, &entry, AT_SYMLINK_NOFOLLOW) == 0,
                  file.st_dev == entry.st_dev, file.st_ino == entry.st_ino else { throw Error.invalidLocation }
        }

        func readState(requestID: String) throws -> State {
            let descriptor = openat(fd, "state.json", O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
            guard descriptor >= 0 else {
                if errno == ENOENT { return .empty(requestID) }
                throw Error.invalidLocation
            }
            defer { close(descriptor) }
            try checkFile(descriptor, named: "state.json")
            var before = stat(), after = stat()
            let limit = 1_048_576
            guard fstat(descriptor, &before) == 0, before.st_size > 0, before.st_size <= limit else { throw Error.invalidState }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
            let data = try handle.read(upToCount: limit + 1) ?? Data()
            guard fstat(descriptor, &after) == 0, data.count == before.st_size,
                  before.st_size == after.st_size,
                  before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
                  before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
                  before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
                  before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec else { throw Error.invalidState }
            try checkFile(descriptor, named: "state.json")
            return try State.parse(data, requestID: requestID)
        }

        func writeState(_ state: State) throws {
            let data = state.data
            guard data.count <= 1_048_576 else { throw Error.invalidState }
            let temporary = ".state-\(UUID().uuidString)"
            let descriptor = openat(fd, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else { throw Error.storage }
            defer {
                close(descriptor)
                unlinkat(fd, temporary, 0)
            }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
            try handle.write(contentsOf: data)
            guard fsync(descriptor) == 0 else { throw Error.storage }
            try Task.checkCancellation()
            try checkFile(descriptor, named: temporary)
            guard renameat(fd, temporary, fd, "state.json") == 0, fsync(fd) == 0 else { throw Error.storage }
        }
    }
}
