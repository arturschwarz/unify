import SwiftUI

/// The title of a settings page, lined up with its form, with a way back when it has a parent.
struct PageHeader: View {
    let title: String
    var back: String?
    var goBack: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let back {
                Button(action: goBack) {
                    Label(back, systemImage: "chevron.backward")
                }
                .buttonStyle(.borderless)
                .keyboardShortcut("[", modifiers: [.command])
            }
            Text(title).font(.largeTitle.bold())
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .frame(maxWidth: 680, alignment: .leading)
        .frame(maxWidth: .infinity)
    }
}

/// What the header's account button opens: the app's settings, with Account Settings among them.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(Preferences.videoByDefault) private var videoByDefault = false
    @State private var clearingHistory = false

    var body: some View {
        VStack(spacing: 0) {
            PageHeader(title: "Settings")
            form
        }
        .confirmationDialog("Clear your listening history?", isPresented: $clearingHistory) {
            Button("Clear History", role: .destructive) { model.history.clear() }
        } message: {
            Text("The Home page forgets what you played. This cannot be undone.")
        }
    }

    private var form: some View {
        Form {
            Section("Account") {
                Button { model.open(.accounts) } label: {
                    HStack(spacing: 12) {
                        AccountAvatar(size: 32)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Account Settings")
                            Text(accounts).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.forward").foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            Section {
                Toggle("Show video by default for YouTube Music", isOn: $videoByDefault)
            } header: {
                Text("Playback")
            } footer: {
                Text("A YouTube Music track with a music video loads it while playing, so the full screen player opens on the video. This uses much more data, even if you never open the player. When off, the button on the cover shows the video.")
            }

            Section {
                LabeledContent("Playlist from a CSV file") {
                    Button("Import…") { model.importingPlaylist = true }
                }
                LabeledContent("Playlists of your accounts") {
                    Button("Refresh") { Task { await model.refreshLibraries() } }
                        .disabled(model.loadingLibraries)
                }
            } header: {
                Text("Library")
            } footer: {
                Text("On your phone, choose “Export as CSV” on a playlist, move the file to this Mac and import it here.")
            }

            Section {
                LabeledContent("Songs played", value: "\(model.history.plays.count)")
                LabeledContent("Home page rankings") {
                    Button("Clear History…", role: .destructive) { clearingHistory = true }
                        .disabled(model.history.plays.isEmpty)
                }
            } header: {
                Text("Listening History")
            } footer: {
                Text("Kept on this Mac only, to show what you played lately and most.")
            }

            Section("About") {
                LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: 680)
        .frame(maxWidth: .infinity)
    }

    private var accounts: String {
        let connected = [
            model.spotifyUser != nil ? "Spotify" : nil,
            model.youtubeAccount != nil ? "YouTube Music" : nil,
            model.soundCloudAccount != nil ? "SoundCloud" : nil,
        ].compactMap { $0 }
        return connected.isEmpty ? "Sign in to Spotify, YouTube Music or SoundCloud" : connected.joined(separator: ", ")
    }
}
