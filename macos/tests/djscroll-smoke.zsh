#!/bin/zsh
# A list comes back where it was after the library is taken down and built again, and every list keeps its own place.
set -euo pipefail
repo=${0:A:h:h:h}; temp=$(mktemp -d); trap 'rm -rf "$temp"' EXIT
cat > "$temp/Fixture.swift" <<'SWIFT'
import AppKit
import SwiftUI

final class Model: ObservableObject { @Published var browsing = true; @Published var list = "a"; @Published var rows = 300; let places = DJScrollPlaces() }

struct Screen: View {
    @ObservedObject var model: Model
    var body: some View {
        if model.browsing {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(0..<model.rows, id: \.self) { row in
                        // Headers of another height, as in a set.
                        Text("\(model.list) \(row)").frame(maxWidth: .infinity).frame(height: row % 9 == 0 ? 62 : 40)
                    }
                }
                .background(DJScrollKeeper(places: model.places, key: model.list))
            }
        } else { Color.clear }
    }
}

@main struct Fixture {
    static func wait(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
    static func clip(_ view: NSView) -> NSClipView? { (view as? NSScrollView)?.contentView ?? view.subviews.lazy.compactMap(clip).first }

    static func main() {
        _ = NSApplication.shared
        let model = Model(), window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: Screen(model: model))
        window.contentView = host
        wait(0.4)
        func offset() -> CGFloat { clip(host)!.bounds.minY }
        func scroll(_ y: CGFloat) { let c = clip(host)!; c.scroll(to: NSPoint(x: 0, y: y)); c.enclosingScrollView!.reflectScrolledClipView(c); wait(0.3) }
        func near(_ y: CGFloat, _ what: String) { precondition(abs(offset() - y) < 2, "\(what): \(offset()) instead of \(y)") }

        near(0, "opens at the top")
        for y: CGFloat in [1500, 7300, 240] {
            scroll(y); near(y, "scrolls")
            model.browsing = false; wait(0.2); precondition(clip(host) == nil)
            // The window is smaller in Analyze, and grows once the library is back.
            window.setContentSize(NSSize(width: 500, height: 188)); wait(0.1)
            model.browsing = true; wait(0.02)
            window.setContentSize(NSSize(width: 500, height: 600)); wait(0.8)
            near(y, "comes back")
        }
        // Another list starts at its top; the first one is still where it was.
        model.list = "b"; wait(0.4); near(0, "another list"); scroll(900)
        model.list = "a"; wait(0.6); near(240, "the first again")
        model.list = "b"; wait(0.6); near(900, "the second again")
        // Shorter now: as far down as it goes, without getting stuck.
        model.browsing = false; wait(0.2); model.rows = 20; model.browsing = true; wait(2.6)
        let end = clip(host)!.documentView!.frame.height - clip(host)!.bounds.height
        near(end, "shorter list"); scroll(50); near(50, "scrolls after")
        print("PASS: lists come back where they were")
    }
}
SWIFT
swiftc -parse-as-library -swift-version 5 -default-isolation MainActor -target arm64-apple-macosx12.0 -module-cache-path "$temp/mc" "$repo/macos/Mocawave/DJScrollKeeper.swift" "$temp/Fixture.swift" -o "$temp/fixture"
"$temp/fixture"
