import SwiftUI

struct SettingsScreen: View {
    @Environment(AppModel.self) private var model
    @AppStorage(Preferences.videoByDefault) private var videoByDefault = false
    @AppStorage(Preferences.appearance) private var appearance = AppearanceMode.system
    @AppStorage(Preferences.crossfade) private var crossfade = 0.0
    @AppStorage(Preferences.resumeAtLaunch) private var resumeAtLaunch = false
    @State private var clearingHistory = false
    @State private var removingDownloads = false

    var body: some View {
        let downloads = Downloads.shared
        let manifest = downloads.manifest
        Form {
            Section {
                NavigationLink(value: SidebarItem.accounts) {
                    HStack(spacing: 12) {
                        AccountAvatar(size: 40)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Accounts")
                            Text(accounts).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Section("Appearance") {
                Picker("Mode", selection: $appearance) {
                    ForEach(AppearanceMode.allCases) { Text($0.label).tag($0) }
                }
            }

            Section {
                Toggle("Resume the last song when Unify opens", isOn: $resumeAtLaunch)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Overlap songs")
                        Spacer()
                        Text(crossfade == 0 ? "Off" : "\(Int(crossfade)) s").monospacedDigit().foregroundStyle(.secondary)
                    }
                    Slider(value: $crossfade, in: 0...12, step: 1)
                }
                Toggle("Show video by default for YouTube Music", isOn: $videoByDefault)
            } header: {
                Text("Playback")
            } footer: {
                Text("Overlapping fades each song out as the next one fades in, when a song ends by itself. A YouTube Music track with a music video loads it while playing, which uses much more data.")
            }

            Section {
                NavigationLink {
                    EqualizerScreen(equalizer: Equalizer.shared)
                } label: {
                    LabeledContent("Equalizer", value: Equalizer.shared.enabled ? (Equalizer.shared.preset?.name ?? "Custom") : "Off")
                }
            }

            Section {
                LabeledContent("Songs on this iPhone", value: manifest.tracks.isEmpty ? "None"
                    : "\(manifest.tracks.count) · \(ByteCountFormatter.string(fromByteCount: manifest.bytes, countStyle: .file))")
                if let paused = downloads.paused {
                    Button("Go On") { downloads.retry() }
                    Text(paused).font(.footnote).foregroundStyle(.secondary)
                }
                Button("Remove All Downloads…", role: .destructive) { removingDownloads = true }
                    .disabled(manifest.collections.isEmpty)
            } header: {
                Text("Downloads")
            } footer: {
                Text("Downloaded playlists play without a connection, and follow their playlist while you are online. Each playlist's page has a download button.")
            }

            Section {
                Button("Import Playlist from CSV…") { model.importingPlaylist = true }
                Button("Refresh Playlists") { Task { await model.refreshLibraries() } }
                    .disabled(model.loadingLibraries)
            } header: {
                Text("Library")
            } footer: {
                Text("On your Android phone, choose “Export as CSV” on a playlist, move the file to this iPhone and import it here.")
            }

            Section {
                LabeledContent("Order of the sections", value: model.sidebarSections == SidebarSection.allCases ? "Default" : "Your order")
                Button("Reset Order") { model.resetSidebarSections() }
                    .disabled(model.sidebarSections == SidebarSection.allCases)
            } header: {
                Text("Library Sections")
            } footer: {
                Text("Drag a section by its handle in the Library to move it, or touch and hold its title for a menu.")
            }

            Section {
                LabeledContent("Songs played", value: "\(model.history.plays.count)")
                Button("Clear History…", role: .destructive) { clearingHistory = true }
                    .disabled(model.history.plays.isEmpty)
            } header: {
                Text("Listening History")
            } footer: {
                Text("Kept on this iPhone only, to show what you played lately and most.")
            }

            Section("About") {
                LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                Button("Show Introduction") { model.showOnboarding() }
            }
        }
        .navigationTitle("Settings")
        .confirmationDialog("Clear your listening history?", isPresented: $clearingHistory, titleVisibility: .visible) {
            Button("Clear History", role: .destructive) { model.history.clear() }
        } message: {
            Text("Home forgets what you played. This cannot be undone.")
        }
        .confirmationDialog("Remove all downloads?", isPresented: $removingDownloads, titleVisibility: .visible) {
            Button("Remove All Downloads", role: .destructive) { downloads.removeAll() }
        } message: {
            Text("Every downloaded song is deleted from this iPhone. The playlists themselves stay.")
        }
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

/// The equalizer: on or off, a preset, and a slider for each band.
struct EqualizerScreen: View {
    @Bindable var equalizer: Equalizer

    var body: some View {
        Form {
            Section {
                Toggle("Equalizer", isOn: $equalizer.enabled)
                Picker("Preset", selection: Binding(get: { equalizer.preset?.name ?? "" }, set: { name in
                    if let preset = EqualizerPreset.all.first(where: { $0.name == name }) { equalizer.apply(preset) }
                })) {
                    ForEach(EqualizerPreset.all) { Text($0.name).tag($0.name) }
                    if equalizer.preset == nil { Text("Custom").tag("") }
                }
            }
            Section {
                HStack(alignment: .bottom, spacing: 0) {
                    ForEach(Equalizer.frequencies.indices, id: \.self) { band in
                        VStack(spacing: 6) {
                            Text(EqualizerSettingsRows.gainLabel(equalizer.gains[band]))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                            BandSlider(value: Binding(get: { equalizer.gains[band] }, set: { equalizer.setGain($0, band: band) }),
                                       label: EqualizerSettingsRows.frequencyLabel(Equalizer.frequencies[band]))
                            Text(EqualizerSettingsRows.frequencyLabel(Equalizer.frequencies[band]))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .padding(.vertical, 8)
                .opacity(equalizer.enabled ? 1 : 0.45)
                .disabled(!equalizer.enabled)
                Button("Set Every Band to 0 dB") { equalizer.apply(.flat) }
                    .disabled(equalizer.preset == .flat)
            } footer: {
                Text("Shapes everything Unify plays. SoundCloud tracks streamed over HLS are the exception: iOS lets no app process that stream, so download them to shape them too.")
            }
        }
        .navigationTitle("Equalizer")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Signing in and out of each service.
struct AccountsScreen: View {
    @Environment(AppModel.self) private var model
    @State private var signIn: WebSignIn?

    var body: some View {
        Form {
            Section {
                SpotifySignInRows(signIn: $signIn)
            } header: {
                Text("Spotify")
            } footer: {
                Text("Your library, playlists and search. Every track plays through its YouTube Music match.")
            }

            Section {
                if let account = model.youtubeAccount {
                    signedIn(name: account.name, detail: account.handle, photo: account.photoURL) {
                        Task { await model.signOutYouTube() }
                    }
                } else {
                    Button("Sign in with Google…") { signIn = .google }
                }
            } header: {
                Text("YouTube Music")
            } footer: {
                Text("Search and playback work without an account. Signing in adds your library playlists, and Unify uses your account to play the tracks YouTube refuses to play anonymously.")
            }

            Section {
                if let account = model.soundCloudAccount {
                    signedIn(name: account.name, detail: account.permalink, photo: account.photoURL) {
                        Task { await model.signOutSoundCloud() }
                    }
                } else {
                    Button("Sign in to SoundCloud…") { signIn = .soundCloud }
                }
            } header: {
                Text("SoundCloud")
            } footer: {
                Text("Search and playback work without an account. Signing in adds your likes, playlists and full Go+ streams.")
            }
        }
        .navigationTitle("Accounts")
        .sheet(item: $signIn) { SignInSheet(kind: $0) }
    }

    private func signedIn(name: String, detail: String, photo: URL?, signOut: @escaping () -> Void) -> some View {
        Group {
            HStack(spacing: 12) {
                AsyncImage(url: photo) { image in image.resizable() } placeholder: { Image(systemName: "person.crop.circle.fill").resizable() }
                    .frame(width: 36, height: 36)
                    .clipShape(Circle())
                VStack(alignment: .leading) {
                    Text(name)
                    if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary) }
                }
            }
            Button("Sign Out", role: .destructive, action: signOut)
        }
    }
}

/// Spotify's sign-in: through Google in a browser sheet, or with an email code or password.
struct SpotifySignInRows: View {
    @Environment(AppModel.self) private var model
    @Binding var signIn: WebSignIn?
    @State private var showManual = false
    @State private var email = ""
    @State private var usePassword = false
    @State private var username = ""
    @State private var password = ""
    @State private var code = ""

    var body: some View {
        if let user = model.spotifyUser {
            let profile = model.spotifyProfile?.username == user ? model.spotifyProfile : nil
            HStack(spacing: 12) {
                AsyncImage(url: profile?.imageURL) { image in
                    image.resizable().aspectRatio(contentMode: .fill)
                } placeholder: {
                    Image(systemName: "person.crop.circle.fill").resizable().foregroundStyle(.secondary)
                }
                .frame(width: 36, height: 36)
                .clipShape(Circle())
                Text(profile?.displayName ?? user)
            }
            Button("Sign Out", role: .destructive) { Task { await model.signOutSpotify() } }
        } else {
            switch model.spotifySignIn {
            case .awaitingCode(let length):
                Text("Spotify sent a \(length)-digit code to your email address.")
                TextField("Code", text: $code)
                    .textContentType(.oneTimeCode)
                    .keyboardType(.numberPad)
                    .onSubmit(submitCode)
                Button("Continue", action: submitCode).disabled(code.trimmed.isEmpty)
                Button("Cancel", role: .cancel) { model.cancelSpotifySignIn() }
            case .working:
                HStack {
                    ProgressView()
                    Text("Signing in…")
                }
            case .idle, .failed:
                if case .failed(let message) = model.spotifySignIn {
                    Text(message).foregroundStyle(.red)
                }
                Button("Continue with Google…") { signIn = .spotifyGoogle }
                Toggle("Use an email code or password instead", isOn: $showManual.animation())
                if showManual { manualSignIn }
            }
        }
    }

    @ViewBuilder
    private var manualSignIn: some View {
        Picker("Sign in with", selection: $usePassword) {
            Text("Email code").tag(false)
            Text("Password").tag(true)
        }
        .pickerStyle(.segmented)
        if usePassword {
            TextField("Email or username", text: $username)
                .textContentType(.username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("Password", text: $password).textContentType(.password)
            Button("Sign In") {
                model.signInSpotify(username: username.trimmed, password: password)
                password = ""
            }
            .disabled(username.trimmed.isEmpty || password.isEmpty)
        } else {
            TextField("Email address", text: $email)
                .textContentType(.emailAddress)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onSubmit(sendCode)
            Button("Send Code", action: sendCode).disabled(!email.contains("@"))
        }
    }

    private func sendCode() {
        guard email.contains("@") else { return }
        code = ""
        model.signInSpotify(email: email.trimmed)
    }

    private func submitCode() {
        guard !code.trimmed.isEmpty else { return }
        model.submitSpotifyCode(code)
        code = ""
    }
}

/// A service's own sign-in page, in a sheet. Unify never sees the password (see `WebSignIn`).
struct SignInSheet: View {
    let kind: WebSignIn

    var body: some View {
        NavigationStack {
            BrowserWindow(kind: kind)
                .navigationBarTitleDisplayMode(.inline)
        }
        .interactiveDismissDisabled()
    }
}
