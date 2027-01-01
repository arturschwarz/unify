import SwiftUI
import UIKit

/// The large player's picture, which a swipe to the left or right takes to the next song or the one before.
/// The picture follows the finger, with the neighbouring song's cover beside it. Each swipe plays one song;
/// where there is none, the picture gives a little and springs back.
struct CoverPager<Picture: View>: View {
    @Environment(Player.self) private var player
    /// The size of a cover, and how far apart two are: the screen's width, so that the others are out of sight.
    let cover: CGFloat
    let pitch: CGFloat
    @ViewBuilder let picture: () -> Picture

    @State private var offset: CGFloat = 0
    /// While the picture slides to its place, another swipe waits.
    @State private var settling = false

    var body: some View {
        picture()
            .offset(x: offset)
            .frame(maxWidth: .infinity)
            .overlay { neighbour(player.preceding, at: -pitch) }
            .overlay { neighbour(player.upcoming, at: pitch) }
            .contentShape(Rectangle())
            .gesture(HorizontalPan(onChange: follow, onEnd: letGo))
            .accessibilityIdentifier("cover")
    }

    @ViewBuilder
    private func neighbour(_ music: Music?, at place: CGFloat) -> some View {
        if let music {
            Artwork(url: music.imageURL, size: cover, cornerRadius: 12)
                .offset(x: place + offset)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func follow(_ distance: CGFloat) {
        guard !settling else { return }
        let free = distance < 0 ? player.upcoming != nil : player.preceding != nil
        offset = free ? distance : distance * 0.25
    }

    private func letGo(_ distance: CGFloat, _ velocity: CGFloat) {
        guard !settling else { return }
        let step = CoverSwipe.step(distance: distance, velocity: velocity, width: pitch)
        guard step != 0, step > 0 ? player.upcoming != nil : player.preceding != nil else {
            withAnimation(.spring(duration: 0.35)) { offset = 0 }
            return
        }
        settling = true
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.easeOut(duration: 0.2), completionCriteria: .logicallyComplete) {
            offset = -CGFloat(step) * pitch
        } completion: {
            // The new song's cover is in the middle already: the picture takes its place unseen.
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) {
                if step > 0 { player.next() } else { player.playPreceding() }
                offset = 0
            }
            settling = false
        }
    }
}

enum CoverSwipe {
    /// What a swipe let go of means: 1 for the next song, -1 for the one before, 0 for neither. It counts from
    /// a quarter of the way, or when it is quick and not on its way back.
    static func step(distance: CGFloat, velocity: CGFloat, width: CGFloat) -> Int {
        guard width > 0 else { return 0 }
        if abs(velocity) > 500 { return velocity * distance > 0 ? (distance < 0 ? 1 : -1) : 0 }
        return abs(distance) > width / 4 ? (distance < 0 ? 1 : -1) : 0
    }
}

/// A pan that only begins sideways: the sheet is still pulled down from the picture, and its taps stay.
private struct HorizontalPan: UIGestureRecognizerRepresentable {
    let onChange: (CGFloat) -> Void
    let onEnd: (CGFloat, CGFloat) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let distance = pan.translation(in: pan.view).x
        switch pan.state {
        case .began, .changed: onChange(distance)
        case .ended: onEnd(distance, pan.velocity(in: pan.view).x)
        case .cancelled, .failed: onEnd(0, 0)
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return true }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) > abs(velocity.y)
        }
    }
}
