import AVFoundation
import ImageIO
import SwiftUI

nonisolated enum DJAlbumArtworkReader {
    static let pixelLimit = 160

    static func read(_ url: URL) async -> CGImage? {
        guard url.isFileURL, !Task.isCancelled else { return nil }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        let keys: Set<URLResourceKey> = [
            .isRegularFileKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey
        ]
        guard let properties = try? url.resourceValues(forKeys: keys),
              properties.isRegularFile == true else { return nil }
        if properties.isUbiquitousItem == true,
           properties.ubiquitousItemDownloadingStatus != .current,
           properties.ubiquitousItemDownloadingStatus != .downloaded {
            return nil
        }

        let asset = AVURLAsset(url: url)
        guard let metadata = try? await asset.load(.commonMetadata) else { return nil }
        for item in AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: .commonIdentifierArtwork) {
            guard !Task.isCancelled else { return nil }
            guard let data = try? await item.load(.dataValue),
                  data.count <= 16 * 1024 * 1024,
                  !Task.isCancelled,
                  let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: pixelLimit,
                    kCGImageSourceShouldCacheImmediately: true
                  ] as CFDictionary) else { continue }
            return thumbnail
        }
        return nil
    }
}

@MainActor
private final class DJAlbumArtworkCache {
    static let shared = DJAlbumArtworkCache()
    private final class Entry {
        nonisolated deinit {}
        let image: CGImage?
        init(_ image: CGImage?) { self.image = image }
    }

    private let cache = NSCache<NSURL, Entry>()

    private init() {
        cache.countLimit = 256
        cache.totalCostLimit = 12 * 1024 * 1024
    }

    func image(for url: URL) async -> CGImage? {
        if let cached = cache.object(forKey: url as NSURL) { return cached.image }
        let work = Task.detached(priority: .utility) { await DJAlbumArtworkReader.read(url) }
        let image = await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
        guard !Task.isCancelled else { return nil }
        let cost = image.map { $0.bytesPerRow * $0.height } ?? 1
        cache.setObject(Entry(image), forKey: url as NSURL, cost: cost)
        return image
    }
}

struct DJAlbumCover: View {
    let url: URL
    let size: CGFloat
    @State private var artwork: CGImage?
    @State private var artworkURL: URL?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.14)
                .fill(Color.secondary.opacity(0.14))
            if let artwork, artworkURL == url {
                Image(decorative: artwork, scale: 1)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "opticaldisc")
                    .font(.system(size: size * 0.49, weight: .regular))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.14))
        .accessibilityHidden(true)
        .task(id: url) {
            let requestedURL = url
            let result = await DJAlbumArtworkCache.shared.image(for: requestedURL)
            guard !Task.isCancelled else { return }
            artwork = result
            artworkURL = requestedURL
        }
    }
}
