import SwiftUI

/// The mini player along the bottom of the window. Its expand button opens the large player.
struct PlayerBar: View {
    @Environment(Player.self) private var player
    let expand: () -> Void

    var body: some View {
        HStack(spacing: 20) {
            HStack(spacing: 12) {
                Artwork(url: player.current?.imageURL, size: 52)
                VStack(alignment: .leading, spacing: 3) {
                    Text(player.current?.title ?? "Not playing").font(.headline).lineLimit(1)
                    NowPlayingSubtitle(font: .subheadline)
                }
            }
            .frame(minWidth: 220, maxWidth: 340, alignment: .leading)

            VStack(spacing: 6) {
                TransportControls(scale: 1, showsModes: true)
                PlaybackScrubber(compact: true)
            }
            .frame(minWidth: 240, maxWidth: 640)
            .frame(maxWidth: .infinity)

            HStack(spacing: 12) {
                VolumeSlider(width: 110)
                NowPlayingToggle(opens: true, action: expand)
                    .help("Show Now Playing")
                .disabled(player.current == nil)
            }
            .frame(minWidth: 180, maxWidth: 340, alignment: .trailing)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .background(Theme.raised)
        .overlay(alignment: .top) { Divider() }
    }
}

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

/// The artist and service of the current track, or the player's error in red.
struct NowPlayingSubtitle: View {
    @Environment(Player.self) private var player
    let font: Font

    var body: some View {
        // A local file may have no artist: then only where it comes from.
        Text(player.message ?? player.current.map { [$0.subtitle, $0.source.label].filter { !$0.isEmpty }.joined(separator: " · ") } ?? "")
            .font(font)
            .foregroundStyle(player.message == nil ? Color.secondary : Color.red)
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
        let slider = Slider(value: Binding(get: { shown }, set: { value in
            dragged = value
            if !editing { seek() }
        }), in: 0...max(player.duration, 1)) { isEditing in
            editing = isEditing
            if !isEditing { seek() }
        }
        .controlSize(compact ? .small : .regular)
        .disabled(player.current == nil)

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
