import SwiftUI

/// The introduction at the first launch: what Unify is, then the sign-ins, which can be skipped.
struct OnboardingScreen: View {
    @Environment(AppModel.self) private var model
    @State private var page = 0
    @State private var signIn: WebSignIn?
    /// Whether the ways to sign in to Spotify are offered, and the one chosen without Google.
    @State private var choosingSpotify = false
    @State private var spotifyMethod: SpotifyOtherSignIn.Method?
    /// The way chosen in the bottom sheet, taken once the sheet has gone.
    @State private var spotifyChoice: SpotifySignInChoices.Choice?

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $page) {
                welcome.tag(0)
                features.tag(1)
                accounts.tag(2)
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            .indexViewStyle(.page(backgroundDisplayMode: .always))
            Button {
                if page < 2 {
                    withAnimation { page += 1 }
                } else {
                    model.finishOnboarding()
                }
            } label: {
                Text(page < 2 ? "Continue" : model.hasAccount ? "Start Listening" : "Not Now")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(AccentButtonStyle())
            .padding(.horizontal, 24)
            .padding(.bottom, 12)
        }
        .background(Theme.background.ignoresSafeArea())
        .sheet(item: $signIn) { SignInSheet(kind: $0) }
        .sheet(isPresented: $choosingSpotify, onDismiss: takeSpotifyChoice) {
            SpotifySignInChoices { choice in
                spotifyChoice = choice
                choosingSpotify = false
            }
        }
    }

    private var welcome: some View {
        VStack(spacing: 24) {
            Image("Logo")
                .resizable()
                .frame(width: 128, height: 128)
                .clipShape(RoundedRectangle(cornerRadius: 28))
                .shadow(color: Theme.accent.opacity(0.35), radius: 30)
            VStack(spacing: 10) {
                Text("Welcome to Unify").font(.largeTitle.bold())
                Text("All your music. One app.").font(.title3).foregroundStyle(Theme.ink)
                Text("Your playlists and likes from Spotify, YouTube Music and SoundCloud, side by side with the music on your iPhone.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .padding(.top, 6)
            }
        }
        .padding(.horizontal, 28)
    }

    /// One sheet at a time: Google's page opens once the sheet of choices has gone.
    private func takeSpotifyChoice() {
        guard let choice = spotifyChoice else { return }
        spotifyChoice = nil
        switch choice {
        case .google: signIn = .spotifyGoogle
        case .code: withAnimation(.smooth(duration: 0.25)) { spotifyMethod = .code }
        case .password: withAnimation(.smooth(duration: 0.25)) { spotifyMethod = .password }
        }
    }

    private static let featureList: [(symbol: String, title: String, text: String)] = [
        ("magnifyingglass", "One search", "Find songs on every service and on your iPhone at once."),
        ("sparkles", "A Home that knows you", "Your top artists, what's on repeat and new music from the artists you love."),
        ("arrow.down.circle.fill", "Listen offline", "Download any playlist and take it with you."),
        ("slider.vertical.3", "Sound your way", "A ten-band equalizer and smooth transitions between songs."),
        ("play.rectangle.fill", "Music videos", "Switch a song to its music video with one tap."),
        ("lock.fill", "Private by design", "Your history and playlists stay on this iPhone."),
    ]

    private var features: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text("Made for listening").font(.largeTitle.bold()).padding(.top, 40)
                ForEach(Self.featureList, id: \.title) { feature in
                    HStack(alignment: .top, spacing: 16) {
                        Image(systemName: feature.symbol)
                            .font(.title2)
                            .foregroundStyle(Theme.ink)
                            .frame(width: 34)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(feature.title).font(.headline)
                            Text(feature.text).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 60)
        }
    }

    private var accounts: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Bring your music along").font(.largeTitle.bold()).padding(.top, 40)
                Text("Sign in to see your playlists and likes. It's optional: YouTube Music and SoundCloud search and play without an account, and you can sign in any time in Settings.")
                    .foregroundStyle(.secondary)
                let spotifyName = model.spotifyUser.map { model.spotifyProfile?.displayName ?? $0 }
                card(.spotify, text: "Your playlists, Liked Songs and mixes made for you.",
                     signedInAs: spotifyName) { choosingSpotify = true } extra: {
                    if spotifyName == nil { SpotifyOtherSignIn(method: $spotifyMethod) }
                }
                card(.youtubeMusic, text: "Your library, Liked Music and suggestions picked for you.",
                     signedInAs: model.youtubeAccount?.name) { signIn = .google }
                card(.soundCloud, text: "Your likes, playlists and full Go+ streams.",
                     signedInAs: model.soundCloudAccount?.name) { signIn = .soundCloud }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 60)
        }
    }

    /// A service to sign in to: what signing in brings and a button for its sign-in page, or who is
    /// signed in. [extra] goes under it.
    private func card<Extra: View>(_ source: MusicSource, text: String, signedInAs: String?,
                                   connect: @escaping () -> Void, @ViewBuilder extra: () -> Extra = { EmptyView() }) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                SourceIcon(source: source, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(source.label).font(.headline)
                    Text(signedInAs.map { "Signed in as \($0)" } ?? text)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if signedInAs != nil {
                    Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(Theme.ink)
                        .accessibilityLabel("Connected")
                } else {
                    Button("Sign In", action: connect)
                        .buttonStyle(.bordered)
                        .accessibilityLabel("Sign in to \(source.label)")
                }
            }
            extra()
        }
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
    }
}

/// Spotify's sign-ins without Google: a code sent to the email address, or the password, once one is
/// chosen in the card's Sign In menu. The code field shows by itself once Spotify has sent a code.
struct SpotifyOtherSignIn: View {
    enum Method { case code, password }

    @Environment(AppModel.self) private var model
    @Binding var method: Method?
    @State private var email = ""
    @State private var username = ""
    @State private var password = ""
    @State private var code = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if case .failed(let message) = model.spotifySignIn {
                Text(message).font(.footnote).foregroundStyle(.red)
            }
            if case .awaitingCode(let length) = model.spotifySignIn {
                codeEntry(length: length)
            } else if model.spotifySignIn == .working {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Signing in…").foregroundStyle(.secondary)
                }
            } else if let method {
                form(method)
            }
        }
        .textFieldStyle(.roundedBorder)
    }

    @ViewBuilder
    private func form(_ chosen: Method) -> some View {
        Picker("Sign in with", selection: Binding(get: { chosen }, set: { method = $0 })) {
            Text("Email code").tag(Method.code)
            Text("Password").tag(Method.password)
        }
        .pickerStyle(.segmented)
        if chosen == .password {
            TextField("Email or username", text: $username)
                .textContentType(.username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("Password", text: $password)
                .textContentType(.password)
                .onSubmit(signIn)
            Button("Sign In", action: signIn)
                .buttonStyle(.bordered)
                .disabled(username.trimmed.isEmpty || password.isEmpty)
        } else {
            TextField("Email address", text: $email)
                .textContentType(.emailAddress)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.send)
                .onSubmit(sendCode)
            Button("Send Code", action: sendCode)
                .buttonStyle(.bordered)
                .disabled(!email.contains("@"))
        }
    }

    private func codeEntry(length: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Spotify sent a \(length)-digit code to \(email.isEmpty ? "your email address" : email).")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            TextField("Code", text: $code)
                .textContentType(.oneTimeCode)
                .keyboardType(.numberPad)
                .onSubmit(submitCode)
            HStack {
                Button("Continue", action: submitCode)
                    .buttonStyle(.bordered)
                    .disabled(code.trimmed.isEmpty)
                Button("Cancel") { model.cancelSpotifySignIn() }
            }
        }
    }

    private func sendCode() {
        guard email.contains("@") else { return }
        code = ""
        model.signInSpotify(email: email.trimmed)
    }

    private func signIn() {
        guard !username.trimmed.isEmpty, !password.isEmpty else { return }
        model.signInSpotify(username: username.trimmed, password: password)
        password = ""
    }

    private func submitCode() {
        guard !code.trimmed.isEmpty else { return }
        model.submitSpotifyCode(code)
        code = ""
    }
}

/// The ways to sign in to Spotify, in a sheet from the bottom of the screen.
struct SpotifySignInChoices: View {
    enum Choice { case google, code, password }

    let choose: (Choice) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Sign in to Spotify").font(.title3.bold())
                Text("Choose how you sign in. Unify never sees your Google password.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            VStack(spacing: 10) {
                row("Continue with Google", detail: "Spotify’s own Google sign-in page", symbol: "globe") { choose(.google) }
                row("Email Code", detail: "Spotify sends a code to your email address", symbol: "envelope") { choose(.code) }
                row("Password", detail: "Your email or username and password", symbol: "key") { choose(.password) }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 24)
        .frame(maxHeight: .infinity, alignment: .top)
        .presentationDetents([.height(360)])
        .presentationDragIndicator(.visible)
    }

    private func row(_ title: String, detail: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: symbol)
                    .font(.title3)
                    .foregroundStyle(Theme.ink)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline).foregroundStyle(Theme.text)
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(14)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
            .contentShape(RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityHint(detail)
    }
}
