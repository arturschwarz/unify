import AppKit
import SwiftUI

/// The panel under the menu bar icon: the song, its position and the controls, then a way back to
/// the window and a way to quit. While the song's music video plays, it fills the panel behind them,
/// cropped evenly to the panel's shape, black bars in the video included.
struct MenuBarPlayer: View {
    @Environment(Player.self) private var player
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

    private var showsVideo: Bool {
        let video = model.video
        let preference = VideoPreference(byDefault: false, source: player.current?.source, choice: player.videoChoice)
        return model.menuBarPlayerShown && preference.showsInMenuBar && video.ready && !video.failed
    }

    var body: some View {
        let showsVideo = showsVideo
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Artwork(url: player.current?.imageURL, size: 64).sourceBadge(player.current?.source, artwork: 64)
                VStack(alignment: .leading, spacing: 3) {
                    Text(player.current?.title ?? "Not playing").font(.headline).lineLimit(1)
                    NowPlayingSubtitle(font: .subheadline)
                }
                Spacer(minLength: 4)
                if let current = player.current { LikeButton(model: model, music: current, size: 14) }
            }
            PlaybackScrubber(compact: false)
            TransportControls(scale: 1.1)
                .frame(maxWidth: .infinity)
            HStack(spacing: 10) {
                AirPlayButton()
                OutputButton()
                VolumeSlider(width: 160)
            }
            .frame(maxWidth: .infinity)

            Divider()

            VStack(spacing: 2) {
                MenuBarRow(title: "Open Unify", systemImage: "macwindow", action: openApp)
                MenuBarRow(title: "Quit Unify", systemImage: "power") { NSApp.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: 300)
        // Light text and controls over the picture, whatever the appearance.
        .environment(\.colorScheme, showsVideo ? .dark : colorScheme)
        .shadow(color: showsVideo ? .black.opacity(0.5) : .clear, radius: 3)
        .background {
            ZStack {
                // Centre crop of the picture itself: black bars baked into the video are cut off too.
                GeometryReader { geometry in
                    let frame = VideoBars.frame(covering: geometry.size, aspect: model.video.aspect, content: model.video.content)
                    VideoSurface(player: model.video.engine, shown: showsVideo, keepsDisplayAwake: false, gravity: .resize)
                        .frame(width: frame.width, height: frame.height)
                        .position(x: frame.midX, y: frame.midY)
                        .animation(.easeInOut(duration: 0.4), value: frame)
                }
                // Darker towards the controls, so they stay readable on a bright picture.
                LinearGradient(colors: [.black.opacity(0.35), .black.opacity(0.7)], startPoint: .top, endPoint: .bottom)
            }
            .opacity(showsVideo ? 1 : 0)
            .animation(.easeInOut(duration: 0.3), value: showsVideo)
            .allowsHitTesting(false)
            .ignoresSafeArea()
        }
        .clipped()
        .background { VideoLoader() }
        .background(PanelVisibility { model.menuBarPlayerShown = $0 })
    }

    @Environment(\.colorScheme) private var colorScheme

    private func openApp() {
        // Out of the way of the window it brings forward: the panel does not close on its own.
        dismiss()
        MenuBarMode.showInDock()
        openWindow(id: MenuBarMode.mainWindow)
        NSApp.activate()
    }
}

/// A full-width row that lights up under the pointer, like a menu item.
private struct MenuBarRow: View {
    let title: String
    let systemImage: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(hovering ? Theme.cardHover : .clear, in: RoundedRectangle(cornerRadius: 5))
        .onHover { hovering = $0 }
    }
}

/// Tells whether the panel holding this view is on screen. The menu bar panel is kept while closed,
/// so its views do not reliably disappear; its window's occlusion does change.
private struct PanelVisibility: NSViewRepresentable {
    let changed: (Bool) -> Void

    func makeNSView(context: Context) -> Reader { Reader() }

    func updateNSView(_ view: Reader, context: Context) { view.changed = changed }

    static func dismantleNSView(_ view: Reader, coordinator: ()) {
        view.stop()
        view.changed(false)
    }

    final class Reader: NSView {
        var changed: (Bool) -> Void = { _ in }
        private var observers: [NSObjectProtocol] = []
        private var shown: Bool?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard let window else { return report(false) }
            let center = NotificationCenter.default
            for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.willCloseNotification] {
                observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] note in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.report(note.name != NSWindow.willCloseNotification && self.isOnScreen)
                    }
                })
            }
            report(isOnScreen)
        }

        private var isOnScreen: Bool {
            guard let window else { return false }
            return window.isVisible && window.occlusionState.contains(.visible)
        }

        private func report(_ value: Bool) {
            guard value != shown else { return }
            shown = value
            // Not during a view update: the model change redraws this view.
            DispatchQueue.main.async { [changed] in changed(value) }
        }

        func stop() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
        }
    }
}
