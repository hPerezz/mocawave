#!/bin/zsh
# Exercise the production tab store without opening the app or loading audio.
set -euo pipefail

repo=${0:A:h:h:h}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/mocawave-djnavigation.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT

{
    cat <<'SWIFT'
import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers

@MainActor
final class StubPlayer {
    @Published var isPlaying = false
    var loadedURL: URL?
    var position = 0.0
    var opens = 0

    func open(url: URL, autoplay: Bool) {
        opens += 1
        loadedURL = url
        position = 0
        isPlaying = autoplay
    }

    func pause() { isPlaying = false }

    func stopAndReset() {
        pause()
        position = 0
    }
}

@MainActor
final class MediaTransport {
    static let shared = MediaTransport()
    func playbackStarted(in tab: PlayerTab) {}
    func refresh() {}
}

@MainActor
final class PlayerTab {
    let id = UUID()
    let viewModel = StubPlayer()
    var isEmpty: Bool { viewModel.loadedURL == nil }
}
SWIFT
    awk '
        /^final class TabStore: ObservableObject/ {
            if (found) exit 1
            found = 1
            extracting = 1
            print "@MainActor"
        }
        extracting {
            print
            if ($0 == "}") extracting = 0
        }
        END { if (!found || extracting) exit 1 }
    ' "$repo/Mocawave/Tabs.swift"
    cat <<'SWIFT'
@main
struct NavigationSmoke {
    @MainActor
    static func main() {
        let store = TabStore()
        let firstURL = URL(fileURLWithPath: "/fixture/first.wav")
        let secondURL = URL(fileURLWithPath: "/fixture/second.wav")
        let first = store.open(firstURL, autoplay: false)
        let second = store.open(secondURL)
        let player = second.viewModel
        player.position = 42.5

        precondition(player.isPlaying)
        precondition(store.selected === second)
        for _ in 0..<3 {
            store.showingDJBrowser.toggle()
            precondition(store.showingDJBrowser)
            assertCurrent()
            store.showingDJBrowser.toggle()
            precondition(!store.showingDJBrowser)
            assertCurrent()
        }

        store.showingDJBrowser = true
        let reopened = store.open(secondURL)
        precondition(reopened === second)
        assertCurrent()
        store.showingDJBrowser = false
        assertCurrent()

        store.showingDJBrowser = true
        let reselected = store.open(firstURL)
        precondition(reselected === first)
        precondition(store.selected === first)
        precondition(first.viewModel.opens == 1)
        precondition(!first.viewModel.isPlaying)
        precondition(player.isPlaying && player.position == 42.5)
        precondition(store.tabs.count == 2)

        print("PASS: browse toggles, selected tab identity, playback continuity, reopening loaded tracks")

        @MainActor
        func assertCurrent() {
            precondition(store.selected === second)
            precondition(store.selectedID == second.id)
            precondition(store.selected.viewModel === player)
            precondition(player.position == 42.5 && player.isPlaying)
            precondition(player.opens == 1)
            precondition(store.tabs.count == 2)
        }
    }
}
SWIFT
} > "$scratch/NavigationSmoke.swift"

swiftc -swift-version 6 -parse-as-library "$scratch/NavigationSmoke.swift" -o "$scratch/navigation-smoke"
"$scratch/navigation-smoke"
