#!/bin/zsh
# Exercise the production event predicate without starting AppKit or opening a window.
set -eu
cd "${0:A:h}/../.."
fixture=$(mktemp /tmp/moca-space.XXXXXX)
trap 'rm -f "$fixture"' EXIT
cat > "$fixture" <<'SWIFT'
struct Flags: OptionSet {
    let rawValue: Int
    static let deviceIndependentFlagsMask = Flags(rawValue: 0xff)
    static let shift = Flags(rawValue: 1)
    static let capsLock = Flags(rawValue: 2)
    static let command = Flags(rawValue: 4)
    static let function = Flags(rawValue: 8)
    static let numericPad = Flags(rawValue: 16)
}
class NSWindow {
    var isKeyWindow = true
    var attachedSheet: NSWindow?
    var firstResponder: Any?
}
class NSPanel: NSWindow {}
class NSTextView {}
class NSTextField {}
struct NSEvent {
    typealias ModifierFlags = Flags
    var keyCode: Int = 49
    var modifierFlags: Flags = []
    var window: NSWindow?
    var charactersIgnoringModifiers: String?
}
class Application { var modalWindow: NSWindow? }
let NSApp = Application()
SWIFT
sed -n '/^@MainActor$/N; /^@MainActor\nenum PlaybackSpaceShortcut {$/,/^}$/p' macos/Mocawave/ContentView.swift >> "$fixture"
cat >> "$fixture" <<'SWIFT'
@MainActor func check() {
    let window = NSWindow()
    func accepts(_ event: NSEvent) -> Bool {
        PlaybackSpaceShortcut.accepts(event, in: window)
    }
    assert(accepts(NSEvent(window: window)))
    func edits(_ event: NSEvent) -> PlaybackSpaceShortcut.Edit? { PlaybackSpaceShortcut.edits(event, in: window) }
    assert(edits(NSEvent(keyCode: 51, window: window)) == .delete && edits(NSEvent(keyCode: 117, modifierFlags: [.function], window: window)) == .delete)
    assert(edits(NSEvent(keyCode: 6, modifierFlags: [.command], window: window, charactersIgnoringModifiers: "z")) == .undo)
    assert(edits(NSEvent(keyCode: 51, modifierFlags: [.command], window: window)) == nil && edits(NSEvent(window: window)) == nil)
    window.firstResponder = NSTextView()
    assert(edits(NSEvent(keyCode: 51, window: window)) == nil)
    window.firstResponder = nil
    assert(accepts(NSEvent(modifierFlags: [.capsLock], window: window)))
    assert(!accepts(NSEvent(keyCode: 123, window: window)))
    assert(!accepts(NSEvent(modifierFlags: [.shift], window: window)))
    assert(!accepts(NSEvent(window: NSWindow())))
    window.isKeyWindow = false
    assert(!accepts(NSEvent(window: window)))
    window.isKeyWindow = true
    window.firstResponder = NSTextView()
    assert(!accepts(NSEvent(window: window)))
    window.firstResponder = NSTextField()
    assert(!accepts(NSEvent(window: window)))
    window.firstResponder = nil
    window.attachedSheet = NSWindow()
    assert(!accepts(NSEvent(window: window)))
    window.attachedSheet = nil
    NSApp.modalWindow = NSWindow()
    assert(!accepts(NSEvent(window: window)))
    NSApp.modalWindow = nil
    let panel = NSPanel()
    assert(!PlaybackSpaceShortcut.accepts(NSEvent(window: panel), in: panel))
    assert(accepts(NSEvent(window: window)))
    print("Playback Space shortcut predicate passed")
}
await check()
SWIFT
swift -swift-version 5 - < "$fixture"
