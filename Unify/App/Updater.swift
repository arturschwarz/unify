import AppKit
import CryptoKit
import Foundation
import Observation
import Security

/// A release of Unify on GitHub: its version, its notes and the disk image to install it from.
struct UnifyRelease: Equatable, Codable {
    let version: String
    let notes: String
    let diskImage: URL
    let diskImageName: String
    /// The disk image's SHA-256, as the release notes give it.
    let sha256: String?
}

/// What the header's update button shows.
enum UpdateState: Equatable {
    /// Up to date, or not known yet.
    case none
    case available(UnifyRelease)
    case downloading(UnifyRelease, fraction: Double)
    /// Downloaded and checked: the new app waits at [app] for a restart.
    case ready(UnifyRelease, app: URL)
    case failed(UnifyRelease, message: String)
}

/// Finding, downloading and installing new versions of Unify from its GitHub releases, and the
/// changelog shown once after an update. Nothing is installed that is not the release's own disk
/// image (its SHA-256 as the notes give it), signed by the same developer as the app running.
@MainActor
@Observable
final class Updater {
    static let shared = Updater()
    static let repository = "arturschwarz/unify"
    private static let checkInterval: TimeInterval = 6 * 60 * 60
    private static let lastLaunchedKey = "update.lastLaunchedVersion"
    /// The release downloaded and not installed yet, so that it is still ready after a restart.
    private static let readyKey = "update.ready"

    private(set) var state: UpdateState = .none
    /// The newest version's "What's new", shown once after an update.
    private(set) var changelog: (version: String, notes: String)?

    @ObservationIgnored private var started = false
    /// The version last downloaded without being asked for, and when it was tried.
    @ObservationIgnored private var tried: (version: String, at: Date)?
    /// A check under way: another is not started beside it.
    @ObservationIgnored private var checking = false
    /// The latest release as GitHub last gave it, with its ETag. Asked again with it, an unchanged
    /// release answers 304, which GitHub does not count against the hourly limit for requests without
    /// an account; so asking at every song start costs nothing while there is no new release.
    @ObservationIgnored private var latest: (json: JSONObject, etag: String)?

    var currentVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    /// Shows the changelog if this launch is the first of a newer version and the update that waits from
    /// an earlier one, then checks for updates now and every few hours.
    func start() {
        guard !started else { return }
        started = true
        Task { await showChangelogIfUpdated() }
        checking = true
        Task {
            await restore()
            checking = false
            while true {
                await check()
                try? await Task.sleep(for: .seconds(Self.checkInterval))
            }
        }
    }

    /// An update downloaded before Unify was quit is ready again, without asking GitHub. What else is left
    /// of downloads is cleared away.
    private func restore() async {
        let defaults = UserDefaults.standard
        let release = defaults.data(forKey: Self.readyKey).flatMap { try? JSONDecoder().decode(UnifyRelease.self, from: $0) }
        let folder = AppFiles.cacheFolder("Updates"), current = currentVersion, team = UpdateRules.runningTeam()
        let app = await Task.detached { Self.keptApp(of: release, in: folder, newerThan: current, team: team) }.value
        if let release, let app {
            state = .ready(release, app: app)
        } else {
            defaults.removeObject(forKey: Self.readyKey)
            await Task.detached { try? FileManager.default.removeItem(at: folder) }.value
        }
    }

    /// The app of [release] as `prepare` left it in the updates' [folder], if it is newer than the one
    /// running and still passes the checks: the system may have cleared some of it.
    nonisolated static func keptApp(of release: UnifyRelease?, in folder: URL, newerThan current: String, team: String?) -> URL? {
        guard let release, UpdateRules.isNewer(release.version, than: current) else { return nil }
        let app = folder.appendingPathComponent(release.version, isDirectory: true).appendingPathComponent("Unify.app")
        do { try UpdateRules.checkSignature(of: app, version: release.version, team: team) } catch { return nil }
        return app
    }

    // MARK: Checking

    /// Asks GitHub for the latest release. A newer one shows the update button, also in place of an older
    /// one that waits for a restart; a check that fails (offline, GitHub's limit) changes nothing.
    func check() async {
        await askForRelease()
        // By itself, if that is chosen in Settings.
        if UserDefaults.standard.bool(forKey: Preferences.downloadsUpdates), case .available(let release) = state,
           UpdateRules.triesByItself(release.version, last: tried) {
            tried = (release.version, Date())
            download(byItself: true)
        }
    }

    private func askForRelease() async {
        if case .downloading = state { return }
        guard !checking else { return }
        checking = true
        defer { checking = false }
        guard let json = await latestRelease(), let release = UpdateRules.release(from: json),
              UpdateRules.isNewer(release.version, than: currentVersion) else { return }
        switch state {
        // Started while GitHub was asked.
        case .downloading: return
        case .ready(let ready, _) where !UpdateRules.isNewer(release.version, than: ready.version): return
        case .failed(let failed, _) where failed == release: return
        case .none, .available, .ready, .failed: state = .available(release)
        }
    }

    /// Checks once, without waiting for it: when a song starts, or Home is refreshed.
    func checkSoon() {
        Task { await check() }
    }

    /// The latest release, from GitHub or, when it answers that nothing changed, as last read.
    private func latestRelease() async -> JSONObject? {
        do {
            let (json, etag) = try await Self.github("releases/latest", etag: latest?.etag)
            if let etag { latest = (json, etag) }
            return json
        } catch let failure as HTTPFailure where failure.status == 304 {
            return latest?.json
        } catch {
            return nil
        }
    }

    // MARK: Downloading

    /// Downloads the release's disk image, checks it, and takes the app out of it, ready for a restart. One
    /// that Unify started `byItself` fails quietly: the update is offered as before.
    func download(byItself: Bool = false) {
        let release: UnifyRelease
        switch state {
        case .available(let found), .failed(let found, _): release = found
        case .none, .downloading, .ready: return
        }
        state = .downloading(release, fraction: 0)
        let updates = AppFiles.cacheFolder("Updates")
        let folder = updates.appendingPathComponent(release.version, isDirectory: true)
        UserDefaults.standard.removeObject(forKey: Self.readyKey)
        let team = UpdateRules.runningTeam()
        Task {
            // An older version that was downloaded and never installed.
            await Task.detached { try? FileManager.default.removeItem(at: updates) }.value
            do {
                let app = try await Self.prepare(release, in: folder, team: team) { [weak self] fraction in
                    Task { @MainActor in
                        guard let self, case .downloading(let current, _) = self.state, current == release else { return }
                        self.state = .downloading(release, fraction: fraction)
                    }
                }
                // Kept for the changelog after the restart, so it need not be asked for again.
                UserDefaults.standard.set(release.notes, forKey: Self.notesKey(release.version))
                UserDefaults.standard.set(try? JSONEncoder().encode(release), forKey: Self.readyKey)
                state = .ready(release, app: app)
            } catch {
                state = byItself ? .available(release) : .failed(release, message: error.localizedDescription)
            }
        }
    }

    /// Downloads [release]'s disk image into [folder], checks it against the SHA-256 of the notes, and
    /// takes the app out of it, checked to be Unify at that version and signed by [team]. Returns the app.
    nonisolated static func prepare(_ release: UnifyRelease, in folder: URL, team: String?,
                                    progress report: @escaping @Sendable (Double) -> Void) async throws -> URL {
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let image = folder.appendingPathComponent(release.diskImageName)
        let progress = DownloadProgress(report: report)
        var request = URLRequest(url: release.diskImage)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let (downloaded, response) = try await URLSession.shared.download(for: request, delegate: progress)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateFailure("GitHub did not give the update.") }
        try FileManager.default.moveItem(at: downloaded, to: image)

        // The disk image the release names, and no other.
        guard let expected = release.sha256 else { throw UpdateFailure("The release does not say how to check its download.") }
        let digest = try await Task.detached { SHA256.hash(data: try Data(contentsOf: image, options: .mappedIfSafe)) }.value
        guard digest.map({ String(format: "%02x", $0) }).joined() == expected.lowercased() else {
            throw UpdateFailure("The download is not the release's disk image.")
        }

        let app = folder.appendingPathComponent("Unify.app")
        try await copyApp(from: image, to: app)
        try UpdateRules.checkSignature(of: app, version: release.version, team: team)
        try? FileManager.default.removeItem(at: image)
        return app
    }

    /// Mounts the disk image where no one sees it, copies the app out, and unmounts it.
    private nonisolated static func copyApp(from image: URL, to app: URL) async throws {
        let mount = FileManager.default.temporaryDirectory.appendingPathComponent("unify-update-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: mount) }
        try await run("/usr/bin/hdiutil", ["attach", image.path, "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path])
        var failure: Error?
        do {
            let inside = mount.appendingPathComponent("Unify.app")
            guard FileManager.default.fileExists(atPath: inside.path) else { throw UpdateFailure("The disk image has no Unify app.") }
            try await run("/usr/bin/ditto", [inside.path, app.path])
        } catch {
            failure = error
        }
        // Unmounted whatever happened.
        try? await run("/usr/bin/hdiutil", ["detach", mount.path, "-force"])
        if let failure { throw failure }
    }

    // MARK: Installing

    /// Quits, puts the new app where this one is (the old one back if that fails), and opens it.
    func installAndRelaunch() {
        guard case .ready(let release, let app) = state else { return }
        let current = Bundle.main.bundleURL
        guard FileManager.default.isWritableFile(atPath: current.deletingLastPathComponent().path) else {
            state = .failed(release, message: "Unify cannot replace itself in \(current.deletingLastPathComponent().path). Download the update from GitHub and drag it into place.")
            return
        }
        let process = Self.installProcess(waitingFor: ProcessInfo.processInfo.processIdentifier, new: app, replacing: current)
        do {
            try process.run()
        } catch {
            state = .failed(release, message: "The update could not start: \(error.localizedDescription)")
            return
        }
        NSApp.terminate(nil)
    }

    /// Waits for process [pid] to end, then puts the app at [new] in place of the one at [current], the
    /// old one back if that fails, and opens what is there with [opener].
    nonisolated static func installProcess(waitingFor pid: Int32, new: URL, replacing current: URL,
                                           opener: String = "/usr/bin/open") -> Process {
        let script = """
        while kill -0 "$1" 2>/dev/null; do sleep 0.2; done
        old="$3.previous-$$"
        if mv "$3" "$old"; then
          if ditto "$2" "$3"; then rm -rf "$old" "$2"; else rm -rf "$3"; mv "$old" "$3"; fi
        fi
        "$4" "$3"
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, "unify-update", String(pid), new.path, current.path, opener]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return process
    }

    // MARK: Changelog

    /// After an update, the new version's "What's new", once: from the notes kept at the download, or
    /// from GitHub when Unify was updated by hand.
    private func showChangelogIfUpdated() async {
        let defaults = UserDefaults.standard
        let current = currentVersion
        let last = defaults.string(forKey: Self.lastLaunchedKey)
        defaults.set(current, forKey: Self.lastLaunchedKey)
        guard let last, UpdateRules.isNewer(current, than: last) else { return }
        var notes = defaults.string(forKey: Self.notesKey(current))
        if notes == nil, let json = try? await Self.github("releases/tags/v\(current)") { notes = json.string("body") }
        defaults.removeObject(forKey: Self.notesKey(current))
        guard let notes, let whatsNew = UpdateRules.whatsNew(in: notes, version: current) else { return }
        changelog = (current, whatsNew)
    }

    func dismissChangelog() { changelog = nil }

    // MARK: GitHub

    nonisolated static var userAgent: String {
        "Unify/\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0")"
    }

    private static func notesKey(_ version: String) -> String { "update.notes.\(version)" }

    nonisolated static func github(_ path: String) async throws -> JSONObject {
        try await github(path, etag: nil).json
    }

    /// With [etag], an unchanged answer throws `HTTPFailure` with status 304.
    nonisolated static func github(_ path: String, etag: String?) async throws -> (json: JSONObject, etag: String?) {
        let url = URL(string: "https://api.github.com/repos/\(repository)/\(path)")!
        var headers = ["Accept": "application/vnd.github+json", "User-Agent": userAgent, "X-GitHub-Api-Version": "2022-11-28"]
        if let etag { headers["If-None-Match"] = etag }
        let (data, response) = try await HTTP.data(HTTP.request(url, headers: headers), "Update check")
        return (try parseJSONObject(data), response.value(forHTTPHeaderField: "ETag"))
    }

    private nonisolated static func run(_ tool: String, _ arguments: [String]) async throws {
        try await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw UpdateFailure("\((tool as NSString).lastPathComponent) failed (\(process.terminationStatus)).")
            }
        }.value
    }
}

struct UpdateFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Follows a download's progress, as the async download API gives its task to its delegate.
private final class DownloadProgress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let report: (Double) -> Void
    private var observation: NSKeyValueObservation?

    init(report: @escaping (Double) -> Void) { self.report = report }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        observation = task.progress.observe(\.fractionCompleted) { [report] progress, _ in report(progress.fractionCompleted) }
    }
}

/// The rules of updating, apart from the network and the disk.
enum UpdateRules {
    /// Whether version [a] comes after [b], number by number ("1.10.0" after "1.9.2").
    static func isNewer(_ a: String, than b: String) -> Bool {
        let first = numbers(a), second = numbers(b)
        for index in 0..<max(first.count, second.count) {
            let x = index < first.count ? first[index] : 0, y = index < second.count ? second[index] : 0
            if x != y { return x > y }
        }
        return false
    }

    /// Whether [version] is downloaded without being asked for: at once, and after a failure an hour later at
    /// the earliest, as a check may come with every song.
    static func triesByItself(_ version: String, last: (version: String, at: Date)?, now: Date = Date()) -> Bool {
        guard let last, last.version == version else { return true }
        return now.timeIntervalSince(last.at) >= 3600
    }

    private static func numbers(_ version: String) -> [Int] {
        version.trimmingCharacters(in: CharacterSet(charactersIn: "vV ")).split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
    }

    /// A published release with a disk image, from GitHub's answer; nil for a draft or a pre-release.
    static func release(from json: JSONObject) -> UnifyRelease? {
        guard json["draft"] as? Bool != true, json["prerelease"] as? Bool != true,
              let tag = json.string("tag_name"), !tag.isEmpty else { return nil }
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let assets: [JSONObject] = json.objects("assets")
        let expected = "Unify-\(version).dmg"
        let named: JSONObject? = assets.first { $0.string("name") == expected }
        let anyImage: JSONObject? = assets.first { ($0.string("name") ?? "").hasSuffix(".dmg") }
        guard let image = named ?? anyImage, let name = image.string("name"),
              let address = image.string("browser_download_url").flatMap(URL.init(string:)), address.scheme == "https" else { return nil }
        let notes = json.string("body") ?? ""
        return UnifyRelease(version: version, notes: notes, diskImage: address, diskImageName: name, sha256: sha256(in: notes, for: name))
    }

    /// The SHA-256 the notes give for [name]: "SHA-256 of `Unify-1.2.0.dmg`: `…`".
    static func sha256(in notes: String, for name: String) -> String? {
        let pattern = "SHA-256 of `" + NSRegularExpression.escapedPattern(for: name) + "`: `([0-9a-fA-F]{64})`"
        return notes.firstMatch(pattern)?[1].lowercased()
    }

    /// The notes' "What's new in [version]" section, without its heading.
    static func whatsNew(in notes: String, version: String) -> String? {
        let lines = notes.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard let start = lines.firstIndex(where: { $0.hasPrefix("#") && $0.localizedCaseInsensitiveContains("what's new in \(version)") })
                ?? lines.firstIndex(where: { $0.hasPrefix("#") && $0.localizedCaseInsensitiveContains("what’s new in \(version)") }) else { return nil }
        let rest = lines[(start + 1)...]
        let end = rest.firstIndex { $0.hasPrefix("#") || $0.hasPrefix("---") } ?? lines.endIndex
        let section = lines[(start + 1)..<end].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return section.isEmpty ? nil : section
    }

    /// Checks that the app at [app] is Unify at [version], intact, and signed by the developer [team]:
    /// the running app's. A running app without a developer (a local build) updates nothing.
    static func checkSignature(of app: URL, version: String, team: String?) throws {
        let found = Bundle(url: app)
        guard found?.bundleIdentifier == appIdentifier,
              found?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == version else {
            throw UpdateFailure("The download is not Unify \(version).")
        }
        guard let team else { throw UpdateFailure("This copy of Unify is not signed, so it cannot check an update.") }
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let text = "anchor apple generic and identifier \"\(appIdentifier)\" and certificate leaf[subject.OU] = \"\(team)\""
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement else {
            throw UpdateFailure("The update's signature could not be read.")
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        guard SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess else {
            throw UpdateFailure("The update is not signed by Unify's developer.")
        }
    }

    /// The developer team the running app is signed by; nil for a local build.
    static func runningTeam() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let info = info as? [String: Any] else { return nil }
        return info[kSecCodeInfoTeamIdentifier as String] as? String
    }
}
