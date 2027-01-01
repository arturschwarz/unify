import SwiftUI

/// The height of the header's search field and account button, which sit side by side.
let headerControlHeight: CGFloat = 34
/// The width of the header's search field while it is open.
let headerSearchWidth: CGFloat = 360

/// The header's controls on the right, on every page: the search, then the account button.
struct HeaderControls: View {
    private static let spacing: CGFloat = 10

    var body: some View {
        HStack(spacing: Self.spacing) {
            HeaderSearchField()
            UpdateButton()
            AccountButton()
        }
        // Always as wide as with the search open: the toolbar resizes its item at once while the field
        // opens with an animation, which made the account button jump aside and back.
        .frame(minWidth: headerSearchWidth + Self.spacing + headerControlHeight, alignment: .trailing)
    }
}

/// In the header, above the top left of the page rather than over the sidebar: back to the page shown
/// before, also with ⌘[. Shown only while there is one, and not over the large player.
///
/// The header's first item starts after the window buttons, wherever the sidebar ends, so the button
/// is moved along by the distance from there to [pageLeft], where the page starts in the window.
struct BackButton: View {
    @Environment(AppModel.self) private var model
    let pageLeft: CGFloat?
    /// Where this header item starts in the window.
    @State private var itemLeft: CGFloat?

    private static let inset: CGFloat = 14

    var body: some View {
        HStack(spacing: 0) {
            WindowPositionReader { itemLeft = $0 }
                .frame(width: 0, height: 0)
            // Not shown before both places are known: it would stand by the window buttons first. Once
            // there, it stays in place, only unseen while there is nowhere to go back to: taken out and
            // put back, the header moved its item about and the button could land over the sidebar.
            if let pageLeft, let itemLeft {
                let shown = model.canGoBack && !model.nowPlayingShown
                Button(action: model.goBack) {
                    Image(systemName: "chevron.left")
                }
                .buttonStyle(CircleIconButtonStyle(size: headerControlHeight))
                .keyboardShortcut("[", modifiers: .command)
                .help("Back (⌘[)")
                .accessibilityLabel("Back")
                .disabled(!shown)
                .opacity(shown ? 1 : 0)
                .accessibilityHidden(!shown)
                .padding(.leading, max(0, pageLeft + Self.inset - itemLeft))
            }
        }
    }
}

/// Reports where it stands in its window, from the left edge. Header items have views of their own, so
/// SwiftUI's global frame there is not the window's. Measured when it joins a window, on each update,
/// and when the window changes size or enters or leaves full screen (the window buttons go and come).
private struct WindowPositionReader: NSViewRepresentable {
    let report: (CGFloat) -> Void

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {
        view.report = report
        view.measureSoon()
    }
    static func dismantleNSView(_ view: Probe, coordinator: ()) { view.stop() }

    final class Probe: NSView {
        var report: ((CGFloat) -> Void)?
        private var observers: [NSObjectProtocol] = []
        private var last: CGFloat?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard let window else { return }
            for name in [NSWindow.didResizeNotification, NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.measureSoon() }
                })
            }
            measureSoon()
        }

        func stop() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
        }

        /// After the current layout pass, when the header has placed its items, and again once a move
        /// of the header's items has had time to end.
        func measureSoon() {
            DispatchQueue.main.async { [weak self] in self?.measure() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.measure() }
        }

        private func measure() {
            guard window != nil else { return }
            let x = convert(NSPoint.zero, to: nil).x.rounded()
            guard x != last else { return }
            last = x
            report?(x)
        }
    }
}

/// The search in the window's header, as a list's own: a magnifier button that opens the field. The
/// field stays open while it holds text (also text put there from elsewhere, such as an artist's name);
/// its clear button and Escape close it, and so does clicking away while it is empty.
struct HeaderSearchField: View {
    @Environment(AppModel.self) private var model
    @FocusState private var focused: Bool
    @State private var open = false

    var body: some View {
        @Bindable var model = model
        Group {
            if open || !model.searchQuery.isEmpty {
                SearchField(prompt: "Search songs and artists", text: $model.searchQuery, focus: $focused,
                            width: headerSearchWidth, height: headerControlHeight,
                            clearLabel: "Close Search", clearsWhenEmpty: true, onClear: close,
                            onSubmit: {
                                model.open(.search)
                                model.searchSubmissions += 1
                            },
                            onExit: close)
                    .onChange(of: focused) { _, focused in
                        if !focused, model.searchQuery.trimmed.isEmpty { close() }
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .trailing)))
            } else {
                Button(action: openField) {
                    Image(systemName: "magnifyingglass")
                }
                .buttonStyle(CircleIconButtonStyle(size: headerControlHeight))
                .help("Search Songs and Artists")
                .accessibilityLabel("Search Songs and Artists")
                .transition(.opacity)
            }
        }
        .onChange(of: model.searchQuery) { _, query in
            if !query.trimmed.isEmpty { model.open(.search) }
        }
        .onChange(of: model.searchResets) { close() }
    }

    private func openField() {
        withAnimation(.easeOut(duration: 0.18)) { open = true }
        focused = true
    }

    private func close() {
        model.searchQuery = ""
        focused = false
        withAnimation(.easeOut(duration: 0.18)) { open = false }
    }
}

/// Beside the account button while there is a newer Unify on GitHub: a download arrow, a ring while it
/// downloads, then a restart arrow that puts the new version in place. Nothing while Unify is up to date.
struct UpdateButton: View {
    var body: some View {
        let updater = Updater.shared
        switch updater.state {
        case .none:
            EmptyView()
        case .available(let release):
            control("arrow.down.circle.fill", tint: Theme.ink, label: "Download Unify \(release.version)",
                    help: "Unify \(release.version) is available. Click to download it.", action: { updater.download() })
        case .downloading(let release, let fraction):
            ProgressRing(fraction: fraction)
                .scaleEffect(1.3)
                .frame(width: headerControlHeight, height: headerControlHeight)
                .background(Theme.card, in: Circle())
                .help("Downloading Unify \(release.version)… \(Int(fraction * 100)) %")
                .accessibilityLabel("Downloading Unify \(release.version)")
                .accessibilityValue("\(Int(fraction * 100)) percent")
        case .ready(let release, _):
            control("arrow.clockwise.circle.fill", tint: Theme.ink, label: "Restart to Update",
                    help: "Unify \(release.version) is ready. Click to restart Unify with it.", action: updater.installAndRelaunch)
        case .failed(let release, let message):
            control("exclamationmark.arrow.circlepath", tint: .orange, label: "Update Failed",
                    help: "Unify \(release.version) could not be installed: \(message) Click to try again.", action: { updater.download() })
        }
    }

    private func control(_ symbol: String, tint: Color, label: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: headerControlHeight, height: headerControlHeight)
                .background(Theme.card, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(label)
        .transition(.scale.combined(with: .opacity))
    }
}

/// The header's account button: it opens Settings, which leads on to Account Settings.
struct AccountButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button { model.open(.settings) } label: {
            AccountAvatar(size: headerControlHeight)
        }
        .buttonStyle(.plain)
        .help(model.spotifyProfile?.displayName.map { "Settings – \($0)" } ?? "Settings")
        .accessibilityLabel("Settings")
    }
}

/// The Spotify profile picture, or a person when there is none.
struct AccountAvatar: View {
    @Environment(AppModel.self) private var model
    let size: CGFloat

    var body: some View {
        avatar.frame(width: size, height: size).clipShape(Circle())
    }

    @ViewBuilder
    private var avatar: some View {
        let picture = model.spotifyUser != nil && model.spotifyProfile?.username == model.spotifyUser
            ? model.spotifyProfile?.imageURL : nil
        let placeholder = Image(systemName: "person.crop.circle.fill").resizable().foregroundStyle(.secondary)
        if let picture {
            AsyncImage(url: picture) { image in
                image.resizable().aspectRatio(contentMode: .fill)
            } placeholder: {
                placeholder
            }
        } else {
            placeholder
        }
    }
}
