import SwiftUI

/// The library's shape in grey, for the moment the window opens. Lines are where the real ones will be.
struct DJLibraryOutline: View {
    let sidebar: Bool
    let playing: Bool
    /// The library has filters over its table and a line under it.
    var bars = false

    var body: some View {
        HStack(spacing: 0) {
            if sidebar {
                Canvas { context, size in Self.drawSidebar(context, size) }.frame(width: 224)
                Divider()
            }
            VStack(spacing: 0) {
                Canvas { context, size in
                    Self.bar(context, x: sidebar ? 74 : 144, middle: size.height / 2, width: 120, height: 13, 0.13)
                    if !sidebar { Self.bar(context, x: size.width - 282, middle: size.height / 2, width: 264, height: 28, 0.07) }
                }
                .frame(height: 44)
                Divider()
                Canvas { context, size in if playing { Self.drawPlayer(context, size) } else { Self.bar(context, x: 18, middle: size.height / 2, width: 230, height: 9, 0.08) } }
                    .frame(height: playing ? Self.playerHeight : 42)
                Divider()
                if bars {
                    Canvas { context, size in Self.bar(context, x: size.width - 122, middle: size.height / 2, width: 104, height: 24, 0.07) }.frame(height: DJTableFilters<EmptyView>.height)
                    Divider()
                }
                Canvas { context, size in Self.drawList(context, size) }
                if bars {
                    Divider()
                    Canvas { context, size in
                        Self.bar(context, x: 18, middle: size.height / 2, width: 120, height: 9, 0.1)
                        Self.bar(context, x: size.width - 118, middle: size.height / 2, width: 100, height: 22, 0.09)
                    }
                    .frame(height: DJTableFooter<EmptyView>.height)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityHidden(true)
    }

    /// Cover, wave and margins of the player on top of the lists.
    static let playerHeight: CGFloat = 160

    private static func bar(_ context: GraphicsContext, x: CGFloat, middle: CGFloat, width: CGFloat, height: CGFloat, _ opacity: Double) {
        guard width > 0 else { return }
        context.fill(Path(roundedRect: CGRect(x: x, y: middle - height / 2, width: width, height: height), cornerRadius: min(5, height / 2)), with: .color(.ink.opacity(opacity)))
    }

    /// Uneven widths read as words, and are the same every time.
    private static func width(_ row: Int, _ from: CGFloat, _ to: CGFloat) -> CGFloat { from + (to - from) * CGFloat((row * 37 + 11) % 50) / 50 }

    private static func drawSidebar(_ context: GraphicsContext, _ size: CGSize) {
        bar(context, x: 12, middle: 52, width: size.width - 24, height: 28, 0.07)
        var y: CGFloat = 100, row = 0
        for count in [2, 3, 3, 8] {
            bar(context, x: 22, middle: y, width: 54, height: 8, 0.09)
            y += 26
            for _ in 0..<count {
                bar(context, x: 25, middle: y, width: 14, height: 14, 0.09)
                bar(context, x: 50, middle: y, width: width(row, 60, 120), height: 9, 0.11)
                y += 29
                row += 1
            }
            y += 14
        }
    }

    private static func drawPlayer(_ context: GraphicsContext, _ size: CGSize) {
        bar(context, x: 18, middle: 36, width: 46, height: 46, 0.11)
        bar(context, x: 170, middle: 27, width: 190, height: 11, 0.13)
        bar(context, x: 170, middle: 45, width: 110, height: 8, 0.08)
        bar(context, x: 18, middle: 109, width: size.width - 36, height: 56, 0.06)
    }

    private static func drawList(_ context: GraphicsContext, _ size: CGSize) {
        // The columns on the right keep their distance from the edge, as in the list.
        var y: CGFloat = 13, row = 0
        bar(context, x: 18, middle: y, width: 34, height: 7, 0.09)
        y += 29
        while y < size.height {
            bar(context, x: 18, middle: y, width: 24, height: 24, 0.1)
            bar(context, x: 51, middle: y, width: min(width(row, 90, 280), size.width - 80), height: 9, 0.12)
            if size.width > 620 {
                bar(context, x: size.width - 578, middle: y, width: width(row + 3, 50, 110), height: 8, 0.08)
                bar(context, x: size.width - 436, middle: y, width: width(row + 5, 56, 104), height: 8, 0.08)
                bar(context, x: size.width - 308, middle: y, width: 124, height: 14, 0.07)
                for (right, wide) in [(128, 26), (76, 22), (18, 18)] { bar(context, x: size.width - CGFloat(right + wide), middle: y, width: CGFloat(wide), height: 8, 0.08) }
            }
            y += 32
            row += 1
        }
    }
}
