#!/bin/zsh
# A call that finds Moca off turns it on once and goes again; other failures are not retried. No real helper is reached.
set -euo pipefail
repo=${0:A:h:h:h}; M=$repo/macos/Mocawave; temp=$(mktemp -d); trap 'rm -rf "$temp"' EXIT
cat > "$temp/Fixture.swift" <<'SWIFT'
import Foundation

nonisolated final class Fake: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var up = false, asked = 0, broken = URLError.cannotConnectToHost
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.asked += 1
        guard Self.up else { client?.urlProtocol(self, didFailWithError: URLError(Self.broken)); return }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        let body = request.url!.path == "/chat" ? "{\"type\":\"text\",\"text\":\"oi\"}\n{\"type\":\"done\"}\n"
            : "{\"listener\":\"astra\",\"key\":true,\"astra\":true,\"claude\":true,\"ears\":true,\"ffmpeg\":true}"
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@main struct Fixture {
    nonisolated(unsafe) static var woken = 0
    static func off(_ code: URLError.Code = .cannotConnectToHost) { Fake.up = false; Fake.asked = 0; Fake.broken = code; woken = 0 }
    static func problem(_ work: () async throws -> Void) async -> String? {
        do { try await work(); return nil } catch { return (error as? DJSetAgent.Problem)?.code }
    }

    static func main() async throws {
        URLProtocol.registerClass(Fake.self)
        // Nothing is started unless the app says how.
        off()
        var found = await DJSetAgent.state()
        precondition(found == nil && Fake.asked == 1)
        var code = await problem { _ = try await DJSetAgent.change(listener: "astra") }
        precondition(code == "offline")

        DJSetAgent.wake = { woken += 1; Fake.up = true; return true }
        off(); found = await DJSetAgent.look()
        precondition(found == nil && woken == 0)
        off(); found = await DJSetAgent.state()
        precondition(found?.listener == "astra" && woken == 1)
        off(); _ = try await DJSetAgent.change(listener: "astra")
        precondition(woken == 1 && Fake.asked == 2)
        off(); var said = ""
        try await DJSetAgent.chat("oi", conversation: [], context: "") { if case .text(let words) = $0 { said += words } }
        precondition(said == "oi" && woken == 1 && Fake.asked == 2)

        // A call that was cut off may have cost money already: it is not sent twice.
        off(.networkConnectionLost)
        code = await problem { _ = try await DJSetAgent.change(listener: "astra") }
        precondition(code == "offline" && woken == 0 && Fake.asked == 1)
        // It would not start: one try, and a clear reason.
        DJSetAgent.wake = { woken += 1; return false }
        off(); code = await problem { _ = try await DJSetAgent.change(listener: "astra") }
        precondition(code == "offline" && woken == 1 && Fake.asked == 1)
        print("PASS: Moca is turned on once when needed")
    }
}
SWIFT
swiftc -parse-as-library -swift-version 5 -default-isolation MainActor -target arm64-apple-macosx12.0 -module-cache-path "$temp/mc" $M/{Camelot,DJLiveSet,DJSetSchedule,DJTimedSet,DJAnalysisQueue,DJSetAgent,DJTags,DJTrackSignals,DJSound,DJRekordboxLibrary,DJCueCode}.swift "$temp/Fixture.swift" -o "$temp/fixture"
"$temp/fixture"
