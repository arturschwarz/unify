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
            // Up Next only when the window has room and there is more than one song to list; without it
            // the cover and controls take the middle of the whole width.
            let showsQueue = geometry.size.width >= 860 && player.queue.count > 1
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
                    .overlay(alignment: .bottomTrailing) {
                        HStack(spacing: 0) {
                            fullScreenButton
                            videoToggle
                        }
                    }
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
                    .background(Theme.text.opacity(0.12), in: Circle())
            }
            .buttonStyle(.plain)
            // While the video fills the screen, Escape leaves that instead.
            .keyboardShortcut(model.videoFullScreen ? nil : .cancelAction)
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

    /// Shows the video over the whole screen, with the playback controls. Like the toggle, it is
    /// always there and only unseen for a track without a video.
    private var fullScreenButton: some View {
        let hasVideo = !video.failed && (player.hasMusicVideo || video.ready)
        return Button {
            player.videoChoice = true
            model.setVideoFullScreen(true)
        } label: {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(.black.opacity(0.55), in: Circle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, 10)
        .help(hasVideo ? "Full Screen Video" : "")
        .accessibilityLabel("Full Screen Video")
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
/// on that is before the large player opens, and in the menu bar player, which stays when the window
/// is closed. Both ask for the same video, and asking twice changes nothing.
struct VideoLoader: View {
    @Environment(Player.self) private var player
    @Environment(AppModel.self) private var model
    @AppStorage(Preferences.videoByDefault) private var videoByDefault = false

    private struct Request: Equatable {
        let videoID: String?
        /// Opening the large player or the menu bar player asks again, which retries a picture that failed.
        let playerOnScreen: Bool
        let menuBarShown: Bool
    }

    var body: some View {
        let preference = VideoPreference(byDefault: videoByDefault, source: player.current?.source, choice: player.videoChoice)
        let wanted = preference.loads(playerOnScreen: model.nowPlayingOnScreen, menuBarShown: model.menuBarPlayerShown)
        let request = Request(videoID: wanted ? player.videoID : nil, playerOnScreen: model.nowPlayingOnScreen,
                              menuBarShown: model.menuBarPlayerShown)
        Color.clear
            .onChange(of: request, initial: true) { _, request in
                model.video.follow(request.videoID, audio: { player.engine }) {
                    NSApplication.shared.occlusionState.contains(.visible)
                }
            }
    }
}

/// The picture of a player, without any controls of its own. While the large player's is seen the
/// display stays awake; the full screen one lies over it and leaves that to it.
struct VideoSurface: NSViewRepresentable {
    let player: AVPlayer
    let shown: Bool
    var keepsDisplayAwake = true
    /// The whole picture by default; `.resize` for a view laid out at the picture's own shape.
    var gravity: AVLayerVideoGravity = .resizeAspect

    func makeNSView(context: Context) -> LayerView {
        let view = LayerView()
        view.keepsDisplayAwake = keepsDisplayAwake
        return view
    }

    func updateNSView(_ view: LayerView, context: Context) {
        view.playerLayer.player = player
        view.playerLayer.videoGravity = gravity
        if keepsDisplayAwake { player.preventsDisplaySleepDuringVideoPlayback = shown }
    }

    static func dismantleNSView(_ view: LayerView, coordinator: ()) {
        if view.keepsDisplayAwake { view.playerLayer.player?.preventsDisplaySleepDuringVideoPlayback = false }
        view.playerLayer.player = nil
    }

    final class LayerView: NSView {
        let playerLayer = AVPlayerLayer()
        var keepsDisplayAwake = true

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
            Rectangle().fill(Theme.background)
            // The cover fills the window without setting its size.
            Color.clear
                .overlay { ArtworkImage(url: url) { Color.clear } }
                .clipped()
                .blur(radius: 80)
                .opacity(0.55)
            Rectangle().fill(Theme.background.opacity(0.72))
        }
        .ignoresSafeArea()
    }
}

/// The whole queue: the tracks already played greyed out above the current one, which the list keeps
/// in view, and those to come. A click selects a track, a double-click plays it, so going back works too.
private struct UpNextList: View {
    @Environment(Player.self) private var player
    @State private var selected: Int?

    var body: some View {
        let current = player.index
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Up Next").font(.title3.bold())
                Spacer()
                RepeatButton()
            }
            if player.queue.isEmpty {
                Text("Nothing is queued.").foregroundStyle(.secondary)
                Spacer()
            } else {
                ScrollViewReader { scroller in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(player.queue.enumerated()), id: \.offset) { position, music in
                                QueueRow(music: music,
                                         place: current.map { position < $0 ? .played : position == $0 ? .current : .upcoming } ?? .upcoming,
                                         isSelected: selected == position,
                                         select: { selected = position },
                                         play: { player.jump(to: position) })
                                    .id(position)
                            }
                            if let current, player.repeatMode == .off, current == player.queue.count - 1 {
                                Text("Nothing else is queued.")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 8)
                                    .padding(.top, 8)
                            }
                        }
                    }
                    .scrollIndicators(.automatic)
                    // The scroll bar floats over what it scrolls: it gets the panel's margin to itself.
                    .contentMargins(.trailing, 16, for: .scrollContent)
                    .padding(.trailing, -12)
                    // The current track at the top, the played ones a scroll up.
                    .onAppear { if let current { scroller.scrollTo(current, anchor: .top) } }
                    .onChange(of: current) { _, now in
                        guard let now else { return }
                        withAnimation(.easeInOut(duration: 0.3)) { scroller.scrollTo(now, anchor: .top) }
                    }
                }
            }
        }
        .padding(16)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.text.opacity(0.05), in: RoundedRectangle(cornerRadius: 14))
        // Rows are known by their place: a new queue must not keep the old selection.
        .onChange(of: player.queue) { selected = nil }
    }
}

/// One button for the three ways a queue repeats: off, the whole list, the current song.
private struct RepeatButton: View {
    @Environment(Player.self) private var player
    @State private var hovered = false

    var body: some View {
        let mode = player.repeatMode
        Button { player.cycleRepeat() } label: {
            Image(systemName: mode == .one ? "repeat.1" : "repeat")
                .font(.system(size: 14, weight: .semibold))
                // Lime while repeating, grey when off.
                .foregroundStyle(mode == .off ? Color.secondary : Theme.ink)
                .frame(width: 30, height: 30)
                .background(Circle().fill(mode == .off ? Theme.text.opacity(hovered ? 0.08 : 0) : Theme.ink.opacity(hovered ? 0.24 : 0.16)))
                .contentShape(Circle())
        }
        .buttonStyle(PressableStyle())
        .onHover { hovered = $0 }
        .animation(.easeOut(duration: 0.12), value: hovered)
        .animation(.easeOut(duration: 0.12), value: mode)
        .help(help(mode))
        .accessibilityLabel("Repeat")
        .accessibilityValue(mode == .off ? "Off" : mode == .all ? "All" : "One")
    }

    private func help(_ mode: RepeatMode) -> String {
        switch mode {
        case .off: "Repeat is off. Click to repeat the whole list."
        case .all: "Repeating the whole list. Click to repeat the current song."
        case .one: "Repeating the current song. Click to turn repeat off."
        }
    }
}

/// Gives a little as it is pressed.
private struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.88 : 1)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

private struct QueueRow: View {
    /// Where the track stands against the one playing.
    enum Place { case played, current, upcoming }

    let music: Music
    let place: Place
    let isSelected: Bool
    let select: () -> Void
    let play: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            Artwork(url: music.imageURL, size: 44)
                .overlay {
                    if place == .current {
                        RoundedRectangle(cornerRadius: Artwork.cornerRadius(for: 44)).fill(.black.opacity(0.45))
                        Image(systemName: "speaker.wave.2.fill").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.accent)
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(music.title).lineLimit(1)
                    .fontWeight(place == .current ? .semibold : .regular)
                Text(music.subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            Text(music.duration).font(.callout).monospacedDigit().foregroundStyle(.secondary)
        }
        // Played tracks stay, greyed out, so the list can be gone back through.
        .opacity(place == .played ? 0.45 : 1)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(background, in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2, perform: play)
        // Seen at once, not after the wait for a second click.
        .simultaneousGesture(TapGesture().onEnded(select))
        .contextMenu {
            Button("Play", action: play)
        }
        .help("Double-click to play \(music.title)")
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: "Play", play)
    }

    private var background: AnyShapeStyle {
        if isSelected { return AnyShapeStyle(Theme.ink.opacity(0.2)) }
        if place == .current { return AnyShapeStyle(Theme.cardHover) }
        return hovering ? AnyShapeStyle(Theme.card) : AnyShapeStyle(.clear)
    }
}
