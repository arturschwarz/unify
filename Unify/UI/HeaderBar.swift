import SwiftUI

/// The height of the header's search field and account button, which sit side by side.
let headerControlHeight: CGFloat = 34

/// The header's controls on the right, on every page: the search field, then the account button.
struct HeaderControls: View {
    var body: some View {
        HStack(spacing: 10) {
            HeaderSearchField()
            UpdateButton()
            AccountButton()
        }
    }
}

/// The search field in the window's header.
struct HeaderSearchField: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search songs and artists", text: $model.searchQuery)
                .textFieldStyle(.plain)
                .onSubmit {
                    model.open(.search)
                    model.searchSubmissions += 1
                }
                .onExitCommand { model.searchQuery = "" }
            if !model.searchQuery.isEmpty {
                Button { model.searchQuery = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Clear")
            }
        }
        .padding(.horizontal, 12)
        .frame(width: 360, height: headerControlHeight)
        .background(Theme.card, in: Capsule())
        .onChange(of: model.searchQuery) { _, query in
            if !query.trimmed.isEmpty { model.open(.search) }
        }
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
                    help: "Unify \(release.version) is available. Click to download it.", action: updater.download)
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
                    help: "Unify \(release.version) could not be installed: \(message) Click to try again.", action: updater.download)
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
