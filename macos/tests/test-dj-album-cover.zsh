#!/bin/zsh
set -euo pipefail
repo="${0:A:h:h:h}"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

ffmpeg -nostdin -v error -f lavfi -i 'color=c=teal:s=640x480' -frames:v 1 -threads 1 "$tmp/cover.jpg"
ffmpeg -nostdin -v error -f lavfi -i 'sine=frequency=440:duration=0.5' -c:a libmp3lame "$tmp/plain.mp3"
ffmpeg -nostdin -v error -i "$tmp/plain.mp3" -i "$tmp/cover.jpg" -map 0:a -map 1:v -c copy -disposition:v attached_pic "$tmp/covered.mp3"

cat > "$tmp/main.swift" <<'SWIFT'
import Foundation
import ImageIO

@main struct AlbumArtworkTests {
    static func main() async {
        let covered = URL(fileURLWithPath: CommandLine.arguments[1])
        let plain = URL(fileURLWithPath: CommandLine.arguments[2])
        guard let artwork = await DJAlbumArtworkReader.read(covered) else {
            fatalError("Embedded artwork was not extracted")
        }
        precondition(artwork.width == 160 && artwork.height == 120)
        let missing = await DJAlbumArtworkReader.read(plain)
        precondition(missing == nil)
        print("DJ album artwork tests passed")
    }
}
SWIFT

swiftc -module-cache-path "$tmp/module-cache" -parse-as-library -swift-version 6 \
    -target "$(uname -m)-apple-macosx12.0" \
    "$repo/macos/Mocawave/DJAlbumCover.swift" "$tmp/main.swift" -o "$tmp/test-artwork"
"$tmp/test-artwork" "$tmp/covered.mp3" "$tmp/plain.mp3"
