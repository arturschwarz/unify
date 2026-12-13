import AVFoundation
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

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
                    #if os(macOS)
                    NSApplication.shared.occlusionState.contains(.visible)
                    #else
                    UIApplication.shared.applicationState != .background
                    #endif
                }
            }
    }
}

/// The picture of a player, without any controls of its own. While the large player's is seen the
/// display stays awake; the full screen one lies over it and leaves that to it.
#if os(macOS)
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
#else
struct VideoSurface: UIViewRepresentable {
    let player: AVPlayer
    let shown: Bool
    var keepsDisplayAwake = true
    /// The whole picture by default; `.resizeAspectFill` to fill the view, cutting off the edges.
    var gravity: AVLayerVideoGravity = .resizeAspect

    func makeUIView(context: Context) -> LayerView {
        let view = LayerView()
        view.keepsDisplayAwake = keepsDisplayAwake
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ view: LayerView, context: Context) {
        view.playerLayer.player = player
        view.playerLayer.videoGravity = gravity
        if keepsDisplayAwake { player.preventsDisplaySleepDuringVideoPlayback = shown }
    }

    static func dismantleUIView(_ view: LayerView, coordinator: ()) {
        if view.keepsDisplayAwake { view.playerLayer.player?.preventsDisplaySleepDuringVideoPlayback = false }
        view.playerLayer.player = nil
    }

    final class LayerView: UIView {
        var keepsDisplayAwake = true
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}
#endif
