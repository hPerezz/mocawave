import AVFoundation
import CryptoKit
import Darwin
import Foundation

/// Verified, read-only URLs for explicit A/B audition.
nonisolated struct MidiPreviewPair: Equatable, Sendable {
    let baseURL: URL
    let proposalURL: URL
    let frames: Int64
    let gain: Double

    var sampleRate: Double { 44_100 }
    var duration: Double { Double(frames) / sampleRate }
}

nonisolated enum MidiPreviewPairReader {
    static func pair(for proposal: MidiProposal, source: URL, guide: URL,
                     musicRoot: URL? = nil) async -> MidiPreviewPair? {
        // Revalidate the current source and guide, including their paths and original hashes.
        let verified = await MidiProposalReader.proposals(for: source, guide: guide,
                                                          part: proposal.part, musicRoot: musicRoot)
        guard !Task.isCancelled, verified.contains(proposal) else { return nil }
        let task = Task.detached(priority: .utility) { readPair(proposal) }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private struct Manifest: Decodable {
        struct Origin: Decodable { let sha256: String }
        let source: Origin
        let base: Origin
        let duration: Double
    }

    private struct Metadata: Decodable {
        let schema: Int
        let requestId: String
        let version: String
        let part: String
        let sourceSha256: String
        let baseSha256: String
        let proposalSha256: String
        let sampleRate: Int
        let frames: Int64
        let gain: Double
        let baseAudioSha256: String
        let proposalAudioSha256: String
    }

    private static func readPair(_ proposal: MidiProposal) -> MidiPreviewPair? {
        let version = proposal.midiURL.deletingLastPathComponent()
        let folder = version.appendingPathComponent("preview-v1")
        let base = folder.appendingPathComponent("base.flac")
        let candidate = folder.appendingPathComponent("proposal.flac")
        let decoder = JSONDecoder()
        let suffix = Data(",\"version\":\"\(proposal.version)\"}".utf8)
        guard let manifestBytes = document(at: version.appendingPathComponent("proposal.json")),
              manifestBytes.count > suffix.count, manifestBytes.suffix(suffix.count) == suffix,
              digest(Data(manifestBytes.dropLast(suffix.count)) + Data([125])) == proposal.version,
              let manifest = try? decoder.decode(Manifest.self, from: manifestBytes),
              let bytes = document(at: folder.appendingPathComponent("preview.json")),
              let metadata = try? decoder.decode(Metadata.self, from: bytes),
              metadata.schema == 1, metadata.requestId == proposal.requestID, metadata.version == proposal.version,
              metadata.part == proposal.part, metadata.sourceSha256 == manifest.source.sha256,
              metadata.baseSha256 == manifest.base.sha256, metadata.proposalSha256 == digest(proposal.midiData),
              metadata.sampleRate == 44_100, metadata.frames > 0, metadata.gain.isFinite,
              metadata.gain > 0, metadata.gain <= 1,
              abs(Double(metadata.frames) - (manifest.duration * 44_100).rounded(.toNearestOrEven)) < 0.5,
              validAudio(at: base, frames: metadata.frames, hash: metadata.baseAudioSha256),
              validAudio(at: candidate, frames: metadata.frames, hash: metadata.proposalAudioSha256),
              !Task.isCancelled else { return nil }
        return MidiPreviewPair(baseURL: base, proposalURL: candidate, frames: metadata.frames, gain: metadata.gain)
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func document(at url: URL) -> Data? {
        withFile(at: url) { file in
            let bytes = try file.read(upToCount: 131_073) ?? Data()
            guard !bytes.isEmpty, bytes.count <= 131_072 else { throw CocoaError(.fileReadCorruptFile) }
            return bytes
        }
    }

    private static func validAudio(at url: URL, frames: Int64, hash: String) -> Bool {
        withFile(at: url) { file in
            // FLAC begins with a mandatory 34-byte STREAMINFO block. The packed
            // fields specify sample rate, channels, bit depth and total samples.
            let header = try file.read(upToCount: 42) ?? Data()
            guard header.count == 42, header.prefix(4) == Data("fLaC".utf8),
                  header[4] & 0x7F == 0, header[5..<8] == Data([0, 0, 34]) else { return false }
            let format = header[18..<26].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            guard format >> 44 == 44_100, (format >> 41) & 7 == 1,
                  (format >> 36) & 31 == 23,
                  format & 0xFFFFFFFFF == UInt64(frames) else { return false }
            var sha = SHA256()
            sha.update(data: header)
            var payload = false
            while let bytes = try file.read(upToCount: 1_048_576), !bytes.isEmpty {
                if Task.isCancelled { throw CancellationError() }
                payload = true
                sha.update(data: bytes)
            }
            guard payload, sha.finalize().map({ String(format: "%02x", $0) }).joined() == hash else { return false }
            let audio = try AVAudioFile(forReading: url)
            guard audio.fileFormat.sampleRate == 44_100, audio.fileFormat.channelCount == 2,
                  audio.length == frames, let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat,
                                                                        frameCapacity: 8192) else { return false }
            // Exercise the decoder, including all frames, without auditioning the audio.
            var decoded: Int64 = 0
            while decoded < frames {
                if Task.isCancelled { return false }
                try audio.read(into: buffer, frameCount: AVAudioFrameCount(min(8192, frames - decoded)))
                guard buffer.frameLength > 0 else { return false }
                decoded += Int64(buffer.frameLength)
            }
            return decoded == frames
        } ?? false
    }

    /// Resolve components by descriptor and check that the same regular file
    /// remains in place throughout the operation.
    private static func withFile<T>(at url: URL, _ consume: (FileHandle) throws -> T) -> T? {
        guard url.isFileURL, url.pathComponents.first == "/", let name = url.pathComponents.last else { return nil }
        let components = url.pathComponents.dropFirst().dropLast()
        guard (Array(components) + [name]).allSatisfy({
            !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/") && !$0.utf8.contains(0)
        }) else { return nil }
        var directory = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard directory >= 0 else { return nil }
        defer { close(directory) }
        for component in components {
            let next = openat(directory, component, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
            guard next >= 0 else { return nil }
            close(directory)
            directory = next
        }
        let descriptor = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var before = stat(), after = stat(), current = stat()
        guard fstat(descriptor, &before) == 0, before.st_mode & S_IFMT == S_IFREG,
              before.st_nlink == 1, before.st_size > 0,
              let result = try? consume(file), fstat(descriptor, &after) == 0,
              fstatat(directory, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
              current.st_dev == after.st_dev, current.st_ino == after.st_ino,
              before.st_size == after.st_size,
              before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
              before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
              before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec else { return nil }
        return result
    }
}
