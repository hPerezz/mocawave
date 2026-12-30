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
    var isWorking = false
}

enum FeatureFlags { static let tabs = false }
enum DJSettings { enum Page { case general } }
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
    ' "$repo/macos/Mocawave/Tabs.swift"
    cat <<'SWIFT'
@main
struct NavigationSmoke {
    @MainActor
    static func main() {
        oneSongAtATime()
        handsOver()
        let store = TabStore(usesTabs: true)
        let firstURL = URL(fileURLWithPath: "/fixture/first.wav")
        let secondURL = URL(fileURLWithPath: "/fixture/second.wav")
        let first = store.open(firstURL, autoplay: false)
        let second = store.open(secondURL)
        // The app opens on the library; a song opened from the Finder goes to the player.
        precondition(TabStore().showingDJBrowser && store.showingDJBrowser)
        store.open(urls: [secondURL])
        precondition(!store.showingDJBrowser && store.selected === second)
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

        print("PASS: one song at a time without tabs")
        print("PASS: browse toggles, selected tab identity, playback continuity, reopening loaded tracks")

        /// Auto Mix puts the next track in the player while the one before plays out.
        @MainActor
        func handsOver() {
            let store = TabStore(usesTabs: false)
            let first = store.open(URL(fileURLWithPath: "/fixture/one.wav")), next = PlayerTab()
            next.viewModel.open(url: URL(fileURLWithPath: "/fixture/two.wav"), autoplay: true)
            precondition(store.handOver(to: next) === first)
            precondition(store.selected === next && store.tabs.count == 1 && first.viewModel.isPlaying && next.viewModel.isPlaying)
            store.keep(first)
            precondition(store.tabs.count == 2 && store.selected === next)
        }

        /// Listening through a library never piles songs up, and never throws running work away.
        @MainActor
        func oneSongAtATime() {
            let store = TabStore()
            let songs = (1...4).map { URL(fileURLWithPath: "/fixture/\($0).wav") }
            let player = store.selected
            var changes = 0
            let watching = store.objectWillChange.sink { changes += 1 }
            defer { watching.cancel() }
            for song in songs {
                changes = 0
                defer { precondition(changes > 0) }
                precondition(store.open(song) === player)
                precondition(store.tabs.count == 1 && player.viewModel.loadedURL == song && player.viewModel.isPlaying)
            }
            player.isWorking = true
            let other = store.open(songs[0])
            precondition(other !== player && store.selected === other && store.tabs.count == 2)
            precondition(!player.viewModel.isPlaying && player.viewModel.loadedURL == songs[3])
            precondition(store.open(songs[1]) === other && store.tabs.count == 2)
            player.isWorking = false
            precondition(store.open(songs[2]) === other && store.tabs.count == 1)
            store.open(urls: Array(songs[0...1]))
            precondition(store.incoming == Array(songs[0...1]) && store.showingDJBrowser)
            precondition(store.tabs.count == 1 && other.viewModel.loadedURL == songs[2])
        }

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
