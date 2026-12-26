import AppKit
import SwiftUI

/// Small waves already drawn. A list redraws its rows many times while it scrolls, and showing a picture costs a
/// fraction of drawing three hundred bars again. Only in memory: what is kept on disk and in the cloud is the numbers,
/// which are lighter than a picture and serve any size, colour and theme.
@MainActor enum DJWavePicture {
    private struct Key: Hashable { let bars: DJWaveformBars; let look: WaveLook; let dark: Bool; let width: Int; let height: Int }
    private static var drawn: [Key: CGImage] = [:]
    /// About 20 KB each.
    private static let most = 600

    static func of(_ bars: DJWaveformBars, look: WaveLook, dark: Bool, size: CGSize, scale: CGFloat) -> CGImage? {
        let look = bars.hasBands ? look : .plain
        let key = Key(bars: bars, look: look, dark: dark, width: Int((size.width * scale).rounded()), height: Int((size.height * scale).rounded()))
        if let ready = drawn[key] { return ready }
        guard key.width > 0, key.height > 0,
              let context = CGContext(data: nil, width: key.width, height: key.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        draw(bars, look: look, dark: dark, in: context, CGSize(width: key.width, height: key.height), scale: scale)
        guard let image = context.makeImage() else { return nil }
        if drawn.count >= most { drawn.removeAll() }
        drawn[key] = image
        return image
    }

    private static func draw(_ bars: DJWaveformBars, look: WaveLook, dark: Bool, in context: CGContext, _ size: CGSize, scale: CGFloat) {
        let step = size.width / CGFloat(DJWaveformReader.binCount)
        func bar(_ index: Int, _ level: CGFloat) -> CGRect {
            let height = max(scale, level * size.height)
            return CGRect(x: CGFloat(index) * step, y: (size.height - height) / 2, width: step * 0.74, height: height)
        }
        func fill(_ color: Color) {
            NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
                context.setFillColor((NSColor(color).usingColorSpace(.sRGB) ?? .gray).cgColor)
            }
        }
        let low = bars.low ?? [], mid = bars.mid ?? [], high = bars.high ?? []
        switch look {
        case .plain:
            context.setFillColor(CGColor(gray: dark ? 1 : 0, alpha: 1))
            context.fill(bars.levels.enumerated().map { bar($0.offset, CGFloat($0.element)) })
        case .rgb:
            for (index, level) in bars.levels.enumerated() {
                let r = CGFloat(low[index]), g = CGFloat(mid[index]), b = CGFloat(high[index]), top = max(1, r, g, b)
                context.setFillColor(CGColor(srgbRed: r / top, green: g / top * 0.7, blue: b / top, alpha: 1))
                context.fill(bar(index, CGFloat(level)))
            }
        case .bands:
            for (levels, share, color) in [(low, CGFloat(1), MocaTheme.Band.low), (mid, 0.72, MocaTheme.Band.mid), (high, 0.38, MocaTheme.Band.high)] {
                fill(color)
                context.fill(levels.enumerated().map { bar($0.offset, CGFloat($0.element) / 255 * share) })
            }
        }
    }
}

// Each on-screen thumbnail holds a demand reference independently of its row.
struct DJWaveformThumbnail: View {
    @ObservedObject var queue: DJWaveformQueue
    let url: URL
    var progress: Double? = nil
    var playhead: Color = .primary.opacity(0.9)

    var body: some View {
        DJWaveDrawing(bars: queue.results[url], progress: progress, playhead: playhead)
            .onAppear { queue.request(url) }
            .onDisappear { queue.release(url) }
    }
}

/// The small wave, wherever its numbers come from. A thin line until they are there.
struct DJWaveDrawing: View {
    let bars: DJWaveformBars?
    var progress: Double? = nil
    var playhead: Color = .primary.opacity(0.9)
    @AppStorage(WaveLook.key) private var look = WaveLook.bands
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale

    var body: some View {
        let position = progress.flatMap { $0.isFinite ? min(max($0, 0), 1) : nil }
        // One colour gets stronger as it plays; colours fade, as in the player.
        let plain = look == .plain || bars?.hasBands != true
        GeometryReader { proxy in
            let size = proxy.size, played = position.map { CGFloat($0) * size.width } ?? 0
            if let bars, let picture = DJWavePicture.of(bars, look: look, dark: scheme == .dark, size: size, scale: max(scale, 1)) {
                let wave = Image(decorative: picture, scale: 1).resizable().frame(width: size.width, height: size.height)
                ZStack(alignment: .leading) {
                    if position == nil { wave.opacity(plain ? 0.36 : 1) } else {
                        wave.opacity(plain ? 0.85 : 0.42).mask(alignment: .leading) { Rectangle().frame(width: played) }
                        wave.opacity(plain ? 0.36 : 1).mask(alignment: .trailing) { Rectangle().frame(width: max(0, size.width - played)) }
                    }
                }
            } else {
                Color.primary.opacity(0.12).frame(height: 1).frame(maxHeight: .infinity)
            }
            if position != nil {
                playhead.frame(width: 1, height: size.height).offset(x: min(max(played, 0.5), max(size.width - 0.5, 0.5)) - 0.5)
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}
