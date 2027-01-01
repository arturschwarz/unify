import SwiftUI

/// The large player: the cover or the music video, the song, its controls, and what plays next.
/// It slides down to close; an artist's name opens their page.
struct NowPlayingScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(Player.self) private var player
    @AppStorage(Preferences.videoByDefault) private var videoByDefault = false
    @State private var showingQueue = false
    @State private var fullScreenVideo = false

    private var video: MusicVideo { model.video }
    private var showsVideo: Bool {
        VideoPreference(byDefault: videoByDefault, source: player.current?.source, choice: player.videoChoice).shows
    }
    private var hasVideo: Bool { !video.failed && (player.hasMusicVideo || video.ready) }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width - 48
            VStack(spacing: 0) {
                topBar
                Spacer(minLength: 12)
                picture(width: width, height: geometry.size.height * 0.45)
                Spacer(minLength: 12)
                details
                Spacer(minLength: 8)
                bottomBar
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 8)
        }
        .background { Backdrop(url: player.current?.imageURL) }
        .presentationDragIndicator(.visible)
        .modelPresentations(active: true)
        .fullScreenCover(isPresented: $fullScreenVideo) { FullScreenVideoScreen() }
        // Up Next in a sheet over the large player, half the screen high and pulled up for more.
        .sheet(isPresented: $showingQueue) {
            QueueList()
                .environment(player)
                .padding(.top, 24)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    private var topBar: some View {
        HStack {
            Button { model.setNowPlaying(false) } label: {
                Image(systemName: "chevron.down")
                    .font(.headline)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Close Now Playing")
            Spacer()
            VStack(spacing: 1) {
                Text("Playing from").font(.caption2).foregroundStyle(.secondary)
                Text(player.context?.title ?? player.current?.source.label ?? "")
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
            }
            Spacer()
            Menu {
                if let current = player.current {
                    TrackMenuItems(music: current)
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.headline)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .disabled(player.current == nil)
            .accessibilityLabel("More")
        }
        .buttonStyle(.plain)
        .padding(.top, 12)
    }

    /// The video once it can be shown, in its own shape; otherwise the cover. A tap on the video fills
    /// the screen with it.
    @ViewBuilder
    private func picture(width: CGFloat, height: CGFloat) -> some View {
        let showsPicture = showsVideo && hasVideo && model.nowPlayingSettled
        let cover = min(width, height)
        CoverPager(cover: cover, pitch: width + 48) {
            shownPicture(width: width, cover: cover, showsPicture: showsPicture)
        }
    }

    private func shownPicture(width: CGFloat, cover: CGFloat, showsPicture: Bool) -> some View {
        ZStack {
            Artwork(url: player.current?.imageURL, size: cover, cornerRadius: 12)
                .opacity(showsPicture ? 0 : 1)
            VideoSurface(player: video.engine, shown: showsPicture)
                .overlay { if showsPicture && !video.ready { ProgressView().controlSize(.large) } }
                .background(.black)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .frame(width: width, height: width / video.aspect)
                .opacity(showsPicture ? 1 : 0)
                .allowsHitTesting(showsPicture)
                .onTapGesture { fullScreenVideo = true }
        }
        .frame(width: width, height: showsPicture ? width / video.aspect : cover)
        .shadow(color: .black.opacity(0.35), radius: 20, y: 10)
        .overlay(alignment: .bottomTrailing) {
            if showsPicture {
                Button { fullScreenVideo = true } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(.black.opacity(0.55), in: Circle())
                }
                .padding(10)
                .accessibilityLabel("Full Screen Video")
            }
        }
        .animation(.easeInOut(duration: 0.25), value: showsPicture)
    }

    private var details: some View {
        VStack(spacing: 16) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(player.current?.title ?? "Not playing")
                        .font(.title2.bold())
                        .lineLimit(2)
                    NowPlayingSubtitle(model: model, font: .body)
                }
                Spacer(minLength: 0)
                if let current = player.current { LikeButton(model: model, music: current, size: 22) }
            }
            PlaybackScrubber(compact: false)
            TransportControls(scale: 1.6, showsModes: true)
            // The iPhone's own buttons set its own volume only.
            if let room = player.sonosRoom {
                @Bindable var player = player
                Slider(value: $player.volume, in: 0...1)
                    .accessibilityLabel("Volume in \(room.name)")
            }
        }
    }

    private var bottomBar: some View {
        HStack {
            OutputButton()
            Spacer(minLength: 12)
            if hasVideo {
                Button { player.videoChoice = !showsVideo } label: {
                    Image(systemName: showsVideo ? "photo" : "play.rectangle")
                        .font(.title3)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel(showsVideo ? "Show the Cover" : "Show the Video")
            }
            Button { showingQueue = true } label: {
                Image(systemName: "list.bullet")
                    .font(.title3)
                    .foregroundStyle(showingQueue ? Theme.ink : Theme.text)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Up Next")
            .accessibilityValue(showingQueue ? "Shown" : "Hidden")
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.text)
    }
}

/// The cover, blurred and dimmed behind the large player.
private struct Backdrop: View {
    let url: URL?

    var body: some View {
        ZStack {
            Rectangle().fill(Theme.background)
            Color.clear
                .overlay { ArtworkImage(url: url) { Color.clear } }
                .clipped()
                .blur(radius: 60)
                .opacity(0.6)
            Rectangle().fill(Theme.background.opacity(0.6))
        }
        .ignoresSafeArea()
    }
}

/// Up Next: the songs already played greyed out above the current one, which the list opens with in its
/// middle, and those to come. A tap plays a song.
private struct QueueList: View {
    @Environment(Player.self) private var player

    var body: some View {
        let current = player.index
        VStack(alignment: .leading, spacing: 6) {
            Text("Up Next").font(.title3.bold()).padding(.horizontal, 20)
            ScrollViewReader { scroller in
                List {
                    ForEach(Array(player.queue.enumerated()), id: \.offset) { position, music in
                        let played = current.map { position < $0 } ?? false
                        HStack(spacing: 12) {
                            Artwork(url: music.imageURL, size: 40)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(music.title).lineLimit(1)
                                    .fontWeight(position == current ? .semibold : .regular)
                                    .foregroundStyle(position == current ? Theme.ink : Theme.text)
                                Text(music.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                            if position == current {
                                Image(systemName: player.isPlaying ? "speaker.wave.2.fill" : "speaker.fill").foregroundStyle(Theme.ink)
                            }
                        }
                        .opacity(played ? 0.45 : 1)
                        .contentShape(Rectangle())
                        .onTapGesture { player.jump(to: position) }
                        .listRowBackground(Color.clear)
                        .id(position)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .onAppear { if let current { scroller.scrollTo(current, anchor: .center) } }
                .onChange(of: current) { _, now in
                    guard let now else { return }
                    withAnimation(.easeInOut(duration: 0.3)) { scroller.scrollTo(now, anchor: .center) }
                }
            }
        }
    }
}

/// The music video over the whole screen, turned sideways. A tap shows the controls, which fade
/// out again after a few seconds.
private struct FullScreenVideoScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(Player.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var controlsShown = true
    @State private var hiding: Task<Void, Never>?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VideoSurface(player: model.video.engine, shown: true)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { reveal(!controlsShown) }
            controls
                .opacity(controlsShown ? 1 : 0)
                .allowsHitTesting(controlsShown)
        }
        .environment(\.colorScheme, .dark)
        .statusBarHidden(!controlsShown)
        .persistentSystemOverlays(controlsShown ? .automatic : .hidden)
        .onAppear {
            PhoneAppDelegate.allowLandscape(true)
            reveal(true)
        }
        .onDisappear {
            hiding?.cancel()
            PhoneAppDelegate.allowLandscape(false)
        }
    }

    private var controls: some View {
        VStack {
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.headline)
                        .frame(width: 44, height: 44)
                        .background(.black.opacity(0.4), in: Circle())
                }
                .accessibilityLabel("Close")
                VStack(alignment: .leading, spacing: 2) {
                    Text(player.current?.title ?? "").font(.headline).lineLimit(1)
                    Text(player.current?.subtitle ?? "").font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
            }
            Spacer()
            VStack(spacing: 8) {
                PlaybackScrubber(compact: false)
                TransportControls(scale: 1.3)
            }
            .padding(.horizontal, 8)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .padding()
        .background {
            LinearGradient(colors: [.black.opacity(0.5), .clear, .clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
                .allowsHitTesting(false)
        }
        .simultaneousGesture(TapGesture().onEnded { reveal(true) })
    }

    private func reveal(_ shown: Bool) {
        withAnimation(.easeInOut(duration: 0.25)) { controlsShown = shown }
        hiding?.cancel()
        guard shown else { return }
        hiding = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.4)) { controlsShown = false }
        }
    }
}
