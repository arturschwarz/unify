import SwiftUI

struct AccountsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 0) {
            PageHeader(title: "Account Settings", back: "Settings") { model.selection = .settings }
            form
        }
    }

    private var form: some View {
        SettingsPage {
            SettingsGroup(title: "Spotify", footer: "Opens a Spotify-linked Google sign-in in a browser window. Your library, playlists and search; every track plays through its YouTube Music match.") {
                SpotifyAccountSection()
            }

            SettingsGroup(title: "YouTube Music", footer: "Search and playback work without an account. Signing in adds your library playlists, and Unify uses your account to play the tracks YouTube refuses to play anonymously. Google may restrict accounts it sees used by other apps.") {
                if let account = model.youtubeAccount {
                    signedIn(name: account.name, detail: account.handle, photo: account.photoURL) {
                        Task { await model.signOutYouTube() }
                    }
                } else {
                    Button("Sign in with Google…") { openWindow(id: "login", value: WebSignIn.google) }
                }
            }

            SettingsGroup(title: "SoundCloud", footer: "Search and playback work without an account. Signing in adds your likes, playlists and full Go+ streams.") {
                if let account = model.soundCloudAccount {
                    signedIn(name: account.name, detail: account.permalink, photo: account.photoURL) {
                        Task { await model.signOutSoundCloud() }
                    }
                } else {
                    Button("Sign in to SoundCloud…") { openWindow(id: "login", value: WebSignIn.soundCloud) }
                }
            }
        }
    }

    private func signedIn(name: String, detail: String, photo: URL?, signOut: @escaping () -> Void) -> some View {
        HStack {
            AsyncImage(url: photo) { image in image.resizable() } placeholder: { Image(systemName: "person.crop.circle.fill").resizable() }
                .frame(width: 32, height: 32)
                .clipShape(Circle())
            VStack(alignment: .leading) {
                Text(name)
                if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            Button("Sign Out", action: signOut)
        }
    }
}

private struct SpotifyAccountSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var showManual = false
    @State private var email = ""
    @State private var usePassword = false
    @State private var username = ""
    @State private var password = ""
    @State private var code = ""

    var body: some View {
        if let user = model.spotifyUser {
            let profile = model.spotifyProfile?.username == user ? model.spotifyProfile : nil
            HStack {
                AsyncImage(url: profile?.imageURL) { image in
                    image.resizable().aspectRatio(contentMode: .fill)
                } placeholder: {
                    Image(systemName: "person.crop.circle.fill").resizable().foregroundStyle(.secondary)
                }
                .frame(width: 32, height: 32)
                .clipShape(Circle())
                Text(profile?.displayName ?? user)
                    .help("Spotify username: \(user)")
                Spacer()
                Button("Sign Out") { Task { await model.signOutSpotify() } }
            }
        } else {
            switch model.spotifySignIn {
            case .awaitingCode(let length):
                Text("Spotify sent a \(length)-digit code to your email address.")
                HStack {
                    TextField("Code", text: $code)
                        .textContentType(.oneTimeCode)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(submitCode)
                    Button("Continue", action: submitCode).disabled(code.trimmed.isEmpty)
                    Button("Cancel") { model.cancelSpotifySignIn() }
                }
            case .working:
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Signing in…")
                }
            case .idle, .failed:
                if case .failed(let message) = model.spotifySignIn {
                    Text(message).foregroundStyle(.red)
                }
                Button("Continue with Google…") { openWindow(id: "login", value: WebSignIn.spotifyGoogle) }
                SettingsToggle("Sign in with an email code or password instead", isOn: $showManual.animation())
                if showManual {
                    manualSignIn
                }
            }
        }
    }

    @ViewBuilder
    private var manualSignIn: some View {
                SettingsRow(label: "Sign in with") {
                    Picker("Sign in with", selection: $usePassword) {
                        Text("Email code").tag(false)
                        Text("Password").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
                if usePassword {
                    TextField("Email or username", text: $username).textContentType(.username)
                        .textFieldStyle(.roundedBorder)
                    SecureField("Password", text: $password).textContentType(.password)
                        .textFieldStyle(.roundedBorder)
                    Button("Sign In") {
                        model.signInSpotify(username: username.trimmed, password: password)
                        password = ""
                    }
                    .disabled(username.trimmed.isEmpty || password.isEmpty)
                } else {
                    TextField("Email address", text: $email).textContentType(.emailAddress).onSubmit(sendCode)
                        .textFieldStyle(.roundedBorder)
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
