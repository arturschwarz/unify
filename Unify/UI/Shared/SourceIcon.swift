import SwiftUI

/// The services' marks and colours. The logos are Simple Icons' (CC0) one-colour marks in
/// `Assets.xcassets/Logos`; the marks belong to their owners.
extension MusicSource {
    /// The logo in the asset catalogue; nil for what is on this Mac.
    var logo: String? {
        switch self {
        case .spotify: "SpotifyLogo"
        case .youtubeMusic: "YouTubeMusicLogo"
        case .soundCloud: "SoundCloudLogo"
        case .local, .file: nil
        }
    }

    var brandColor: Color {
        switch self {
        case .spotify: Color(rgb: 0x1ED760)
        case .youtubeMusic: Color(rgb: 0xFF0000)
        case .soundCloud: Color(rgb: 0xFF5500)
        case .local, .file: Color(rgb: 0x8A8A8E)
        }
    }

    /// What shows through the round logos' cut-outs, as in the full-colour marks: Spotify's black
    /// waves, YouTube Music's white ring and play symbol.
    var cutOut: Color? {
        switch self {
        case .spotify: .black
        case .youtubeMusic: .white
        case .soundCloud, .local, .file: nil
        }
    }

    /// The symbol of what is on this Mac: a playlist made here, or an audio file.
    var symbol: String? {
        switch self {
        case .local: "music.note.list"
        #if os(macOS)
        case .file: "laptopcomputer"
        #else
        case .file: "iphone"
        #endif
        case .spotify, .youtubeMusic, .soundCloud: nil
        }
    }
}

/// A round grey mark of where a song or playlist comes from, with the service's logo or a symbol for
/// this Mac in white: one colour for all, so it sits quietly on any cover. Spotify's and YouTube
/// Music's logos are round already and make the disc themselves.
struct SourceIcon: View {
    let source: MusicSource
    let size: CGFloat

    static let grey = Color(white: 0.42)

    var body: some View {
        ZStack {
            if let logo = source.logo, source.cutOut != nil {
                // A little smaller than the mark, so no edge of it shows around the circle.
                Circle().fill(.white).padding(size * 0.04)
                Image(logo).renderingMode(.template).resizable().scaledToFit().foregroundStyle(Self.grey)
            } else if let logo = source.logo {
                Circle().fill(Self.grey)
                Image(logo).renderingMode(.template).resizable().scaledToFit().foregroundStyle(.white).padding(size * 0.2)
            } else if let symbol = source.symbol {
                Circle().fill(Self.grey)
                Image(systemName: symbol).font(.system(size: size * 0.48, weight: .semibold)).foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .accessibilityLabel(source.label)
    }
}

extension View {
    /// [source]'s mark in the top trailing corner of artwork [artwork] points wide, inside the cover
    /// with a margin to its edges. Nothing for a nil source.
    func sourceBadge(_ source: MusicSource?, artwork: CGFloat) -> some View {
        overlay(alignment: .topTrailing) {
            if let source {
                let size = min(max(artwork * 0.28, 11), 24)
                SourceIcon(source: source, size: size)
                    .shadow(color: .black.opacity(0.35), radius: 1.5, y: 0.5)
                    .padding(max(3, artwork * 0.06))
                    .help(source.label)
            }
        }
    }
}
