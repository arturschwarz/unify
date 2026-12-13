import SwiftUI

/// A playlist cover: one picture, or four album covers in a grid. The grid is one picture composed
/// from the four (see `ArtworkStore`), shared by every view that shows this cover.
struct CoverArt: View {
    let urls: [URL]
    let size: CGFloat

    var body: some View {
        if urls.count >= 4 {
            CompositeArtwork(urls: Array(urls.prefix(4)), size: size)
        } else {
            Artwork(url: urls.first, size: size)
        }
    }
}

private struct CompositeArtwork: View {
    let urls: [URL]
    let size: CGFloat
    @State private var loaded: (urls: [URL], image: PlatformImage)?

    private var image: PlatformImage? {
        if let loaded, loaded.urls == urls { return loaded.image }
        return ArtworkStore.shared.cachedComposite(urls)
    }

    var body: some View {
        Group {
            if let image {
                Image(platformImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                ArtworkPlaceholder(size: size)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: Artwork.cornerRadius(for: size)))
        .task(id: urls) {
            // Set even when the store had it already: the store is not observed, so a view drawn before
            // another view's load finished would otherwise keep its placeholder.
            let cached = ArtworkStore.shared.cachedComposite(urls)
            guard let image = cached == nil ? await ArtworkStore.shared.composite(urls) : cached else { return }
            loaded = (urls, image)
        }
    }
}

/// What stands in for a picture that is not there (yet).
struct ArtworkPlaceholder: View {
    let size: CGFloat

    var body: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            Image(systemName: "music.note").foregroundStyle(.secondary).font(.system(size: size / 3))
        }
    }
}

struct Artwork: View {
    let url: URL?
    let size: CGFloat
    var cornerRadius: CGFloat?

    static func cornerRadius(for size: CGFloat) -> CGFloat { max(3, size / 16) }

    var body: some View {
        ArtworkImage(url: url) { ArtworkPlaceholder(size: size) }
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
    @State private var loaded: (url: URL, image: PlatformImage)?

    private var image: PlatformImage? {
        guard let url else { return nil }
        if let loaded, loaded.url == url { return loaded.image }
        return ArtworkStore.shared.cached(url)
    }

    var body: some View {
        Group {
            if let image {
                Image(platformImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                placeholder()
            }
        }
        .task(id: url) {
            guard let url else { return }
            // Set even when the store had it already: the store is not observed, so a view drawn before
            // another view's load finished (the same cover on Home and in the sidebar) would otherwise
            // keep its placeholder.
            let cached = ArtworkStore.shared.cached(url)
            guard let image = cached == nil ? await ArtworkStore.shared.image(url) : cached else { return }
            loaded = (url, image)
        }
    }
}

extension Image {
    init(platformImage: PlatformImage) {
        #if os(macOS)
        self.init(nsImage: platformImage)
        #else
        self.init(uiImage: platformImage)
        #endif
    }
}
