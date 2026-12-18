import ImageIO
import SwiftUI

// Screenshot edits always create a new file. Keying by URL also makes undo
// reuse the original thumbnail without re-decoding the full screenshot.
actor ThumbnailLoader {
    static let shared = ThumbnailLoader()
    private let cache = NSCache<NSString, CGImage>()

    init() {
        cache.totalCostLimit = 32 * 1024 * 1024
        cache.countLimit = 128
    }

    func image(at url: URL, pixels: Int) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        let key = "\(pixels):\(url.absoluteString)" as NSString
        if let image = cache.object(forKey: key) { return image }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        cache.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
        return image
    }
}

struct CardThumbnail: View {
    let url: URL
    let maxHeight: CGFloat
    let maxWidth: CGFloat
    @Environment(\.displayScale) private var scale
    @State private var image: CGImage?
    @State private var visible = false

    // Reserve the final aspect ratio before decoding to keep scroll anchors stable.
    private static let ratios: NSCache<NSURL, NSNumber> = {
        let cache = NSCache<NSURL, NSNumber>()
        cache.countLimit = 1024
        return cache
    }()

    private var ratio: CGFloat? {
        if let value = Self.ratios.object(forKey: url as NSURL) { return value.doubleValue }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = info[kCGImagePropertyPixelWidth] as? CGFloat,
              let h = info[kCGImagePropertyPixelHeight] as? CGFloat, w > 0, h > 0 else { return nil }
        Self.ratios.setObject(NSNumber(value: w / h), forKey: url as NSURL)
        return w / h
    }

    var body: some View {
        if let ratio {
            let width = min(maxWidth, maxHeight * ratio)
            let pixels = Int(ceil(max(width, width / ratio) * scale))
            let placeholder = Color.secondary.opacity(0.06)
                .aspectRatio(ratio, contentMode: .fit)
                .frame(maxWidth: width, maxHeight: maxHeight, alignment: .leading)
                .overlay(alignment: .leading) {
                    if let image {
                        Image(decorative: image, scale: scale).resizable().scaledToFit()
                    }
                }
            if #available(macOS 15, *) {
                placeholder.onScrollVisibilityChange(threshold: 0.01) { visible = $0 }
                    .task(id: visible ? pixels : 0) {
                        if visible { await load(pixels) } else { image = nil }
                    }
            } else {
                placeholder.task(id: pixels) { await load(pixels) }
            }
        }
    }

    private func load(_ pixels: Int) async {
        let result = await ThumbnailLoader.shared.image(at: url, pixels: pixels)
        if !Task.isCancelled { image = result }
    }
}
