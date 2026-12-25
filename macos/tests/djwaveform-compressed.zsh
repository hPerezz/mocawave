#!/bin/zsh
set -euo pipefail

repo=${0:A:h:h:h}
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT

# Encode the same synthetic six-second signal to both supported formats.
signal='aevalsrc=if(between(t\,2\,4)\,0\,0.5*sin(2*PI*440*t)):s=44100:d=6'
ffmpeg -hide_banner -loglevel error -f lavfi -i "$signal" -c:a libmp3lame -q:a 4 "$temp/break.mp3"
ffmpeg -hide_banner -loglevel error -f lavfi -i "$signal" -c:a aac -b:a 96k "$temp/break.m4a"

cat > "$temp/CompressedFixture.swift" <<'SWIFT'
import Foundation

@main
struct CompressedFixture {
    static func main() {
        for path in CommandLine.arguments.dropFirst() {
            guard let levels = DJWaveformReader.read(URL(fileURLWithPath: path)) else {
                fatalError("Cannot decode synthetic audio: \(path)")
            }
            precondition(levels.count == 96 && levels.allSatisfy { (0...1).contains($0) })
            precondition(levels[5..<28].allSatisfy { $0 > 0.7 })
            precondition(levels[35..<61].allSatisfy { $0 < 0.01 })
            precondition(levels[68..<92].allSatisfy { $0 > 0.7 })
            print("DJ compressed waveform fixture passed: \(path)")
        }
    }
}
SWIFT
swiftc -module-cache-path "$temp/modules" -swift-version 6 -default-isolation MainActor \
    "$repo/macos/Mocawave/DJWaveformReader.swift" "$temp/CompressedFixture.swift" -o "$temp/fixture"
"$temp/fixture" "$temp/break.mp3" "$temp/break.m4a"
