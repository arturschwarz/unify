import AppKit
import SwiftUI

/// A playlist cover: one picture, or four album covers in a grid.
struct CoverArt: View {
    let urls: [URL]
    let size: CGFloat

    var body: some View {
        if urls.count >= 4 {
            let half = size / 2
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Artwork(url: urls[0], size: half, cornerRadius: 0)
                    Artwork(url: urls[1], size: half, cornerRadius: 0)
                }
                HStack(spacing: 0) {
                    Artwork(url: urls[2], size: half, cornerRadius: 0)
                    Artwork(url: urls[3], size: half, cornerRadius: 0)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Artwork.cornerRadius(for: size)))
        } else {
            Artwork(url: urls.first, size: size)
        }
    }
}

struct Artwork: View {
    let url: URL?
    let size: CGFloat
    var cornerRadius: CGFloat?

    static func cornerRadius(for size: CGFloat) -> CGFloat { max(3, size / 16) }

    var body: some View {
        ArtworkImage(url: url) {
            ZStack {
                Rectangle().fill(.quaternary)
                Image(systemName: "music.note").foregroundStyle(.secondary).font(.system(size: size / 3))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius ?? Self.cornerRadius(for: size)))
    }
}

/// An image that fills its frame. A picture already loaded anywhere in the app is drawn in the
/// view's very first frame, so a view that slides in (the large player) brings its cover along
/// instead of the cover popping in at its final place partway through the animation.
struct ArtworkImage<Placeholder: View>: View {
    let url: URL?
    @ViewBuilder var placeholder: () -> Placeholder
    @State private var loaded: (url: URL, image: NSImage)?

    private var image: NSImage? {
        guard let url else { return nil }
        if let loaded, loaded.url == url { return loaded.image }
        return ArtworkCache.shared.cached(url)
    }

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                placeholder()
            }
        }
        .task(id: url) {
            guard let url, ArtworkCache.shared.cached(url) == nil, let image = await ArtworkCache.shared.load(url) else { return }
            loaded = (url, image)
        }
    }
}

/// Pictures by address, kept in memory while the app runs (the system may evict them under
/// memory pressure). Requests for an address already on its way share the one download.
@MainActor
final class ArtworkCache {
    static let shared = ArtworkCache()
    private let images = NSCache<NSURL, NSImage>()
    private var loading: [URL: Task<NSImage?, Never>] = [:]

    private init() {
        images.countLimit = 600
    }

    func cached(_ url: URL) -> NSImage? { images.object(forKey: url as NSURL) }

    func load(_ url: URL) async -> NSImage? {
        if let image = cached(url) { return image }
        if let running = loading[url] { return await running.value }
        let task = Task<NSImage?, Never> {
            guard let (data, _) = try? await HTTP.session.data(from: url) else { return nil }
            return NSImage(data: data)
        }
        loading[url] = task
        let image = await task.value
        loading[url] = nil
        if let image { images.setObject(image, forKey: url as NSURL) }
        return image
    }
}
