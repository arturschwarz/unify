import AVKit
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The round chevron that opens the large player from the mini player, pointing up, and closes it
/// again, pointing down.
struct NowPlayingToggle: View {
    let opens: Bool
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: opens ? "chevron.up" : "chevron.down")
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 30, height: 30)
                .background(Theme.text.opacity(0.12), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.4)
        .accessibilityLabel(opens ? "Show Now Playing" : "Close Now Playing")
    }
}

/// A heart for a song of Spotify, YouTube Music or SoundCloud: filled while it is in the service's
/// list of likes, an outline otherwise. A click likes it there, or takes the like back. Nothing for a
/// song that cannot be liked (a file on this Mac, a service signed out or whose likes are not read yet).
/// The model is handed in rather than read from the environment: a table builds its cells (and their
/// drag images) where the window's environment objects are not always there.
struct LikeButton: View {
    @Environment(\.backgroundProminence) private var prominence
    let model: AppModel
    let music: Music
    var size: CGFloat = 13

    var body: some View {
        if model.canLike(music) {
            let liked = model.isLiked(music)
            let list = model.likesListName(music.source)
            Button { model.toggleLike(music) } label: {
                Image(systemName: liked ? "heart.fill" : "heart")
                    .font(.system(size: size, weight: .medium))
                    .foregroundStyle(color(liked: liked))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: size + 10, height: size + 10)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(liked ? "Remove from \(list)" : "Add to \(list)")
            .accessibilityLabel(liked ? "Remove from \(list)" : "Add to \(list)")
        }
    }

    /// Lime when liked, grey otherwise; the selected row's text colour on a selected row.
    private func color(liked: Bool) -> Color {
        if prominence == .increased { return Theme.selectionIsLight ? Theme.onAccent : Theme.onSelection }
        return liked ? Theme.ink : .secondary
    }
}

/// The artist and service of the current track, or the player's error in red. Given the [model], each
/// artist's name opens their page.
struct NowPlayingSubtitle: View {
    @Environment(Player.self) private var player
    var model: AppModel?
    let font: Font

    var body: some View {
        Group {
            if player.message == nil, let model, let current = player.current, !current.artistNames.isEmpty {
                ArtistLinks(model: model, music: current, suffix: " · \(current.source.label)")
            } else {
                // A local file may have no artist: then only where it comes from.
                Text(player.message ?? player.current.map { [$0.subtitle, $0.source.label].filter { !$0.isEmpty }.joined(separator: " · ") } ?? "")
                    .foregroundStyle(player.message == nil ? Color.secondary : Color.red)
            }
        }
        .font(font)
        .lineLimit(1)
    }
}

/// Previous, play or pause, next; with `showsModes`, shuffle before them and repeat after.
struct TransportControls: View {
    @Environment(Player.self) private var player
    let scale: CGFloat
    var showsModes = false

    var body: some View {
        HStack(spacing: 22 * scale) {
            if showsModes { ShuffleButton(scale: scale) }
            Button(action: player.previous) {
                Image(systemName: "backward.fill").font(.system(size: 15 * scale))
            }
            .help("Previous")
            Button(action: player.togglePlayPause) {
                // A dark symbol in a lime circle. While loading it stays, unseen, under the spinner, so
                // the controls keep their height.
                Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 30 * scale))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(Theme.onAccent, Theme.accent)
                    .opacity(player.isLoading ? 0 : 1)
                    .overlay {
                        if player.isLoading { ProgressView().controlSize(scale > 1 ? .regular : .small) }
                    }
            }
            .help(player.isPlaying ? "Pause" : "Play")
            Button(action: player.next) {
                Image(systemName: "forward.fill").font(.system(size: 15 * scale))
            }
            .help("Next")
            .disabled(!player.hasNext)
            if showsModes { RepeatButton(scale: scale) }
        }
        .buttonStyle(.borderless)
        .disabled(player.current == nil)
    }
}

/// Plays the rest of the queue at random, or in its order again.
private struct ShuffleButton: View {
    @Environment(Player.self) private var player
    let scale: CGFloat

    var body: some View {
        let on = player.isShuffled
        ModeButton(symbol: "shuffle", on: on, scale: scale, action: player.toggleShuffle)
            .help(on ? "Shuffle is on. Click to play the list in its order." : "Shuffle is off. Click to play the rest of the list at random.")
            .accessibilityLabel("Shuffle")
            .accessibilityValue(on ? "On" : "Off")
            // Only a queue of two songs or more has an order to change.
            .disabled(!on && player.queue.count < 2)
    }
}

/// One button for the three ways a queue repeats: off, the whole list, the current song.
private struct RepeatButton: View {
    @Environment(Player.self) private var player
    let scale: CGFloat

    var body: some View {
        let mode = player.repeatMode
        ModeButton(symbol: mode == .one ? "repeat.1" : "repeat", on: mode != .off, scale: scale, action: player.cycleRepeat)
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

/// A round button that is lime while its mode is on and grey while it is off.
private struct ModeButton: View {
    let symbol: String
    let on: Bool
    let scale: CGFloat
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    var body: some View {
        let hover = hovered && isEnabled
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13 * scale, weight: .semibold))
                .foregroundStyle(on ? Theme.ink : Color.secondary)
                .frame(width: 28 * scale, height: 28 * scale)
                .background(Circle().fill(on ? Theme.ink.opacity(hover ? 0.24 : 0.16) : Theme.text.opacity(hover ? 0.08 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(PressableStyle())
        .opacity(isEnabled ? 1 : 0.4)
        .onHover { hovered = $0 }
        .animation(.easeOut(duration: 0.12), value: hovered)
        .animation(.easeOut(duration: 0.12), value: on)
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

/// The position slider with elapsed and total time. A drag seeks when it ends; a click on the track
/// seeks at once, whichever order the slider reports the click's value and the end of editing in.
/// Until playback reaches the target, the knob stays there instead of flicking back to the old time.
struct PlaybackScrubber: View {
    @Environment(Player.self) private var player
    let compact: Bool
    @State private var editing = false
    @State private var dragged: Double?
    @State private var target: (seconds: Double, since: Date)?

    private var shown: Double {
        if let dragged { return dragged }
        if let target, Date().timeIntervalSince(target.since) < 3, abs(player.position - target.seconds) > 1 { return target.seconds }
        return player.position
    }

    var body: some View {
        #if os(iOS)
        // A touch anywhere on the bar moves the song there; the handle follows a drag.
        let slider = SeekBar(value: shown, duration: max(player.duration, 1), enabled: player.current != nil) { value in
            editing = true
            dragged = value
        } onCommit: { value in
            editing = false
            dragged = value
            seek()
        }
        #else
        let slider = Slider(value: Binding(get: { shown }, set: { value in
            dragged = value
            if !editing { seek() }
        }), in: 0...max(player.duration, 1)) { isEditing in
            editing = isEditing
            if !isEditing { seek() }
        }
        .controlSize(compact ? .small : .regular)
        .disabled(player.current == nil)
        #endif

        if compact {
            HStack(spacing: 8) {
                time(shown)
                slider
                time(player.duration)
            }
        } else {
            VStack(spacing: 2) {
                slider
                HStack {
                    time(shown)
                    Spacer()
                    time(player.duration)
                }
            }
        }
    }

    private func seek() {
        guard let value = dragged else { return }
        dragged = nil
        target = (value, Date())
        player.seek(to: value)
    }

    private func time(_ seconds: Double) -> some View {
        Text(formatTime(seconds)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
    }

    private func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let text = formatDuration(ms: Int(seconds * 1000))
        return text.isEmpty ? "0:00" : text
    }
}

#if os(iOS)
/// The iPhone's seek bar. A tap anywhere on it moves the song to that point; a drag carries the handle
/// along, and the phone ticks softly each time the handle passes one of `ticks` even steps through
/// the song, so a drag feels like a smooth, fine texture rather than single knocks.
struct SeekBar: View {
    let value: Double
    let duration: Double
    let enabled: Bool
    /// The place the handle is dragged to, while the finger is down.
    let onDrag: (Double) -> Void
    /// The place to play from once the finger lifts.
    let onCommit: (Double) -> Void

    @State private var dragging = false
    @State private var lastStep: Int?
    @State private var ticker = UIImpactFeedbackGenerator(style: .soft)

    private static let ticks = 60

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let fraction = duration > 0 ? min(max(value / duration, 0), 1) : 0
            let track: CGFloat = dragging ? 8 : 5
            let handle: CGFloat = dragging ? 22 : 14
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.2)).frame(height: track)
                Capsule().fill(.tint).frame(width: max(width * fraction, track), height: track)
                Circle()
                    .fill(.white)
                    .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                    .frame(width: handle, height: handle)
                    .offset(x: min(max(width * fraction - handle / 2, 0), width - handle))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { change in
                    guard enabled else { return }
                    let seconds = position(at: change.location.x, width: width)
                    let step = Int(seconds / duration * Double(Self.ticks))
                    if !dragging {
                        ticker.prepare()
                        withAnimation(.easeOut(duration: 0.15)) { dragging = true }
                    } else if let lastStep, step != lastStep {
                        ticker.impactOccurred(intensity: 0.45)
                    }
                    lastStep = step
                    onDrag(seconds)
                }
                .onEnded { change in
                    guard enabled else { return }
                    withAnimation(.easeOut(duration: 0.2)) { dragging = false }
                    lastStep = nil
                    onCommit(position(at: change.location.x, width: width))
                })
            .animation(.easeOut(duration: 0.15), value: dragging)
        }
        .frame(height: 30)
        .opacity(enabled ? 1 : 0.5)
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue(formatDuration(ms: Int(value * 1000)))
        .accessibilityAdjustableAction { direction in
            guard enabled else { return }
            switch direction {
            case .increment: onCommit(min(value + 10, duration))
            case .decrement: onCommit(max(value - 10, 0))
            @unknown default: break
            }
        }
    }

    private func position(at x: CGFloat, width: CGFloat) -> Double {
        guard width > 0 else { return 0 }
        return Double(min(max(x / width, 0), 1)) * duration
    }
}
#endif

/// Sends Unify's sound to an AirPlay speaker or TV, or back to this Mac, with the system's own picker.
/// Only Unify's sound goes there; the rest of the Mac stays where it is. Shown only while there is an
/// AirPlay device to send it to.
struct AirPlayButton: View {
    @Environment(Player.self) private var player
    var size: CGFloat = 22

    var body: some View {
        // Read so that a crossfade, which hands the song to a new player, points the picker at it.
        let _ = player.engineChanges
        if AirPlayRoutes.shared.available {
            #if os(iOS)
            // The same headphones as on Android, over the system's picker, whose own symbol is hidden:
            // a tap still reaches the picker, which lists the phone, headphones and AirPlay devices.
            RoutePicker(player: player.engine)
                .frame(width: size, height: size)
                .overlay {
                    Image(systemName: "headphones")
                        .font(.system(size: size * 0.75))
                        .foregroundStyle(Theme.text)
                        .allowsHitTesting(false)
                }
                .accessibilityLabel("Play On")
                .transition(.opacity)
            #else
            RoutePicker(player: player.engine)
                .frame(width: size, height: size)
                .help("AirPlay")
                .accessibilityLabel("AirPlay")
                .transition(.opacity)
            #endif
        }
    }
}

/// Whether there is somewhere to play besides this Mac (an AirPlay speaker, TV or other Mac), as
/// AVFoundation's route detection finds it. Detection costs power, so it runs only while Unify is the
/// active app; meanwhile the last answer stands. As playback starts, the detector can report a
/// device for a moment and take it back: a device counts only once it has been reported a while.
@MainActor
@Observable
final class AirPlayRoutes {
    static let shared = AirPlayRoutes()

    private(set) var available = false
    @ObservationIgnored private let detector = AVRouteDetector()
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    /// Waits to see that a device just reported is still there.
    @ObservationIgnored private var confirming: Task<Void, Never>?
    private static let confirmation = Duration.seconds(3)

    private init() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .AVRouteDetectorMultipleRoutesDetectedDidChange, object: detector,
                                            queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.read() }
        })
        #if os(macOS)
        let changes = [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification]
        #else
        let changes = [UIApplication.didBecomeActiveNotification, UIApplication.willResignActiveNotification]
        #endif
        for name in changes {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.update() }
            })
        }
        update()
    }

    private func update() {
        #if os(macOS)
        let on = NSApp?.isActive ?? false
        #else
        let on = UIApplication.shared.applicationState == .active
        #endif
        if detector.isRouteDetectionEnabled != on { detector.isRouteDetectionEnabled = on }
        // A device not yet confirmed is not, when detection stops: its taking back would go unheard.
        if on { read() } else { confirming?.cancel() }
    }

    private func read() {
        confirming?.cancel()
        guard detector.isRouteDetectionEnabled else { return }
        guard detector.multipleRoutesDetected else { return set(false) }
        confirming = Task { [weak self] in
            try? await Task.sleep(for: Self.confirmation)
            guard let self, !Task.isCancelled, detector.isRouteDetectionEnabled, detector.multipleRoutesDetected else { return }
            set(true)
        }
    }

    private func set(_ found: Bool) {
        guard found != available else { return }
        withAnimation(.easeOut(duration: 0.2)) { available = found }
    }
}

#if os(macOS)
private struct RoutePicker: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.isRoutePickerButtonBordered = false
        picker.setRoutePickerButtonColor(.secondaryLabelColor, for: .normal)
        picker.setRoutePickerButtonColor(.labelColor, for: .normalHighlighted)
        // Lime while the sound plays on an AirPlay device.
        picker.setRoutePickerButtonColor(NSColor(Theme.ink), for: .active)
        picker.setRoutePickerButtonColor(NSColor(Theme.ink).withAlphaComponent(0.7), for: .activeHighlighted)
        return picker
    }

    func updateNSView(_ picker: AVRoutePickerView, context: Context) {
        if picker.player !== player { picker.player = player }
    }
}
#else
private struct RoutePicker: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        // Its own AirPlay symbol is hidden: the headphones drawn over it show instead.
        picker.tintColor = .clear
        picker.activeTintColor = .clear
        return picker
    }

    func updateUIView(_ picker: AVRoutePickerView, context: Context) {}
}
#endif

struct VolumeSlider: View {
    @Environment(Player.self) private var player
    let width: CGFloat

    var body: some View {
        @Bindable var player = player
        HStack(spacing: 6) {
            Image(systemName: "speaker.fill").foregroundStyle(.secondary).font(.caption)
            Slider(value: $player.volume, in: 0...1).frame(width: width).controlSize(.small)
            Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary).font(.caption)
        }
        .help("Volume")
    }
}
