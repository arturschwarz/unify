import SwiftUI

@main
struct UnifyApp: App {
    @State private var model = AppModel()
    private let player = Player.shared

    init() {
        // Unify is always dark, menus, alerts and open panels included.
        NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
    }

    var body: some Scene {
        WindowGroup("Unify") {
            ContentView()
                .environment(model)
                .environment(player)
                .frame(minWidth: 900, minHeight: 560)
                .unifyTheme()
                .task { await model.start() }
        }
        // One header for every page: the window buttons, the search field and the account button.
        .windowToolbarStyle(.unified(showsTitle: false))
        // Each login opens its own browser window inside Unify.
        WindowGroup(id: "login", for: WebSignIn.self) { $kind in
            if let kind {
                BrowserWindow(kind: kind)
                    .environment(model)
                    .unifyTheme()
            }
        }
        .defaultSize(width: 560, height: 720)
        .windowResizability(.contentMinSize)

        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { model.open(.settings) }
                    .keyboardShortcut(",", modifiers: [.command])
            }
            CommandGroup(replacing: .importExport) {
                Button("Import Playlist…") { model.importingPlaylist = true }
                    .keyboardShortcut("i", modifiers: [.command, .shift])
            }
            CommandMenu("Playback") {
                Button(player.isPlaying ? "Pause" : "Play") { player.togglePlayPause() }
                    .keyboardShortcut(.space, modifiers: [.command])
                Button("Next") { player.next() }
                    .keyboardShortcut(.rightArrow, modifiers: [.command])
                Button("Previous") { player.previous() }
                    .keyboardShortcut(.leftArrow, modifiers: [.command])
                Divider()
                Button("Refresh Library") { Task { await model.refreshLibraries() } }
                    .keyboardShortcut("r", modifiers: [.command])
            }
        }
    }
}
