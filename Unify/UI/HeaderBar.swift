import SwiftUI

/// The search field in the middle of the window's header, on every page.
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
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(width: 360)
        .background(.quaternary, in: Capsule())
        .onChange(of: model.searchQuery) { _, query in
            if !query.trimmed.isEmpty { model.open(.search) }
        }
    }
}

/// The header's account button: it opens Settings, which leads on to Account Settings.
struct AccountButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button { model.open(.settings) } label: {
            AccountAvatar(size: 26)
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
