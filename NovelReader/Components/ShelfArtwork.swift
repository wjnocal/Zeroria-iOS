import SwiftUI
import ImageIO

/// Decode the first frame at shelf resolution, keeping the file used for
/// exports, editing and sync untouched. Scroll work is serialized off the UI
/// thread so a rapid flick doesn't decode a screenful of large pages at once.
actor ShelfThumbnails {
    static let shared = ShelfThumbnails()
    private final class Thumbnail {
        let image: CGImage
        let pixels: Int
        init(_ image: CGImage, pixels: Int) {
            self.image = image
            self.pixels = pixels
        }
    }
    private let images = NSCache<NSData, Thumbnail>()

    init() {
        images.countLimit = 48
        images.totalCostLimit = 24 * 1024 * 1024
    }

    func image(for bytes: Data, pixels: Int) -> CGImage? {
        guard pixels > 0, !Task.isCancelled else { return nil }
        let limit = min(1024, pixels)
        // A replacement cover keeps the book ID. Only identical bytes can
        // reuse an entry. Charge the retained key against the cache budget.
        let key = bytes as NSData
        if let stored = images.object(forKey: key), stored.pixels >= limit { return stored.image }
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: limit,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              !Task.isCancelled else { return nil }
        let cost = image.bytesPerRow * image.height + bytes.count
        if cost <= images.totalCostLimit {
            images.setObject(Thumbnail(image, pixels: limit), forKey: key, cost: cost)
        }
        return image
    }
}

struct ShelfArtwork<Jacket: View>: View {
    private struct Request: Equatable {
        let bytes: Data
        let pixels: Int
    }
    @Environment(\.displayScale) private var scale
    let bytes: Data
    let size: CGSize
    @ViewBuilder var jacket: () -> Jacket
    @State private var ready: (bytes: Data, image: CGImage)?

    var body: some View {
        let edge = max(size.width, size.height) * scale
        // Keep the previous size while resizing the same cover. Avoid enqueuing
        // a new decode for every intermediate point in a window resize.
        let request = Request(bytes: bytes, pixels: edge <= 256 ? 256 : edge <= 512 ? 512 : edge <= 768 ? 768 : 1024)
        ZStack {
            if let ready, ready.bytes == bytes {
                Image(decorative: ready.image, scale: scale).resizable().scaledToFill()
            } else {
                jacket()
            }
        }
        .task(id: request) {
            if ready?.bytes != bytes { ready = nil }
            guard let image = await ShelfThumbnails.shared.image(for: request.bytes, pixels: request.pixels),
                  !Task.isCancelled else { return }
            ready = (request.bytes, image)
        }
        .onDisappear { ready = nil }
    }
}
