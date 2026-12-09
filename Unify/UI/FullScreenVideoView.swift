import AppKit
import SwiftUI

/// The music video over the whole screen, with the playback controls in a flat bar along the bottom.
/// They fade out a few seconds after they show, and a click on the video brings them back. Escape,
/// a double-click or the button in the bar leaves.
struct FullScreenVideoView: View {
    @Environment(Player.self) private var player
    @Environment(AppModel.self) private var model
    @State private var controlsShown = true
    @State private var hiding: Task<Void, Never>?

    private var video: MusicVideo { model.video }

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black
            picture
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { model.setVideoFullScreen(false) }
                // At once, not after the wait for a second click.
                .simultaneousGesture(TapGesture().onEnded(revealControls))
            controls
                .opacity(controlsShown ? 1 : 0)
                .allowsHitTesting(controlsShown)
        }
        .ignoresSafeArea()
        .onAppear(perform: revealControls)
        .onDisappear {
            hiding?.cancel()
            NSCursor.setHiddenUntilMouseMoves(false)
        }
        // A new song keeps to the video, whatever the setting for the cover is.
        .onChange(of: player.index) { player.videoChoice = true }
    }

    /// The video once it can be shown; until then the song's cover, with a spinner while a video is coming.
    @ViewBuilder
    private var picture: some View {
        let hasVideo = !video.failed && (player.hasMusicVideo || video.ready)
        ZStack {
            Artwork(url: player.current?.imageURL, size: 360)
                .opacity(video.ready && hasVideo ? 0 : 1)
            VideoSurface(player: video.engine, shown: true, keepsDisplayAwake: false)
                .opacity(video.ready && hasVideo ? 1 : 0)
            if hasVideo && !video.ready {
                ProgressView().controlSize(.large)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The scrubber across the width; under it the song, the transport in the middle, volume and exit.
    private var controls: some View {
        VStack(spacing: 8) {
            PlaybackScrubber(compact: false)
            ZStack {
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(player.current?.title ?? "Not playing").font(.headline).lineLimit(1)
                        NowPlayingSubtitle(font: .callout)
                    }
                    .frame(maxWidth: 300, alignment: .leading)
                    Spacer(minLength: 16)
                    VolumeSlider(width: 120)
                    Button { model.setVideoFullScreen(false) } label: {
                        Image(systemName: "arrow.down.right.and.arrow.up.left")
                            .font(.system(size: 14, weight: .semibold))
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                    .help("Exit Full Screen (Esc)")
                    .accessibilityLabel("Exit Full Screen")
                }
                TransportControls(scale: 1.15)
            }
        }
        .padding(.horizontal, 28)
        .padding(.top, 48)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity)
        // Flat: no card, only a dark fade so the controls read over a bright picture.
        .background(LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom))
        .environment(\.colorScheme, .dark)
        .onHover { inside in
            // Over the controls they stay; leaving them starts the wait again.
            if inside { hiding?.cancel() } else { scheduleHiding() }
        }
    }

    /// Shows the controls, then hides them, and the pointer, after a while.
    private func revealControls() {
        if !controlsShown { withAnimation(.easeOut(duration: 0.2)) { controlsShown = true } }
        scheduleHiding()
    }

    private func scheduleHiding() {
        hiding?.cancel()
        hiding = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.4)) { controlsShown = false }
            NSCursor.setHiddenUntilMouseMoves(true)
        }
    }
}
