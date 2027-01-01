import AVKit
import SwiftUI

/// The mini player along the bottom of the window. Its expand button opens the large player.
struct PlayerBar: View {
    @Environment(Player.self) private var player
    @Environment(AppModel.self) private var model
    let expand: () -> Void

    var body: some View {
        HStack(spacing: 20) {
            HStack(spacing: 12) {
                Artwork(url: player.current?.imageURL, size: 52)
                VStack(alignment: .leading, spacing: 3) {
                    Text(player.current?.title ?? "Not playing").font(.headline).lineLimit(1)
                    NowPlayingSubtitle(model: model, font: .subheadline)
                }
                if let current = player.current { LikeButton(model: model, music: current, size: 14) }
            }
            .frame(minWidth: 220, maxWidth: 340, alignment: .leading)

            VStack(spacing: 6) {
                TransportControls(scale: 1, showsModes: true)
                PlaybackScrubber(compact: true)
            }
            .frame(minWidth: 240, maxWidth: 640)
            .frame(maxWidth: .infinity)

            HStack(spacing: 12) {
                AirPlayButton()
                OutputButton()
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

/// Chooses the device Unify plays through: the Mac's own choice, or the built-in speakers,
/// headphones or any other output, for Unify alone, or a Sonos room. Grey while it follows the Mac,
/// lime otherwise.
struct OutputButton: View {
    @Environment(Player.self) private var player
    var size: CGFloat = 22

    var body: some View {
        let outputs = AudioOutputs.shared
        let mac = outputs.devices.first { $0.id == outputs.systemDefault }
        let current = player.outputDevice.flatMap { id in outputs.devices.first { $0.id == id } } ?? mac
        let room = player.sonosRoom
        let name = room?.name ?? current?.name
        Menu {
            Toggle(mac.map { "Same as the Mac (\($0.name))" } ?? "Same as the Mac", isOn: Binding(
                get: { room == nil && player.outputDevice == nil },
                set: { if $0 { choose(nil) } }
            ))
            Divider()
            ForEach(outputs.devices) { device in
                Toggle(isOn: Binding(
                    get: { room == nil && player.outputDevice == device.id },
                    set: { if $0 { choose(device.id) } }
                )) {
                    Label(device.name, systemImage: device.symbol)
                }
            }
            SonosRoomChoices()
        } label: {
            Image(systemName: room != nil ? "hifispeaker.2" : current?.symbol ?? "speaker.wave.2")
                .font(.system(size: size * 0.6, weight: .medium))
                .foregroundStyle(room == nil && player.outputDevice == nil ? Color.secondary : Theme.ink)
                .frame(width: size, height: size)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Play Through: \(name ?? "the Mac’s output")")
        .accessibilityLabel("Play Through")
        .accessibilityValue(name ?? "")
    }

    private func choose(_ device: String?) {
        player.outputDevice = device
        player.play(on: nil)
    }
}
