import AVFoundation
import SwiftUI

/// The large player: the cover (or the music video), the track, its controls and what plays next.
/// Escape closes it.
struct NowPlayingView: View {
    @Environment(Player.self) private var player
    @Environment(AppModel.self) private var model
    @AppStorage(Preferences.videoByDefault) private var videoByDefault = false

    private var video: MusicVideo { model.video }
    private var showsVideo: Bool {
        VideoPreference(byDefault: videoByDefault, source: player.current?.source, choice: player.videoChoice).shows
    }

    var body: some View {
        GeometryReader { geometry in
            let showsQueue = geometry.size.width >= 860
            // The details under the cover take about 290 points, the margins about 90.
            let room = (showsQueue ? geometry.size.width - 380 : geometry.size.width) - 80
            let cover = min(geometry.size.height - 340, room - 40, 460)
            // A video is wider than a cover: it takes the width, within the height there is.
            let picture = max(280, min(room, (geometry.size.height - 340) * video.aspect, 1280))
            // A track with a video shows its frame at once, even before the first picture.
            let showsPicture = showsVideo && !video.failed && (video.ready || player.hasMusicVideo) && model.nowPlayingSettled
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    // The cover and the picture are both always part of the player, and only one is seen: a
                    // view added while the player slides up is drawn where the slide ends.
                    ZStack {
                        Artwork(url: player.current?.imageURL, size: max(cover, 140))
                            .opacity(showsPicture ? 0 : 1)
                        VideoSurface(player: video.engine, shown: showsPicture)
                            .overlay { if showsPicture && !video.ready { ProgressView().controlSize(.large) } }
                            .background(.black)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .opacity(showsPicture ? 1 : 0)
                            .allowsHitTesting(showsPicture)
                    }
                    .frame(width: showsPicture ? picture : max(cover, 140), height: showsPicture ? picture / video.aspect : max(cover, 140))
                    .shadow(color: .black.opacity(0.35), radius: 24, y: 12)
                    .overlay(alignment: .bottomTrailing) { videoToggle }
                    details
                        .frame(width: max(cover, 320))
                        .padding(.top, 24)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 40)

                if showsQueue {
                    UpNextList()
                        .frame(width: 340)
                        .padding(.vertical, 24)
                        .padding(.trailing, 24)
                }
            }
            .padding(.top, 24)
            .padding(.bottom, 20)
        }
        .background { NowPlayingBackground(url: player.current?.imageURL) }
        .overlay(alignment: .topTrailing) {
            Button { model.setNowPlaying(false) } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 30, height: 30)
                    .background(.thinMaterial, in: Circle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .help("Close Now Playing (Esc)")
            .padding(.top, 10)
            .padding(.trailing, 18)
        }
    }

    /// Switches between the video and the cover. It is always part of the player, only unseen for a
    /// track without a video: a view added while the player slides up is drawn where the slide ends,
    /// not on the player.
    private var videoToggle: some View {
        let hasVideo = !video.failed && (player.hasMusicVideo || video.ready)
        let label = showsVideo ? "Show the Cover" : "Show the Video"
        return Button { player.videoChoice = !showsVideo } label: {
            Image(systemName: showsVideo ? "photo" : "play.rectangle")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(.black.opacity(0.55), in: Circle())
        }
        .buttonStyle(.plain)
        .padding(10)
        .help(hasVideo ? label : "")
        .accessibilityLabel(label)
        .accessibilityHidden(!hasVideo)
        .opacity(hasVideo ? 1 : 0)
        .disabled(!hasVideo)
    }

    private var details: some View {
        VStack(spacing: 18) {
            VStack(spacing: 4) {
                Text(player.current?.title ?? "Not playing")
                    .font(.title.bold())
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                NowPlayingSubtitle(font: .title3)
                if let album = player.current?.album, !album.isEmpty {
                    Text(album).font(.callout).foregroundStyle(.tertiary).lineLimit(1)
                }
            }
            PlaybackScrubber(compact: false)
            TransportControls(scale: 1.6)
            VolumeSlider(width: 160)
        }
    }
}

/// Loads the music video when it is wanted. It sits behind the whole window, since with the setting
/// on that is before the large player opens.
struct VideoLoader: View {
    @Environment(Player.self) private var player
    @Environment(AppModel.self) private var model
    @AppStorage(Preferences.videoByDefault) private var videoByDefault = false

    private struct Request: Equatable {
        let videoID: String?
        /// Opening the large player asks again, which retries a picture that failed.
        let playerOnScreen: Bool
    }

    var body: some View {
        let preference = VideoPreference(byDefault: videoByDefault, source: player.current?.source, choice: player.videoChoice)
        let wanted = preference.loads(playerOnScreen: model.nowPlayingOnScreen)
        Color.clear
            .onChange(of: Request(videoID: wanted ? player.videoID : nil, playerOnScreen: model.nowPlayingOnScreen), initial: true) { _, request in
                model.video.follow(request.videoID, audio: player.engine) {
                    NSApplication.shared.occlusionState.contains(.visible)
                }
            }
    }
}

/// The picture of a player, without any controls of its own. While it is seen the display stays awake.
private struct VideoSurface: NSViewRepresentable {
    let player: AVPlayer
    let shown: Bool

    func makeNSView(context: Context) -> LayerView { LayerView() }

    func updateNSView(_ view: LayerView, context: Context) {
        view.playerLayer.player = player
        player.preventsDisplaySleepDuringVideoPlayback = shown
    }

    static func dismantleNSView(_ view: LayerView, coordinator: ()) {
        view.playerLayer.player?.preventsDisplaySleepDuringVideoPlayback = false
        view.playerLayer.player = nil
    }

    final class LayerView: NSView {
        let playerLayer = AVPlayerLayer()

        override init(frame: NSRect) {
            super.init(frame: frame)
            playerLayer.videoGravity = .resizeAspect
            layer = playerLayer
            wantsLayer = true
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    }
}

/// The cover, blurred and dimmed behind the large player, reaching under the header.
private struct NowPlayingBackground: View {
    let url: URL?

    var body: some View {
        ZStack {
            Rectangle().fill(.background)
            // The cover fills the window without setting its size.
            Color.clear
                .overlay { ArtworkImage(url: url) { Color.clear } }
                .clipped()
                .blur(radius: 80)
                .opacity(0.55)
            Rectangle().fill(.regularMaterial)
        }
        .ignoresSafeArea()
    }
}

/// The tracks after the current one; clicking one plays it.
private struct UpNextList: View {
    @Environment(Player.self) private var player

    var body: some View {
        let start = (player.index ?? -1) + 1
        let upcoming = Array(player.queue.enumerated().dropFirst(max(start, 0)))
        VStack(alignment: .leading, spacing: 10) {
            Text("Up Next").font(.title3.bold())
            if upcoming.isEmpty {
                Text("Nothing else is queued.").foregroundStyle(.secondary)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(upcoming, id: \.offset) { position, music in
                            QueueRow(music: music) { player.jump(to: position) }
                        }
                    }
                }
                .scrollIndicators(.automatic)
                // The scroll bar floats over what it scrolls: it gets the panel's margin to itself.
                .contentMargins(.trailing, 16, for: .scrollContent)
                .padding(.trailing, -12)
            }
        }
        .padding(16)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
    }
}

private struct QueueRow: View {
    let music: Music
    let play: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: play) {
            HStack(spacing: 10) {
                Artwork(url: music.imageURL, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(music.title).lineLimit(1)
                    Text(music.subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                Text(music.duration).font(.callout).monospacedDigit().foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(hovering ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Play \(music.title)")
    }
}
