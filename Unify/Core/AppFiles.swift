import Foundation

/// The app's bundle identifier, also the name of its keychain items, caches folder and log subsystem.
let appIdentifier = "de.arturschwarz.unify"

/// Unify's own files on this Mac, in Application Support. Secrets never go here: they are in the keychain.
enum AppFiles {
    static func url(_ name: String) -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let folder = support.appendingPathComponent("Unify", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent(name)
    }

    /// A folder of Unify's in the user's Caches: kept between launches, but the system may clear it.
    static func cacheFolder(_ name: String) -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let folder = caches.appendingPathComponent(appIdentifier, isDirectory: true).appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// The JSON in [file], or nil when there is none. A file that cannot be read is moved aside, so
    /// that the next save does not write over it.
    static func read<Value: Decodable>(_ type: Value.Type, from file: URL) -> Value? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        if let value = try? JSONDecoder().decode(type, from: data) { return value }
        let aside = file.appendingPathExtension("unreadable")
        try? FileManager.default.removeItem(at: aside)
        try? FileManager.default.moveItem(at: file, to: aside)
        return nil
    }

    static func write<Value: Encodable>(_ value: Value, to file: URL) {
        try? JSONEncoder().encode(value).write(to: file, options: .atomic)
    }
}

/// The names of the app's settings in UserDefaults.
/// What the device is called in what Unify says: "this Mac", "this iPhone".
#if os(macOS)
let deviceName = "Mac"
#else
let deviceName = "iPhone"
#endif

enum Preferences {
    /// Whether YouTube Music tracks show their music video by default, loaded as they play.
    static let videoByDefault = "player.videoByDefault"
    static let sortOrders = "library.sortOrders"
    /// The order of the sidebar's sections, as the names of `SidebarSection`.
    static let sidebarSections = "sidebar.sections"
    /// The sidebar's width in points, as last left by the user.
    static let sidebarWidth = "sidebar.width"
    /// Whether a refused stream is asked again with proof-of-origin tokens. Off: against a flagged
    /// connection it did not lift YouTube's bot check, and each try costs more requests.
    static let poTokens = "youtube.poTokens"
    /// Light, dark or as the system is set, as the name of an `AppearanceMode`.
    static let appearance = "appearance"
    /// Whether the equalizer shapes what plays, and its gains in decibels from the lowest band up.
    static let equalizerEnabled = "equalizer.enabled"
    static let equalizerGains = "equalizer.gains"
    /// Whether the song that was playing when Unify quit plays on by itself at the next launch.
    /// Off, it is only shown, paused where it stopped.
    static let resumeAtLaunch = "player.resumeAtLaunch"
    /// How many seconds the end of a song and the start of the next overlap; 0 for none.
    static let crossfade = "player.crossfade"
    /// Whether the Mac app stays in the menu bar and plays on when its windows are closed. On unless turned off.
    static let runsInBackground = "app.runsInBackground"
    /// Whether a new version is downloaded by itself, ready for a restart. Off unless turned on.
    static let downloadsUpdates = "update.automatic"
    /// Whether the introduction shown at the first launch was finished or skipped.
    static let onboardingDone = "onboarding.done"
}
