import SwiftUI

@main
struct UnifyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()
    private let player = Player.shared

    init() {
        AppearanceMode.saved.apply()
    }

    var body: some Scene {
        Window("Unify", id: MenuBarMode.mainWindow) {
            ContentView()
                .environment(model)
                .environment(player)
                .frame(minWidth: 900, minHeight: 560)
                .unifyTheme()
                .task { await model.start() }
        }
        // One header for every page: the window buttons, the search field and the account button.
        .windowToolbarStyle(.unified(showsTitle: false))
        // Stays after the window is closed, so the music can be controlled without it.
        MenuBarExtra {
            MenuBarPlayer()
                .environment(model)
                .environment(player)
                .tint(Theme.ink)
        } label: {
            // The app icon's nested U as a template glyph.
            Image("MenuBarIcon")
        }
        .menuBarExtraStyle(.window)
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
