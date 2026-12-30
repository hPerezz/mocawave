#!/bin/zsh
set -euo pipefail

repo=${0:A:h:h:h}
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT

cat > "$temp/ManifestFixture.swift" <<'SWIFT'
import Foundation

@main struct ManifestFixture {
    static func main() throws {
        let cache = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("manifest.json")

        let legacy = """
        {"version":1,"model":"demucs6s","source":{"size":42,"duration":1.5},
         "sample_rate":44100,"stems":[{"name":"vocals","file":"vocals.flac","bytes":21,"rms_db":-12}]}
        """
        let oldManifest = try StemManifest.decoder.decode(StemManifest.self, from: Data(legacy.utf8))
        precondition(oldManifest.version == 1 && oldManifest.source.sha256 == nil)
        precondition(oldManifest.stems[0].sha256 == nil)
        try StemManifest.encoder.encode(oldManifest).write(to: cache)
        let oldCache = try Data(contentsOf: cache)
        let oldJSON = try JSONSerialization.jsonObject(with: oldCache) as! [String: Any]
        let oldSource = oldJSON["source"] as! [String: Any]
        let oldStems = oldJSON["stems"] as! [[String: Any]]
        precondition(oldSource["sha256"] == nil && oldStems[0]["sha256"] == nil)
        let oldRoundTrip = try StemManifest.decoder.decode(StemManifest.self, from: oldCache)
        precondition(oldRoundTrip == oldManifest)

        let sourceHash = String(repeating: "a", count: 64)
        let vocalHash = String(repeating: "b", count: 64)
        let drumHash = String(repeating: "c", count: 64)
        let experimental = """
        {"version":2,"model":"demucs6s","source":{"size":42,"duration":1.5,"sha256":"\(sourceHash)"},
         "sample_rate":48000,"stems":[
           {"name":"vocals","file":"vocals.flac","sha256":"\(vocalHash)"},
           {"name":"drums","file":"drums.flac","sha256":"\(drumHash)"}]}
        """
        let manifest = try StemManifest.decoder.decode(StemManifest.self, from: Data(experimental.utf8))
        precondition(manifest.version == 2 && manifest.source.sha256 == sourceHash)
        precondition(manifest.stems.map(\.sha256) == [vocalHash, drumHash])
        precondition(manifest.sampleRate == 48000)
        try StemManifest.encoder.encode(manifest).write(to: cache)
        let cached = try Data(contentsOf: cache)
        let json = try JSONSerialization.jsonObject(with: cached) as! [String: Any]
        let source = json["source"] as! [String: Any]
        let stems = json["stems"] as! [[String: Any]]
        precondition(source["sha256"] as? String == sourceHash)
        precondition(stems.compactMap { $0["sha256"] as? String } == [vocalHash, drumHash])
        precondition(json["sample_rate"] as? Double == 48000)
        let roundTrip = try StemManifest.decoder.decode(StemManifest.self, from: cached)
        precondition(roundTrip == manifest)
        print("PASS: legacy manifest and experimental manifest digest cache round-trip")
    }
}
SWIFT
swiftc -target "$(uname -m)-apple-macosx12.0" -module-cache-path "$temp/modules" \
    "$repo/macos/Mocawave/AgentAPI.swift" "$temp/ManifestFixture.swift" -o "$temp/fixture"
"$temp/fixture" "$temp"
