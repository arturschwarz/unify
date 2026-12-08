import SwiftUI

/// The large player: the cover, the track, its controls and what plays next. Escape closes it.
struct NowPlayingView: View {
    @Environment(Player.self) private var player
    @Environment(AppModel.self) private var model

    var body: some View {
        GeometryReader { geometry in
            let showsQueue = geometry.size.width >= 860
            // The details under the cover take about 290 points, the margins about 90.
            let cover = min(geometry.size.height - 340, (showsQueue ? geometry.size.width - 380 : geometry.size.width) - 120, 460)
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    Artwork(url: player.current?.imageURL, size: max(cover, 140))
                        .shadow(color: .black.opacity(0.35), radius: 24, y: 12)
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

/// The cover, blurred and dimmed behind the large player, reaching under the title bar.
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
