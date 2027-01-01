import XCTest

/// Updating Unify from its GitHub releases: the rules, with GitHub's answers as doubles, and one live
/// run (UNIFY_LIVE=1) that downloads the latest release and checks it as an update would, without
/// installing anything.
final class UpdaterTests: XCTestCase {
    private let notes = """
    **All your music. One Mac app.**

    ### What's new in 1.3.0

    - **AirPlay.** Send Unify's sound to a speaker.
    - **Likes.** A heart on every song.

    ### Highlights

    - One library for every service

    SHA-256 of `Unify-1.3.0.dmg`: `4C7481216EE599A24804F8F7A33BB63AE7001A8BCB432A3EFA4A6CE4E354B849`

    ---

    Unify is free software.
    """

    private func answer(tag: String = "v1.3.0", draft: Bool = false, prerelease: Bool = false, assets: [String] = ["Unify-1.3.0.dmg"]) -> JSONObject {
        ["tag_name": tag, "draft": draft, "prerelease": prerelease, "body": notes,
         "assets": assets.map { ["name": $0, "browser_download_url": "https://github.com/arturschwarz/unify/releases/download/\(tag)/\($0)"] }]
    }

    func testAFailedDownloadIsNotTriedByItselfWithEverySong() {
        let now = Date()
        XCTAssertTrue(UpdateRules.triesByItself("1.3.0", last: nil, now: now))
        XCTAssertFalse(UpdateRules.triesByItself("1.3.0", last: ("1.3.0", now.addingTimeInterval(-60)), now: now))
        XCTAssertTrue(UpdateRules.triesByItself("1.3.0", last: ("1.3.0", now.addingTimeInterval(-3600)), now: now))
        XCTAssertTrue(UpdateRules.triesByItself("1.4.0", last: ("1.3.0", now), now: now), "another version at once")
    }

    func testVersionsCompareNumberByNumber() {
        XCTAssertTrue(UpdateRules.isNewer("1.3.0", than: "1.2.0"))
        XCTAssertTrue(UpdateRules.isNewer("1.10.0", than: "1.9.2"), "not as text")
        XCTAssertTrue(UpdateRules.isNewer("2.0", than: "1.99.99"))
        XCTAssertTrue(UpdateRules.isNewer("v1.2.1", than: "1.2"))
        XCTAssertFalse(UpdateRules.isNewer("1.2.0", than: "1.2.0"))
        XCTAssertFalse(UpdateRules.isNewer("1.2", than: "1.2.0"))
        XCTAssertFalse(UpdateRules.isNewer("1.1.3", than: "1.2.0"))
    }

    func testAReleaseHasItsDiskImageAndChecksum() throws {
        let release = try XCTUnwrap(UpdateRules.release(from: answer()))
        XCTAssertEqual(release.version, "1.3.0")
        XCTAssertEqual(release.diskImageName, "Unify-1.3.0.dmg")
        XCTAssertEqual(release.diskImage.absoluteString, "https://github.com/arturschwarz/unify/releases/download/v1.3.0/Unify-1.3.0.dmg")
        XCTAssertEqual(release.sha256, "4c7481216ee599a24804f8f7a33bb63ae7001a8bcb432a3efa4a6ce4e354b849")
    }

    func testDraftsPrereleasesAndReleasesWithoutAnImageAreNoUpdate() {
        XCTAssertNil(UpdateRules.release(from: answer(draft: true)))
        XCTAssertNil(UpdateRules.release(from: answer(prerelease: true)))
        XCTAssertNil(UpdateRules.release(from: answer(assets: ["Source.zip"])))
        XCTAssertEqual(UpdateRules.release(from: answer(assets: ["notes.txt", "Unify.dmg"]))?.diskImageName, "Unify.dmg", "another disk image will do")
        XCTAssertNil(UpdateRules.release(from: answer(assets: ["Unify.dmg"]))?.sha256, "no checksum for it in the notes")
    }

    func testTheChangelogIsOnlyWhatIsNewInThatVersion() throws {
        let section = try XCTUnwrap(UpdateRules.whatsNew(in: notes, version: "1.3.0"))
        XCTAssertTrue(section.hasPrefix("- **AirPlay.**"))
        XCTAssertTrue(section.hasSuffix("A heart on every song."))
        XCTAssertFalse(section.contains("Highlights"))
        XCTAssertNil(UpdateRules.whatsNew(in: notes, version: "1.2.0"))
        XCTAssertNotNil(UpdateRules.whatsNew(in: "### What’s new in 2.0\n\n- Curly.\n", version: "2.0"), "a typographic apostrophe")
    }

    func testTheChangelogKeepsBulletsAndBold() {
        let blocks = ChangelogText.blocks("- **AirPlay.** Send it.\nPlain line.")
        XCTAssertEqual(blocks.map(\.bullet), [true, false])
        XCTAssertEqual(String(blocks[0].text.characters), "AirPlay. Send it.")
        let bold = blocks[0].text.runs.first { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true }
        XCTAssertNotNil(bold)
    }

    func testAnAppThatIsNotUnifyIsRefused() throws {
        let other = URL(fileURLWithPath: "/System/Applications/Calculator.app")
        XCTAssertThrowsError(try UpdateRules.checkSignature(of: other, version: "1.3.0", team: "JSWVC654Q5"))
        XCTAssertThrowsError(try UpdateRules.checkSignature(of: other, version: "1.3.0", team: nil))
    }

    func testOnlyANewerUpdateThatIsStillWholeIsKept() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("unify-kept-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let release = try XCTUnwrap(UpdateRules.release(from: answer()))
        XCTAssertEqual(try JSONDecoder().decode(UnifyRelease.self, from: JSONEncoder().encode(release)), release, "as it is remembered")
        XCTAssertNil(Updater.keptApp(of: nil, in: folder, newerThan: "1.2.0", team: "JSWVC654Q5"))
        XCTAssertNil(Updater.keptApp(of: release, in: folder, newerThan: "1.2.0", team: "JSWVC654Q5"), "cleared away by the system")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("1.3.0/Unify.app"), withIntermediateDirectories: true)
        XCTAssertNil(Updater.keptApp(of: release, in: folder, newerThan: "1.2.0", team: "JSWVC654Q5"), "not whole")
    }

    /// The swap after quitting: the new app takes the old one's place, and the old one is back if the
    /// new one cannot be copied. Run on folders standing in for the apps, with an opener that only
    /// notes what it was given.
    func testTheSwapReplacesTheAppOrPutsTheOldOneBack() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("unify-swap-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let current = root.appendingPathComponent("Applications/Unify.app")
        let new = root.appendingPathComponent("Updates/Unify.app")
        let opened = root.appendingPathComponent("opened.txt")
        let opener = root.appendingPathComponent("opener.sh")
        for (folder, text) in [(current, "old"), (new, "new")] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try text.write(to: folder.appendingPathComponent("version"), atomically: true, encoding: .utf8)
        }
        try "#!/bin/sh\necho \"$1\" > '\(opened.path)'\n".write(to: opener, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: opener.path)

        // A process that has already ended stands in for the quitting app.
        let ended = Process()
        ended.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try ended.run()
        ended.waitUntilExit()

        func swap(from source: URL) throws {
            let process = Updater.installProcess(waitingFor: ended.processIdentifier, new: source, replacing: current, opener: opener.path)
            try process.run()
            process.waitUntilExit()
        }

        try swap(from: new)
        XCTAssertEqual(try String(contentsOf: current.appendingPathComponent("version"), encoding: .utf8), "new")
        XCTAssertFalse(FileManager.default.fileExists(atPath: new.path), "the downloaded copy is cleared away")
        XCTAssertEqual(try String(contentsOf: opened, encoding: .utf8).trimmingCharacters(in: .newlines), current.path, "the app is opened")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: current.deletingLastPathComponent().path)
        XCTAssertEqual(leftovers, ["Unify.app"], "no old copy is left behind")

        try swap(from: root.appendingPathComponent("Missing/Unify.app"))
        XCTAssertEqual(try String(contentsOf: current.appendingPathComponent("version"), encoding: .utf8), "new",
                       "a copy that fails leaves the app that was there")
    }

    /// The latest release on GitHub, downloaded, checked against its notes' SHA-256, unpacked and its
    /// signature checked for Unify's developer: what an update does before the restart.
    func testTheLatestReleaseDownloadsAndPassesItsChecks() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["UNIFY_LIVE"] == "1", "Live tests are opt-in: set UNIFY_LIVE=1.")
        let latest = try await Updater.github("releases/latest")
        let release = try XCTUnwrap(UpdateRules.release(from: latest))
        XCTAssertNotNil(release.sha256)
        let updates = FileManager.default.temporaryDirectory.appendingPathComponent("unify-update-test-\(UUID().uuidString)")
        let folder = updates.appendingPathComponent(release.version)
        defer { try? FileManager.default.removeItem(at: updates) }
        let seen = Fractions()
        let app = try await Updater.prepare(release, in: folder, team: "JSWVC654Q5") { seen.add($0) }
        XCTAssertEqual(Bundle(url: app)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String, release.version)
        XCTAssertEqual(seen.last, 1, accuracy: 0.001, "the download's progress reaches the end")
        XCTAssertThrowsError(try UpdateRules.checkSignature(of: app, version: release.version, team: "AAAAAAAAAA"), "another developer's")

        // Not installed right away: still ready at the next launch, until something is missing or it is installed.
        XCTAssertEqual(Updater.keptApp(of: release, in: updates, newerThan: "1.0.0", team: "JSWVC654Q5")?.path, app.path)
        XCTAssertNil(Updater.keptApp(of: release, in: updates, newerThan: release.version, team: "JSWVC654Q5"), "installed by now")
        try FileManager.default.removeItem(at: app.appendingPathComponent("Contents/Info.plist"))
        XCTAssertNil(Updater.keptApp(of: release, in: updates, newerThan: "1.0.0", team: "JSWVC654Q5"))
    }
}

private final class Fractions: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Double] = []
    func add(_ value: Double) { lock.withLock { values.append(value) } }
    var last: Double { lock.withLock { values.last ?? 0 } }
}
