import SwiftUI

/// Chooses the playlist that songs go to, or makes a new one on this Mac with them. Songs of one
/// service can also go to the listener's own playlists there: Spotify, YouTube Music or SoundCloud.
struct AddToPlaylistView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let addition: PlaylistAddition

    /// The playlist the songs just went to: it is ticked for a moment before the sheet closes.
    @State private var addedTo: String?
    /// The service playlist the songs are being sent to.
    @State private var sending: String?
    @State private var failure: String?
    /// The YouTube Music playlists the songs can go to, once YouTube Music has listed them.
    @State private var youtubeChoices: [(playlist: Music, containsAll: Bool)]?
    @State private var youtubeError: String?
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
                    if service != nil { sectionTitle("On This \(deviceName)") }
                    newPlaylistRow
                    ForEach(model.local.all) { playlist in
                        playlistRow(playlist)
                    }
                    if model.local.all.isEmpty {
                        Text("No playlists on this \(deviceName) yet.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 16)
                    }
                    if let service {
                        sectionTitle(service.label).padding(.top, 10)
                        serviceRows(service)
                    }
                }
                .padding(10)
            }
            .frame(minHeight: 140, maxHeight: 420)
            Divider()
            HStack {
                if let failure {
                    Text(failure)
                        .font(.callout)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(16)
        }
        #if os(macOS)
        .frame(width: 400)
        #endif
        .disabled(addedTo != nil || sending != nil)
        .task {
            guard service == .youtubeMusic else { return }
            do {
                youtubeChoices = try await model.youtubePlaylistChoices(for: addition.tracks)
            } catch {
                youtubeError = error.localizedDescription
            }
        }
    }

    /// The service whose playlists can take the songs: the one they all come from, when it is signed in.
    private var service: MusicSource? {
        if model.canAddToSpotify(addition.tracks) { return .spotify }
        if model.canAddToYouTube(addition.tracks) { return .youtubeMusic }
        if model.canAddToSoundCloud(addition.tracks) { return .soundCloud }
        return nil
    }

    @ViewBuilder
    private func serviceRows(_ service: MusicSource) -> some View {
        switch service {
        case .spotify:
            ForEach(model.editableSpotifyPlaylists) { playlist in
                remoteRow(playlist, detail: playlist.subtitle, alreadyIn: knownToHoldAll(playlist)) {
                    try await model.addToSpotifyPlaylist($0, playlist: playlist)
                }
            }
            if model.editableSpotifyPlaylists.isEmpty { emptyNote("You have no Spotify playlists of your own.") }
        case .youtubeMusic:
            if let youtubeChoices {
                ForEach(youtubeChoices, id: \.playlist.id) { choice in
                    remoteRow(choice.playlist, detail: choice.playlist.subtitle, alreadyIn: choice.containsAll) {
                        try await model.addToYouTubePlaylist($0, playlist: choice.playlist)
                    }
                }
                if youtubeChoices.isEmpty { emptyNote("You have no YouTube Music playlists of your own.") }
            } else if let youtubeError {
                emptyNote(youtubeError)
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(.vertical, 16)
            }
        case .soundCloud:
            ForEach(model.editableSoundCloudPlaylists) { playlist in
                remoteRow(playlist, detail: playlist.note, alreadyIn: knownToHoldAll(playlist)) {
                    try await model.addToSoundCloudPlaylist($0, playlist: playlist)
                }
            }
            if model.editableSoundCloudPlaylists.isEmpty { emptyNote("You have no SoundCloud playlists of your own.") }
        case .local, .file:
            EmptyView()
        }
    }

    private func emptyNote(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
    }

    /// Whether [playlist] has every song already. Known only for a list read this session; otherwise
    /// the songs are simply added.
    private func knownToHoldAll(_ playlist: Music) -> Bool {
        guard let list = model.cachedList(for: .playlist(playlist)) else { return false }
        let ids = Set(list.tracks.map(\.id))
        return addition.tracks.allSatisfy { ids.contains($0.id) }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 6)
            .padding(.bottom, 2)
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

    /// A playlist of a service, with [detail] under its name (how many songs it has, where known).
    private func remoteRow(_ playlist: Music, detail: String, alreadyIn: Bool,
                           add: @escaping ([Music]) async throws -> Void) -> some View {
        let ticked = addedTo == playlist.id || alreadyIn
        return Button { send(to: playlist, add) } label: {
            HStack(spacing: 12) {
                CoverArt(urls: model.cover(for: playlist), size: Self.artworkSize)
                VStack(alignment: .leading, spacing: 2) {
                    Text(playlist.title).lineLimit(1)
                    let shown = alreadyIn && addedTo != playlist.id ? "Already added" : detail
                    if !shown.isEmpty {
                        Text(shown).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if sending == playlist.id {
                    ProgressView().controlSize(.small)
                } else if ticked {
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

    private func send(to playlist: Music, _ add: @escaping ([Music]) async throws -> Void) {
        sending = playlist.id
        failure = nil
        Task {
            do {
                try await add(addition.tracks)
                sending = nil
                finish(with: playlist.id)
            } catch {
                sending = nil
                failure = error.localizedDescription
            }
        }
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
