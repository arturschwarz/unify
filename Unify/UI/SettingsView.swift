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
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// What the header's account button opens: the app's settings, with Account Settings among them.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(Preferences.videoByDefault) private var videoByDefault = false
    @AppStorage(Preferences.appearance) private var appearance = AppearanceMode.system
    @AppStorage(Preferences.crossfade) private var crossfade = 0.0
    @AppStorage(Preferences.resumeAtLaunch) private var resumeAtLaunch = false
    @AppStorage(Preferences.runsInBackground) private var runsInBackground = true
    @AppStorage(Preferences.downloadsUpdates) private var downloadsUpdates = false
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
        SettingsPage {
            SettingsGroup(title: "Account") {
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

            SettingsGroup(title: "Appearance", footer: "System follows the light or dark appearance set in System Settings.") {
                SettingsRow(label: "Mode") {
                    Picker("Mode", selection: $appearance) {
                        ForEach(AppearanceMode.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                }
            }
            .onChange(of: appearance) { _, mode in mode.apply() }

            StartupSettings()

            SettingsGroup(title: "Background", footer: "The music then keeps going when you close the window, and Unify’s icon in the menu bar has the controls. When off, there is no icon, and closing the window quits Unify.") {
                SettingsToggle("Keep Unify running in the menu bar", isOn: $runsInBackground)
            }

            SettingsGroup(title: "Playback", footer: "Unify always opens on the song you last played, paused where it stopped; resuming plays it on from there by itself. Overlapping fades each song out as the next one fades in, when a song ends by itself. A YouTube Music track with a music video loads it while playing, so the full screen player opens on the video. This uses much more data, even if you never open the player. When off, the button on the cover shows the video.") {
                SettingsToggle("Resume the last song when Unify opens", isOn: $resumeAtLaunch)
                SettingsRow(label: "Overlap songs") {
                    HStack(spacing: 10) {
                        Slider(value: $crossfade, in: 0...12, step: 1)
                            .frame(width: 180)
                            .controlSize(.small)
                        Text(crossfade == 0 ? "Off" : "\(Int(crossfade)) s")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 32, alignment: .trailing)
                    }
                }
                SettingsToggle("Show video by default for YouTube Music", isOn: $videoByDefault)
            }

            SettingsGroup(title: "Equalizer", footer: "Shapes everything Unify plays, at once. SoundCloud tracks streamed over HLS are the exception: macOS lets no app process that stream, so download them to shape them too.") {
                EqualizerSettingsRows(equalizer: Equalizer.shared)
            }

            SettingsGroup(title: "Downloads", footer: "Downloaded playlists play without a connection. While you are online they follow their playlist: new songs are fetched, and songs taken out are deleted. Each playlist's page has a download button.") {
                DownloadSettingsRows()
            }

            SettingsGroup(title: "Library", footer: "On your phone, choose “Export as CSV” on a playlist, move the file to this Mac and import it here.") {
                SettingsRow(label: "Playlist from a CSV file") {
                    Button("Import…") { model.importingPlaylist = true }
                }
                SettingsRow(label: "Playlists of your accounts") {
                    Button("Refresh") { Task { await model.refreshLibraries() } }
                        .disabled(model.loadingLibraries)
                }
            }

            SettingsGroup(title: "Sidebar", footer: "Drag a section’s title in the sidebar to move it, or Control-click the title for a menu.") {
                SettingsRow(label: "Order of the sections") {
                    Button("Reset") { model.resetSidebarSections() }
                        .disabled(model.sidebarSections == SidebarSection.allCases)
                }
            }

            SettingsGroup(title: "Listening History", footer: "Kept on this Mac only, to show what you played lately and most.") {
                SettingsRow("Songs played", value: "\(model.history.plays.count)")
                SettingsRow(label: "Home page rankings") {
                    Button("Clear History…", role: .destructive) { clearingHistory = true }
                        .disabled(model.history.plays.isEmpty)
                }
            }

            SettingsGroup(title: "Updates", footer: "A new version is then downloaded in the background while Unify is open. To install it, click the button next to your profile picture, which restarts Unify.") {
                SettingsToggle("Download new versions automatically", isOn: $downloadsUpdates)
            }
            .onChange(of: downloadsUpdates) { _, on in
                if on { Updater.shared.checkSoon() }
            }

            SettingsGroup(title: "About") {
                SettingsRow("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                SettingsRow(label: "Introduction") {
                    Button("Show Introduction") { model.showOnboarding() }
                }
            }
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

/// Whether Unify opens when the user logs in. Read again whenever Unify comes forward, as it can be
/// changed in System Settings meanwhile.
private struct StartupSettings: View {
    private let login = LaunchAtLogin.shared

    var body: some View {
        SettingsGroup(title: "Startup", footer: "Unify is then listed in System Settings › General › Login Items, where you can turn it off too.") {
            SettingsToggle("Open Unify when you log in", isOn: Binding(get: { login.isOn }, set: { login.set($0) }))
            if login.needsApproval {
                SettingsRow(label: "Waiting for your approval in System Settings") {
                    Button("Open Login Items…") { login.openLoginItems() }
                }
            }
            if let failure = login.failure {
                Text(failure)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 8)
            }
        }
        .onAppear { login.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in login.refresh() }
    }
}
