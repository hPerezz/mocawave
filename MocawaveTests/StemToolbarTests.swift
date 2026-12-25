#if MOCA_LIVE_DEV
import AppKit
import SwiftUI
import XCTest
@testable import Mocawave

final class StemToolbarTests: XCTestCase {
    @MainActor
    func testToolbarLayoutActiveAt900() throws {
        try screenshot(width: 900, name: "active-900", active: true, dirty: false)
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

    func testSectionLoopUsesCurrentMarker() {
        let markers = [10.0, 25, 65]
        XCTAssertNil(StemTimelineLoop.section(at: 5, markers: markers, duration: 90))
        XCTAssertEqual(StemTimelineLoop.section(at: 35, markers: markers, duration: 90), 25..<65)
        XCTAssertEqual(StemTimelineLoop.section(at: 65, markers: markers, duration: 90), 65..<90)
        XCTAssertNil(StemTimelineLoop.section(at: 89.95, markers: [89.9], duration: 90))
        XCTAssertNil(StemTimelineLoop.section(at: 35, markers: [], duration: 90))
    }

    @MainActor
    private func screenshot(width: CGFloat, name: String, active: Bool, dirty: Bool, longSelection: Bool = false) throws {
        let noAction: () -> Void = { XCTFail("Unexpected toolbar action") }
        let duration = 180.0
        let lanes = StemKind.allCases.enumerated().map { index, kind in
            let peaks = (0..<480).map { point -> Float in
                let phase = Double(point) * (0.13 + Double(index) * 0.07)
                let envelope = 0.4 + 0.35 * abs(sin(Double(point) * 0.025 + Double(index)))
                return Float(envelope * (0.15 + 0.8 * abs(sin(phase))))
            }
            return StemLane(kind: kind, peaks: peaks, rmsDb: -20)
        }
        let viewport = StemViewport(scale: active ? 1.5 : 1, start: active ? 0.12 : 0)
        let selection: Range<Double>? = active ? (0.2..<(0.2 + (longSelection ? 123.4 : 46.8) / duration)) : nil
        let columns = StemLaneColumns(leading: StemLaneMetrics.headerWidth, trailing: 0)
        let sections = [WaveformSection(start: 0, color: CueKind.intro.color, label: CueKind.intro.letter),
                        WaveformSection(start: 0.2, color: CueKind.build.color, label: CueKind.build.letter),
                        WaveformSection(start: 0.46, color: CueKind.drop.color, label: CueKind.drop.letter),
                        WaveformSection(start: 0.72, color: CueKind.breakdown.color, label: CueKind.breakdown.letter)]
        let panelHeight = StemLanesView.panelHeight(state: .ready, lanes: lanes, hasGrid: true)
        let view = DrawerPanel(drawer: .stems, height: panelHeight, inline: false, onClose: noAction) { compact in
            StemsHeaderAccessory(state: .ready, modelName: "BS-Roformer", isMixDirty: dirty,
                                 audition: nil, proposalAudition: longSelection ? true : nil, trailingWidth: 0, onCancel: noAction, onReset: noAction)
            Spacer(minLength: 0)
            StemTimelineTools(peakEnabled: active, loopActive: active, loopEnabled: active,
                              onPeak: noAction, onLoop: noAction, midi: {
                                  Menu { Button("Open MIDI", action: noAction) } label: {
                                      Image(systemName: "ellipsis")
                                          .foregroundColor(.secondary)
                                          .frame(minWidth: 20, minHeight: 22)
                                  }
                                  .menuStyle(.borderlessButton)
                                  .menuIndicator(.hidden)
                                  .fixedSize()
                                  .accessibilityLabel("Stem timeline actions")
                              })
        } content: {
            StemLanesView(state: .ready, lanes: lanes, progress: 0.35, hasTrack: true, columns: columns,
                          sections: sections, grid: BeatGrid(bpm: 120, downbeat: 0), duration: duration,
                          viewport: viewport, selection: selection, activeLoop: selection)
                .overlay(alignment: .bottomTrailing) {
                    StemGridZoom(viewport: .constant(viewport), center: 0.4)
                        .padding(6)
                }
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
        XCTAssertGreaterThanOrEqual(host.bounds.height, panelHeight)
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("moca59-toolbar-" + name + ".png")
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
        print("TOOLBAR-SHOT", url.path)
    }
}
#endif
