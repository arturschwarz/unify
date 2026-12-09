import AppKit
import CryptoKit
import ImageIO

/// Cover art, kept by its content rather than by the view that shows it. The bytes of each picture
/// are stored on disk under the hash of those bytes, so a picture reached through several addresses
/// is kept once, and survives restarts (and lets downloaded playlists show their covers offline).
/// A small map leads from an address to the content it last gave. Decoded pictures stay in memory,
/// scaled down to at most `maxPixels`, under the same content hash: the sidebar, a playlist's page
/// and Home share one copy whatever size they draw it at. A playlist cover of four pictures is
/// composed once and kept under the content of its four parts.
@MainActor
final class ArtworkStore {
    static let shared = ArtworkStore(folder: AppFiles.cacheFolder("Artwork"))

    /// The largest side a picture is decoded at: the large player's cover on a Retina screen.
    nonisolated static let maxPixels = 1024
    /// When the stored pictures pass `diskLimit` bytes, the least recently used go until `diskTarget`.
    nonisolated static let diskLimit: Int64 = 400_000_000
    nonisolated static let diskTarget: Int64 = 300_000_000

    typealias Fetch = @Sendable (URL) async -> Data?

    private let blobs: URL
    private let addresses: URL
    private let fetch: Fetch
    private let images = NSCache<NSString, NSImage>()
    /// The content hash each address gave, as far as known in this run.
    private var hashes: [URL: String] = [:]
    private var loading: [String: Task<NSImage?, Never>] = [:]

    init(folder: URL, fetch: @escaping Fetch = { await ArtworkStore.download($0) }) {
        blobs = folder.appendingPathComponent("blobs", isDirectory: true)
        addresses = folder.appendingPathComponent("addresses", isDirectory: true)
        self.fetch = fetch
        for folder in [blobs, addresses] {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        images.totalCostLimit = 300_000_000
        let blobs = blobs
        Task.detached(priority: .background) { Self.prune(blobs, limit: Self.diskLimit, target: Self.diskTarget) }
    }

    nonisolated static func download(_ url: URL) async -> Data? {
        guard let (data, response) = try? await HTTP.session.data(from: url),
              (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true else { return nil }
        return data
    }

    // MARK: Single pictures

    /// The picture at [url] if it is decoded already: drawn in a view's first frame without waiting.
    func cached(_ url: URL) -> NSImage? {
        hashes[url].flatMap { images.object(forKey: $0 as NSString) }
    }

    /// The picture at [url]: from memory, else from disk, else downloaded and stored.
    func image(_ url: URL) async -> NSImage? {
        if let image = cached(url) { return image }
        let key = "url:" + url.absoluteString
        if let running = loading[key] { return await running.value }
        let task = Task<NSImage?, Never> { await self.load(url) }
        loading[key] = task
        let image = await task.value
        loading[key] = nil
        return image
    }

    private func load(_ url: URL) async -> NSImage? {
        let addresses = addresses, blobs = blobs
        // Known address: the stored content, unless the system cleared it meanwhile.
        if let hash = await Task.detached(operation: { Self.storedHash(for: url, in: addresses) }).value {
            if let image = images.object(forKey: hash as NSString) {
                hashes[url] = hash
                return image
            }
            if let image = await Task.detached(operation: { Self.decode(Self.read(hash, in: blobs)) }).value {
                return remember(image, hash: hash, for: url)
            }
        }
        guard let data = await fetch(url) else { return nil }
        let hash = Self.hash(data)
        // Another address may have brought the same picture already.
        if let image = images.object(forKey: hash as NSString) {
            hashes[url] = hash
            Task.detached(priority: .utility) { Self.store(data, hash: hash, for: url, blobs: blobs, addresses: addresses) }
            return image
        }
        let image = await Task.detached(operation: { () -> NSImage? in
            Self.store(data, hash: hash, for: url, blobs: blobs, addresses: addresses)
            return Self.decode(data)
        }).value
        return image.map { remember($0, hash: hash, for: url) }
    }

    private func remember(_ image: NSImage, hash: String, for url: URL) -> NSImage {
        hashes[url] = hash
        images.setObject(image, forKey: hash as NSString, cost: Self.cost(of: image))
        return image
    }

    // MARK: Four-picture covers

    /// A four-picture cover composed already, when all its parts are known in this run.
    func cachedComposite(_ urls: [URL]) -> NSImage? {
        let parts = urls.compactMap { hashes[$0] }
        guard parts.count == urls.count else { return nil }
        return images.object(forKey: Self.compositeKey(parts) as NSString)
    }

    /// The four pictures in a two-by-two grid, each filling its quarter; nil when one cannot be had.
    func composite(_ urls: [URL]) async -> NSImage? {
        if let image = cachedComposite(urls) { return image }
        var parts = [NSImage]()
        for url in urls {
            guard let part = await image(url) else { return nil }
            parts.append(part)
        }
        let hashesOfParts = urls.compactMap { hashes[$0] }
        guard hashesOfParts.count == urls.count else { return nil }
        let key = Self.compositeKey(hashesOfParts)
        if let image = images.object(forKey: key as NSString) { return image }
        let sources = parts.compactMap { $0.cgImage(forProposedRect: nil, context: nil, hints: nil) }
        guard sources.count == urls.count, let image = Self.grid(sources, side: Self.maxPixels) else { return nil }
        images.setObject(image, forKey: key as NSString, cost: Self.cost(of: image))
        return image
    }

    nonisolated static func compositeKey(_ parts: [String]) -> String { "grid:" + parts.joined(separator: "+") }

    // MARK: Disk

    nonisolated static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private nonisolated static func addressFile(_ url: URL, in addresses: URL) -> URL {
        addresses.appendingPathComponent(hash(Data(url.absoluteString.utf8)))
    }

    private nonisolated static func storedHash(for url: URL, in addresses: URL) -> String? {
        guard let data = try? Data(contentsOf: addressFile(url, in: addresses)),
              let hash = String(data: data, encoding: .utf8), hash.count == 64 else { return nil }
        return hash
    }

    /// The stored bytes of [hash], marked as just used.
    private nonisolated static func read(_ hash: String, in blobs: URL) -> Data? {
        let file = blobs.appendingPathComponent(hash)
        guard let data = try? Data(contentsOf: file) else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        return data
    }

    private nonisolated static func store(_ data: Data, hash: String, for url: URL, blobs: URL, addresses: URL) {
        let file = blobs.appendingPathComponent(hash)
        if !FileManager.default.fileExists(atPath: file.path) { try? data.write(to: file, options: .atomic) }
        try? Data(hash.utf8).write(to: addressFile(url, in: addresses), options: .atomic)
    }

    /// Removes the least recently used pictures while the folder holds more than [limit] bytes.
    nonisolated static func prune(_ blobs: URL, limit: Int64, target: Int64) {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: blobs, includingPropertiesForKeys: keys) else { return }
        var entries = files.compactMap { file -> (URL, Int64, Date)? in
            guard let values = try? file.resourceValues(forKeys: Set(keys)) else { return nil }
            return (file, Int64(values.fileSize ?? 0), values.contentModificationDate ?? .distantPast)
        }
        var total = entries.reduce(0) { $0 + $1.1 }
        guard total > limit else { return }
        entries.sort { $0.2 < $1.2 }
        for (file, size, _) in entries where total > target {
            try? FileManager.default.removeItem(at: file)
            total -= size
        }
    }

    // MARK: Decoding

    /// [data] decoded at most `maxPixels` on its longer side.
    nonisolated static func decode(_ data: Data?) -> NSImage? {
        guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }

    nonisolated static func grid(_ parts: [CGImage], side: Int) -> NSImage? {
        guard parts.count == 4,
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let half = CGFloat(side) / 2
        // Top left, top right, bottom left, bottom right; the context's origin is at the bottom.
        let places = [CGPoint(x: 0, y: half), CGPoint(x: half, y: half), CGPoint(x: 0, y: 0), CGPoint(x: half, y: 0)]
        for (part, place) in zip(parts, places) {
            let width = CGFloat(part.width), height = CGFloat(part.height)
            let scale = max(half / width, half / height)
            let drawn = CGSize(width: width * scale, height: height * scale)
            context.saveGState()
            context.clip(to: CGRect(origin: place, size: CGSize(width: half, height: half)))
            context.draw(part, in: CGRect(x: place.x + (half - drawn.width) / 2, y: place.y + (half - drawn.height) / 2,
                                          width: drawn.width, height: drawn.height))
            context.restoreGState()
        }
        guard let image = context.makeImage() else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: side, height: side))
    }

    private static func cost(of image: NSImage) -> Int {
        Int(image.size.width * image.size.height * 4)
    }
}
