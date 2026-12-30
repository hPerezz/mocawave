#!/bin/zsh
# The mascot must stay where it is while a waiting bar moves, even when the window changes size in the same update.
# Draws the app's own mascot and bars in a small window and looks at where the mascot really is.
set -euo pipefail
cd "${0:A:h:h:h}"; work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
if grep -rn 'repeatForever' macos/Mocawave --include='*.swift'; then echo "Unexpected repeatForever: use MocaSweep"; exit 1; fi
python3 - "$work/main.swift" <<'P'
import sys
def part(file, start):
    text = open(file).read(); i = k = text.index(start); depth = 0
    while True:
        depth += (text[k] == '{') - (text[k] == '}'); k += 1
        if text[k - 1] == '}' and depth == 0: return text[i:k]
stems = 'macos/Mocawave/StemLanesView.swift'
open(sys.argv[1], 'w').write('''import AppKit
import SwiftUI
extension Color { static let ink = Color.white }
enum MocaTheme { enum Cue { static let drop = Color.red } }
enum MocaMotion { static let reduceMotion = false }
enum StemKind { case vocals; var symbol: String { "mic" }; var color: Color { .blue }; var title: String { "VOCALS" } }
struct StemLaneColumns { let leading: CGFloat = 80, trailing: CGFloat = 80 }
''' + '\n'.join([part('macos/Mocawave/ContentView.swift', 'struct VolumeFaceView: View')] + [part(stems, 'struct ' + n) for n in ('MocaSweep', 'StemProgressBar', 'StemSkeletonRow')]) + r'''
final class Model: ObservableObject { @Published var working = false }
struct Stage: View {
    @ObservedObject var model: Model
    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { box in
                HStack { Spacer(); VolumeFaceView(expression: 0.3, isDisabled: false, isSleeping: false, isAngry: false).frame(width: 77, height: 58) }
                    .frame(width: box.size.width, height: 78)
            }.frame(height: 78)
            if model.working { StemProgressBar(progress: nil).frame(height: 4); StemSkeletonRow(kind: .vocals, index: 0, progress: nil, height: 30, columns: .init()) }
            Spacer(minLength: 0)
        }
        .background(Color.black)
        .onChange(of: model.working) { _ in window.setFrame(NSRect(x: -9000, y: 100, width: 900, height: 420), display: true) }
    }
}
NSApplication.shared.setActivationPolicy(.accessory)
let model = Model()
// Outside every screen: nobody working on this Mac should see it.
let window = NSWindow(contentRect: NSRect(x: -9000, y: 200, width: 600, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
window.contentView = NSHostingView(rootView: Stage(model: model)); window.orderFrontRegardless()
func place() -> String? {
    guard let image = CGWindowListCreateImage(.null, .optionIncludingWindow, CGWindowID(window.windowNumber), [.boundsIgnoreFraming, .nominalResolution]) else { return nil }
    let map = NSBitmapImageRep(cgImage: image); var top = Int.max, left = Int.max
    for y in stride(from: 0, to: map.pixelsHigh, by: 2) { for x in stride(from: map.pixelsWide / 2, to: map.pixelsWide - 2, by: 2) {
        if let c = map.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), c.redComponent > 0.55, c.greenComponent > 0.55 { top = min(top, y); left = min(left, x) } } }
    return top == .max ? nil : "\(left),\(top)"
}
var places: [String] = [], ticks = 0
DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { model.working = true }
Timer.scheduledTimer(withTimeInterval: 0.17, repeats: true) { _ in
    ticks += 1
    if ticks > 9 { places += [place()].compactMap { $0 } }
    if ticks > 28 {
        guard places.count > 10 else { print("Unexpected: the mascot was not seen"); exit(1) }
        guard Set(places).count == 1 else { print("Unexpected: the mascot moved", places); exit(1) }
        print("The mascot stays at", places[0]); exit(0)
    }
}
NSApplication.shared.run()
''')
P
swiftc -suppress-warnings -swift-version 5 -default-isolation MainActor -target arm64-apple-macosx12.0 -module-cache-path "$work/cache" "$work/main.swift" -o "$work/still"
"$work/still"
