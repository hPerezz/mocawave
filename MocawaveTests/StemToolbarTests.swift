#if MOCA_LIVE_DEV
import AppKit
import SwiftUI
import XCTest
@testable import Mocawave

final class StemToolbarTests: XCTestCase {
    @MainActor
    func testToolbarLayoutActiveAt1020() throws {
        try screenshot(width: 1020, name: "active-1020", active: true, dirty: false)
    }

    @MainActor
    func testToolbarLayoutDirtyAt720() throws {
        try screenshot(width: 720, name: "dirty-720", active: true, dirty: true)
    }

    @MainActor
    func testToolbarLayoutIdleAt900() throws {
        try screenshot(width: 900, name: "idle-900", active: false, dirty: false)
    }

    @MainActor
    func testToolbarLayoutLongSelectionAt875() throws {
        try screenshot(width: 875, name: "long-875", active: true, dirty: true, longSelection: true)
    }

    @MainActor
    private func screenshot(width: CGFloat, name: String, active: Bool, dirty: Bool, longSelection: Bool = false) throws {
        let noAction: () -> Void = { XCTFail("Unexpected toolbar action") }
        let view = DrawerPanel(drawer: .stems, height: 64, inline: false, onClose: noAction) { compact in
            StemsHeaderAccessory(state: .ready, modelName: "BS-Roformer", isMixDirty: dirty,
                                 audition: nil, proposalAudition: longSelection ? true : nil, trailingWidth: 0, onCancel: noAction, onReset: noAction)
            Spacer(minLength: 0)
            StemTimelineTools(compact: compact, bars: longSelection ? 16 : 8, peakEnabled: true, loopActive: active,
                              loopEnabled: true, selectionLength: active ? (longSelection ? 123.4 : 46.8) : nil,
                              scale: longSelection ? 1.6 : dirty ? 2 : 1, canPanLeft: dirty, canPanRight: dirty,
                              onPeak: noAction, onLoop: noAction, onClear: noAction,
                              onPanLeft: noAction, onZoomOut: noAction, onFit: noAction,
                              onZoomIn: noAction, onPanRight: noAction,
                              midi: {
                                  Menu { Button("Open MIDI", action: noAction) } label: {
                                      StemToolMenuLabel(title: active ? "LAB 24" : "MIDI", icon: "pianokeys", color: MocaTheme.Stem.bass)
                                  }.menuStyle(.borderlessButton).fixedSize()
                              }, barsMenu: {
                                  Menu { Button(longSelection ? "16 bars" : "8 bars", action: noAction) } label: {
                                      StemToolMenuLabel(title: longSelection ? "16 bars" : "8 bars")
                                  }.menuStyle(.borderlessButton).fixedSize()
                              })
        } content: {
            Color.clear
        }
        .frame(width: width)
        .padding(8)
        .background(Color(white: 0.115))
        .environment(\.colorScheme, .dark)

        let host = NSHostingView(rootView: view)
        let bounds = NSRect(origin: .zero, size: host.fittingSize)
        let window = NSWindow(contentRect: bounds, styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.bounds.width, width + 16, accuracy: 1)
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("moca57-toolbar-" + name + ".png")
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
        print("TOOLBAR-SHOT", url.path)
    }
}
#endif
