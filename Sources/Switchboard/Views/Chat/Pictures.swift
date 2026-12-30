import AppKit
import ImageIO

/// The server's pictures, decoded from the download cache: a tile at the size it needs, the viewer
/// at the picture's own. Both share one download.
enum Pictures {
    /// Refused above this, decoded (a small file can unpack to gigabytes).
    static let most = 512 << 20
    /// A tile's shorter side at most, in pixels (240 pt on a Retina screen).
    static let tileSide = 480

    struct Failure: LocalizedError { var errorDescription: String? { "This picture couldn't be loaded" } }

    private static let tiles: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.totalCostLimit = 128 << 20
        return c
    }()

    /// The tile's decode, when it was made a while ago (the viewer shows it until its own is ready).
    static func madeTile(_ sha: String) -> NSImage? { tiles.object(forKey: sha as NSString) }

    static func tile(_ sha: String, client: APIClient, cache: BlobCache = .shared, downloads: BlobDownloads = .shared) async throws -> NSImage {
        if let i = madeTile(sha) { return i }
        let cg = try await decoded(sha, client: client, cache: cache, downloads: downloads) { decode($0, side: tileSide) }
        let i = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        tiles.setObject(i, forKey: sha as NSString, cost: cg.bytesPerRow * cg.height)
        return i
    }

    static func full(_ sha: String, client: APIClient, cache: BlobCache = .shared, downloads: BlobDownloads = .shared) async throws -> CGImage {
        try await decoded(sha, client: client, cache: cache, downloads: downloads) { decode($0) }
    }

    /// A video's poster, decoded strictly (Media.strictImage).
    static func poster(_ sha: String, client: APIClient, cache: BlobCache = .shared) async -> NSImage? {
        try? await decoded(sha, name: BlobCache.poster, client: client, cache: cache, downloads: .shared) { url in
            (try? Data(contentsOf: url)).flatMap(Media.strictImage)
        }
    }

    /// Downloads (or finds) the file and decodes it off the main thread. One that doesn't decode is
    /// looked at again: a copy damaged on this Mac goes and is fetched once more.
    private static func decoded<T>(_ sha: String, name: String = BlobCache.picture, client: APIClient, cache: BlobCache, downloads: BlobDownloads,
                                   _ decode: @escaping @Sendable (URL) -> T?) async throws -> sending T {
        for _ in 0..<2 {
            let file = try await BlobDownload.file(sha: sha, name: name, client: client, cache: cache, downloads: downloads)
            let (image, again) = await Task.detached(priority: .userInitiated) { () -> (Sent<T>?, Bool) in
                if let i = decode(file) { return (Sent(value: i), false) }
                return (nil, cache.dropDamaged(file))
            }.value
            if let image { return image.value }
            if !again { break }
        }
        throw Failure()
    }
    private struct Sent<T>: @unchecked Sendable { let value: T }

    static func decode(_ file: URL, side: Int? = nil) -> CGImage? {
        CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary).flatMap { decode($0, side: side) }
    }
    static func decode(_ data: Data, side: Int? = nil) -> CGImage? {
        CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary).flatMap { decode($0, side: side) }
    }

    /// The picture the right way up, at its own size, or with its shorter side at most `side`; nil when
    /// it can't be read or is too large. Its size is read from its head, before anything is unpacked.
    private static func decode(_ src: CGImageSource, side: Int?) -> CGImage? {
        guard CGImageSourceGetCount(src) > 0, let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int,
              fits(w, h, depth: p[kCGImagePropertyDepth] as? Int ?? 8) else { return nil }
        let turned = (p[kCGImagePropertyOrientation] as? Int ?? 1) != 1
        let scale = side.map { min(1, Double($0) / Double(max(1, min(w, h)))) } ?? 1
        guard scale < 1 || turned else {
            return CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        }
        return CGImageSourceCreateThumbnailAtIndex(src, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, Int((Double(max(w, h)) * scale).rounded(.up))),
        ] as CFDictionary)
    }

    /// Whether a picture may be unpacked.
    static func fits(_ w: Int, _ h: Int, depth: Int = 8) -> Bool {
        guard w > 0, h > 0 else { return false }
        let (n, over) = w.multipliedReportingOverflow(by: h)
        return !over && n <= most / (depth > 8 ? 8 : 4)
    }
}
