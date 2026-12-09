import SwiftUI

/// Chooses the local playlist that songs go to, or makes a new one with them. Only playlists on this
/// Mac are listed: those of the services are read, not changed.
struct AddToPlaylistView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let addition: PlaylistAddition

    /// The playlist the songs just went to: it is ticked for a moment before the sheet closes.
    @State private var addedTo: String?
    @State private var naming = false
    @State private var newName = ""
    @FocusState private var nameFocused: Bool

    private static let artworkSize: CGFloat = 40

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Add to Playlist").font(.title2.bold())
                Text(subject).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(20)
            Divider()
            ScrollView {
                VStack(spacing: 2) {
                    newPlaylistRow
                    ForEach(model.local.all) { playlist in
                        playlistRow(playlist)
                    }
                    if model.local.all.isEmpty {
                        Text("No playlists on this Mac yet.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 16)
                    }
                }
                .padding(10)
            }
            .frame(minHeight: 140, maxHeight: 380)
            Divider()
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(16)
        }
        .frame(width: 400)
        .disabled(addedTo != nil)
    }

    /// The song's title and artist, or how many songs there are.
    private var subject: String {
        if addition.tracks.count == 1, let track = addition.tracks.first {
            return track.subtitle.isEmpty ? "“\(track.title)”" : "“\(track.title)” by \(track.subtitle)"
        }
        return formatSongCount(addition.tracks.count)
    }

    @ViewBuilder
    private var newPlaylistRow: some View {
        if naming {
            HStack(spacing: 12) {
                SymbolTile(symbol: "plus", colors: [Theme.accent, Theme.accentDeep], size: Self.artworkSize, glyph: Theme.onAccent)
                TextField("Playlist Name", text: $newName)
                    .textFieldStyle(.roundedBorder)
                    .focused($nameFocused)
                    .onSubmit(create)
                Button("Create", action: create)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(6)
        } else {
            Button {
                naming = true
                nameFocused = true
            } label: {
                HStack(spacing: 12) {
                    SymbolTile(symbol: "plus", colors: [Theme.accent, Theme.accentDeep], size: Self.artworkSize, glyph: Theme.onAccent)
                    Text("New Playlist…")
                    Spacer(minLength: 0)
                }
            }
            .buttonStyle(ChoiceRowStyle())
        }
    }

    private func playlistRow(_ playlist: LocalPlaylist) -> some View {
        let alreadyIn = !addition.tracks.isEmpty && addition.tracks.allSatisfy(playlist.contains)
        let ticked = addedTo == playlist.id || alreadyIn
        return Button { add(to: playlist) } label: {
            HStack(spacing: 12) {
                CoverArt(urls: model.cover(for: playlist.music), size: Self.artworkSize)
                VStack(alignment: .leading, spacing: 2) {
                    Text(playlist.name).lineLimit(1)
                    Text(alreadyIn && addedTo != playlist.id ? "Already added" : formatSongCount(playlist.tracks.count))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if ticked {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.tint)
                        .transition(.scale.combined(with: .opacity))
                }
            }
        }
        .buttonStyle(ChoiceRowStyle())
        .disabled(alreadyIn && addedTo != playlist.id)
    }

    private func add(to playlist: LocalPlaylist) {
        model.local.add(addition.tracks, to: playlist.id)
        finish(with: playlist.id)
    }

    private func create() {
        let playlist = model.createLocalPlaylist(named: newName, tracks: addition.tracks, opening: false)
        finish(with: playlist.id)
    }

    /// Ticks the playlist, then closes the sheet.
    private func finish(with id: String) {
        withAnimation(.spring(duration: 0.3)) { addedTo = id }
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            dismiss()
        }
    }
}

/// A full-width choice in a list: a tint while the pointer is over it, deeper and a little smaller
/// while it is pressed, faded when it cannot be chosen.
struct ChoiceRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ChoiceRow(configuration: configuration)
    }

    private struct ChoiceRow: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovered = false

        var body: some View {
            configuration.label
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.primary.opacity(configuration.isPressed ? 0.16 : hovered && isEnabled ? 0.07 : 0))
                )
                .contentShape(RoundedRectangle(cornerRadius: 8))
                .scaleEffect(configuration.isPressed ? 0.98 : 1)
                .opacity(isEnabled ? 1 : 0.55)
                .onHover { hovered = $0 }
                .animation(.easeOut(duration: 0.12), value: hovered)
                .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
        }
    }
}
