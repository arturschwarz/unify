import AppKit
import SwiftUI

/// The introduction shown at the very first launch, over the whole window: a welcome, what Unify
/// brings together, what it does, then the services to sign in to. Signing in is optional, and the
/// introduction can be skipped straight to the sign-ins. A two-finger swipe on the trackpad turns the
/// pages too, one per swipe.
struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    @State private var step: Step
    @State private var swipes = PageSwipes()
    /// Whether the last move went forward, so the pages slide the way the user is going.
    @State private var forward = true

    init(step: Step = .welcome) {
        _step = State(initialValue: step)
    }

    enum Step: Int, CaseIterable {
        case welcome, library, features, accounts
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            ZStack {
                CenteredScroll { page(step) }
                    .id(step)
                    .transition(.asymmetric(
                        insertion: .move(edge: forward ? .trailing : .leading).combined(with: .opacity),
                        removal: .move(edge: forward ? .leading : .trailing).combined(with: .opacity)))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            bottomBar
        }
        .background(Theme.background)
        .background(alignment: .top) { glow }
        .onAppear { swipes.start { turn(by: $0) } }
        .onDisappear { swipes.stop() }
    }

    // MARK: Pages

    @ViewBuilder
    private func page(_ step: Step) -> some View {
        switch step {
        case .welcome: WelcomePage()
        case .library: LibraryPage()
        case .features: FeaturesPage()
        case .accounts: AccountsPage()
        }
    }

    /// A soft lime light behind the top of the page.
    private var glow: some View {
        RadialGradient(colors: [Theme.accent.opacity(0.16), .clear], center: .top, startRadius: 0, endRadius: 520)
            .frame(height: 520)
            .allowsHitTesting(false)
    }

    // MARK: Navigation

    private var topBar: some View {
        HStack {
            Spacer()
            if step != .accounts {
                Button("Skip Intro") { go(to: .accounts) }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(height: 28)
        .padding(.horizontal, 24)
        .padding(.top, 12)
    }

    private var bottomBar: some View {
        ZStack {
            PageDots(count: Step.allCases.count, current: step.rawValue)
            HStack {
                if step != .welcome {
                    Button("Back") { go(to: Step(rawValue: step.rawValue - 1) ?? .welcome) }
                        .buttonStyle(.borderless)
                        // Not on the sign-ins, where Escape belongs to the fields being typed in.
                        .keyboardShortcut(step == .accounts ? nil : .cancelAction)
                }
                Spacer()
                primaryButton
            }
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 24)
        .padding(.top, 8)
    }

    @ViewBuilder
    private var primaryButton: some View {
        switch step {
        case .welcome:
            Button("Get Started") { go(to: .library) }
                .buttonStyle(AccentButtonStyle())
                .keyboardShortcut(.defaultAction)
        case .library, .features:
            Button("Continue") { go(to: Step(rawValue: step.rawValue + 1) ?? .accounts) }
                .buttonStyle(AccentButtonStyle())
                .keyboardShortcut(.defaultAction)
        // No Return shortcut here: Return in the Spotify fields must not leave the introduction.
        case .accounts:
            if model.hasAccount {
                Button("Start Listening") { finish() }
                    .buttonStyle(AccentButtonStyle())
            } else {
                Button("Skip for Now") { finish() }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
            }
        }
    }

    /// A swipe moves a page either way; it does not finish the introduction past the sign-ins.
    private func turn(by pages: Int) {
        guard let next = Step(rawValue: step.rawValue + pages) else { return }
        go(to: next)
    }

    private func go(to next: Step) {
        forward = next.rawValue > step.rawValue
        withAnimation(.smooth(duration: 0.35)) { step = next }
    }

    private func finish() {
        withAnimation(.smooth(duration: 0.35)) { model.finishOnboarding() }
    }
}

/// Two-finger swipes across the trackpad, one page each: the fingers moving left go on, as pages are
/// swiped in Safari, and moving right go back, whichever way the system scrolls. Only a swipe mostly
/// sideways counts, so a page taller than the window still scrolls; the scrolling is not taken from it.
@MainActor
final class PageSwipes {
    private var monitor: Any?
    /// How far the fingers went sideways in this swipe, to the right positive.
    private var travel: CGFloat = 0
    /// The swipe turned its page: the rest of it turns no more.
    private var turned = false

    static let distance: CGFloat = 50

    func start(_ turn: @escaping (Int) -> Void) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            MainActor.assumeIsolated {
                if let pages = self?.pages(for: event) { turn(pages) }
            }
            return event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    /// The page step [event] completes: +1 on, -1 back, nil for none.
    private func pages(for event: NSEvent) -> Int? {
        // A mouse wheel and the glide after the fingers lift are not swipes.
        guard event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty else { return nil }
        if event.phase.contains(.began) { begin() }
        let fingersRight = event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX
        return step(fingersRight: fingersRight, down: event.scrollingDeltaY)
    }

    /// Adds one movement of the fingers to the swipe under way.
    func step(fingersRight: CGFloat, down: CGFloat) -> Int? {
        guard !turned, abs(fingersRight) > abs(down) else { return nil }
        travel += fingersRight
        guard abs(travel) >= Self.distance else { return nil }
        turned = true
        return travel < 0 ? 1 : -1
    }

    /// A new swipe starts.
    func begin() {
        travel = 0
        turned = false
    }
}

/// A page centred in the space it has, scrolling when it is taller than that.
private struct CenteredScroll<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                content
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}

/// Where the introduction is: one dot per page, the current one a longer lime bar.
private struct PageDots: View {
    let count: Int
    let current: Int

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<count, id: \.self) { index in
                Capsule()
                    .fill(index == current ? Theme.ink : Theme.text.opacity(0.2))
                    .frame(width: index == current ? 22 : 7, height: 7)
            }
        }
        .animation(.smooth(duration: 0.3), value: current)
        .accessibilityElement()
        .accessibilityLabel("Page \(current + 1) of \(count)")
    }
}

/// A page's title and the sentence under it, centred.
private struct PageTitle: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(spacing: 10) {
            Text(title)
                .font(.system(size: 34, weight: .bold))
            Text(subtitle)
                .font(.title3)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 560)
        }
    }
}

// MARK: - Welcome

private struct WelcomePage: View {
    @State private var shown = false

    var body: some View {
        VStack(spacing: 28) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 148, height: 148)
                .shadow(color: Theme.accent.opacity(0.35), radius: 40)
                .scaleEffect(shown ? 1 : 0.85)
                .opacity(shown ? 1 : 0)
            VStack(spacing: 12) {
                Text("Welcome to Unify")
                    .font(.system(size: 44, weight: .bold))
                Text("All your music. One Mac app.")
                    .font(.title2)
                    .foregroundStyle(Theme.ink)
            }
            .offset(y: shown ? 0 : 12)
            .opacity(shown ? 1 : 0)
        }
        .padding(.horizontal, 40)
        .onAppear {
            withAnimation(.spring(duration: 0.8, bounce: 0.3).delay(0.1)) { shown = true }
        }
    }
}

// MARK: - One library

private struct LibraryPage: View {
    var body: some View {
        VStack(spacing: 36) {
            PageTitle(title: "One library, every service",
                      subtitle: "Your playlists and likes from Spotify, YouTube Music and SoundCloud, side by side with the music on your Mac. Search them all at once and mix them in playlists of your own.")
            HStack(spacing: 16) {
                ForEach(StreamingService.allCases, id: \.self) { service in
                    ServiceTile(name: service.name) { ServiceLogo(service: service, size: 56) }
                }
                ServiceTile(name: "Your Mac") {
                    Image(systemName: "music.note.house.fill")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(Theme.onAccent)
                        .frame(width: 56, height: 56)
                        .background(Theme.accent, in: RoundedRectangle(cornerRadius: 14))
                }
            }
        }
        .padding(.horizontal, 40)
    }
}

/// The services Unify signs in to, with their logos in their own colours (see `SourceIcon`).
private enum StreamingService: CaseIterable {
    case spotify, youtubeMusic, soundCloud

    var source: MusicSource {
        switch self {
        case .spotify: .spotify
        case .youtubeMusic: .youtubeMusic
        case .soundCloud: .soundCloud
        }
    }

    var name: String { source.label }
    var logo: String { source.logo ?? "" }
    var color: Color { source.brandColor }
    var cutOut: Color? { source.cutOut }
}

private struct ServiceLogo: View {
    let service: StreamingService
    let size: CGFloat

    var body: some View {
        ZStack {
            if let cutOut = service.cutOut {
                // A little smaller than the mark, so no edge of it shows around the circle.
                Circle().fill(cutOut).padding(size * 0.04)
            }
            Image(service.logo)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .foregroundStyle(service.color)
        }
        .frame(width: size, height: size)
        .accessibilityLabel(service.name)
    }
}

private struct ServiceTile<Icon: View>: View {
    let name: String
    @ViewBuilder let icon: Icon

    var body: some View {
        VStack(spacing: 14) {
            icon
            Text(name).font(.headline)
        }
        .frame(width: 136, height: 132)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18))
    }
}

// MARK: - Features

private struct FeaturesPage: View {
    private static let features: [(symbol: String, title: String, text: String)] = [
        ("sparkles", "A Home that knows you", "Your top artists, what's on repeat and new music from the artists you love."),
        ("arrow.down.circle.fill", "Listen offline", "Download any playlist and take it with you."),
        ("slider.vertical.3", "Sound your way", "A ten-band equalizer and smooth transitions between songs."),
        ("play.rectangle.fill", "Music videos", "Switch a song to its music video with one click."),
        ("menubar.rectangle", "Always within reach", "A mini player in the menu bar keeps the music going."),
        ("lock.fill", "Private by design", "Your history and playlists stay on this Mac."),
    ]

    var body: some View {
        VStack(spacing: 32) {
            PageTitle(title: "Made for listening", subtitle: "Everything you need, and nothing in the way.")
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 14) {
                ForEach(Self.features, id: \.title) { feature in
                    HStack(alignment: .top, spacing: 14) {
                        Image(systemName: feature.symbol)
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(Theme.onAccent)
                            .frame(width: 38, height: 38)
                            .background(Theme.accent, in: RoundedRectangle(cornerRadius: 10))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(feature.title).font(.headline)
                            Text(feature.text)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(14)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
                }
            }
            .frame(maxWidth: 720)
        }
        .padding(.horizontal, 40)
    }
}

// MARK: - Accounts

/// The optional sign-ins, each opening the service's own sign-in in a browser window, as Account
/// Settings does.
private struct AccountsPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 32) {
            PageTitle(title: "Bring your music along",
                      subtitle: "Sign in to see your playlists and likes in Unify. It's optional: YouTube Music and SoundCloud search and play without an account, and you can sign in any time in Settings.")
            VStack(spacing: 12) {
                AccountCard(service: .spotify,
                            text: "Your playlists, Liked Songs and mixes made for you.",
                            signedInAs: spotifyName, working: model.spotifySignIn == .working,
                            failure: spotifyFailure, connectLabel: "Continue with Google…") {
                    openWindow(id: "login", value: WebSignIn.spotifyGoogle)
                } extra: {
                    if spotifyName == nil { SpotifyOtherSignIn() }
                }
                AccountCard(service: .youtubeMusic,
                            text: "Your library, Liked Music and suggestions picked for you.",
                            signedInAs: model.youtubeAccount?.name) {
                    openWindow(id: "login", value: WebSignIn.google)
                }
                AccountCard(service: .soundCloud,
                            text: "Your likes, playlists and full Go+ streams.",
                            signedInAs: model.soundCloudAccount?.name) {
                    openWindow(id: "login", value: WebSignIn.soundCloud)
                }
            }
            .frame(maxWidth: 600)
        }
        .padding(.horizontal, 40)
    }

    private var spotifyName: String? {
        guard let user = model.spotifyUser else { return nil }
        return model.spotifyProfile?.username == user ? model.spotifyProfile?.displayName ?? user : user
    }

    private var spotifyFailure: String? {
        if case .failed(let message) = model.spotifySignIn { return message }
        return nil
    }
}

/// A service to sign in to: what signing in brings, then a button for its sign-in window, or who is
/// signed in. [extra] goes under it, lined up with the text.
private struct AccountCard<Extra: View>: View {
    let service: StreamingService
    let text: String
    let signedInAs: String?
    var working = false
    var failure: String?
    var connectLabel = "Sign In…"
    let connect: () -> Void
    @ViewBuilder var extra: Extra

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            extra.padding(.leading, 58)
        }
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
        .animation(.smooth(duration: 0.25), value: signedInAs)
    }

    private var header: some View {
        HStack(spacing: 14) {
            ServiceLogo(service: service, size: 40)
                .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(service.name).font(.headline)
                if let failure {
                    Text(failure).foregroundStyle(.red).lineLimit(2)
                } else {
                    Text(signedInAs.map { "Signed in as \($0)" } ?? text)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 12)
            if signedInAs != nil {
                Label("Connected", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Theme.ink)
                    .font(.body.weight(.semibold))
            } else if working {
                ProgressView().controlSize(.small)
            } else {
                Button(connectLabel, action: connect)
                    .buttonStyle(.bordered)
            }
        }
    }
}

extension AccountCard where Extra == EmptyView {
    init(service: StreamingService, text: String, signedInAs: String?, connect: @escaping () -> Void) {
        self.init(service: service, text: text, signedInAs: signedInAs,
                  connect: connect, extra: { EmptyView() })
    }
}

/// Spotify's sign-ins without Google: a code sent to the email address, or the password. Folded away
/// under a link until asked for; the code field shows by itself once Spotify has sent a code.
private struct SpotifyOtherSignIn: View {
    @Environment(AppModel.self) private var model
    @State private var expanded = false
    @State private var usePassword = false
    @State private var email = ""
    @State private var username = ""
    @State private var password = ""
    @State private var code = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if case .awaitingCode(let length) = model.spotifySignIn {
                codeEntry(length: length)
            } else if expanded {
                form
            } else {
                Button("Use email or password instead") {
                    withAnimation(.smooth(duration: 0.25)) { expanded = true }
                }
                .buttonStyle(.link)
                .foregroundStyle(Theme.ink)
            }
        }
        .disabled(model.spotifySignIn == .working)
    }

    @ViewBuilder
    private var form: some View {
        Picker("Sign in with", selection: $usePassword) {
            Text("Email code").tag(false)
            Text("Password").tag(true)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        if usePassword {
            HStack {
                TextField("Email or username", text: $username)
                    .textContentType(.username)
                SecureField("Password", text: $password)
                    .textContentType(.password)
                    .onSubmit(signIn)
                Button("Sign In", action: signIn)
                    .disabled(username.trimmed.isEmpty || password.isEmpty)
            }
            .textFieldStyle(.roundedBorder)
        } else {
            HStack {
                TextField("Email address", text: $email)
                    .textContentType(.emailAddress)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(sendCode)
                Button("Send Code", action: sendCode)
                    .disabled(!email.contains("@"))
            }
        }
    }

    private func codeEntry(length: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Spotify sent a \(length)-digit code to \(email.isEmpty ? "your email address" : email).")
                .foregroundStyle(.secondary)
            HStack {
                TextField("Code", text: $code)
                    .textContentType(.oneTimeCode)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 160)
                    .onSubmit(submitCode)
                Button("Continue", action: submitCode)
                    .disabled(code.trimmed.isEmpty)
                Button("Cancel") { model.cancelSpotifySignIn() }
                    .buttonStyle(.borderless)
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
