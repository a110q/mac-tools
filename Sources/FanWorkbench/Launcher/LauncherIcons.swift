import AppKit
import Combine

@MainActor
final class LauncherThumbnail: ObservableObject {
    @Published var image: CGImage?
}

@MainActor
final class LauncherIcons {
    private let cache = NSCache<NSURL, LauncherThumbnail>()
    private let reader: IconReader

    init(reader: IconReader = IconReader()) {
        self.reader = reader
        // Both grid sizes fit in a 160px Retina thumbnail. At most ~12 MiB of pixel data.
        cache.countLimit = 120
        cache.totalCostLimit = 12 * 1024 * 1024
    }

    func thumbnail(for url: URL) -> LauncherThumbnail {
        if let existing = cache.object(forKey: url as NSURL) { return existing }
        let thumbnail = LauncherThumbnail()
        cache.setObject(thumbnail, forKey: url as NSURL, cost: 160 * 160 * 4)
        return thumbnail
    }

    // A single view task loads the current page first, then its two neighbours.
    func prepare(_ urls: [URL]) async {
        for url in urls {
            guard !Task.isCancelled else { return }
            let target = thumbnail(for: url)
            if target.image == nil { target.image = await reader.read(url) }
        }
    }
}

actor IconReader {
    private(set) var reads = 0

    func read(_ url: URL) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        reads += 1
        return autoreleasepool {
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            var rect = CGRect(x: 0, y: 0, width: 160, height: 160)
            guard let image = icon.cgImage(forProposedRect: &rect, context: nil, hints: nil),
                  let context = CGContext(data: nil, width: 160, height: 160, bitsPerComponent: 8,
                                          bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: 160, height: 160))
            return context.makeImage()
        }
    }
}
