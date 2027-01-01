import XCTest

/// The player's side of Sonos, against a made-up server; and, with UNIFY_SONOS, against a real one.
@MainActor
final class SonosTests: XCTestCase {
    /// A server whose speaker does what it is told at once, and goes on to the next song when told to.
    private final class Host: SonosHost, @unchecked Sendable {
        var state = SonosState(volume: 20)
        var items: [SonosItem] = []
        var told: [String] = []
        var volumes: [Int] = []
        var unreachable = false

        private func answer(_ change: () -> Void = {}) throws -> SonosState {
            if unreachable { throw HTTPFailure("The Sonos server does not answer.") }
            change()
            return state
        }

        func state(of room: String) async throws -> SonosState { try answer() }

        func play(_ items: [SonosItem], at position: Double, in room: String, session: String) async throws -> SonosState {
            try answer {
                self.items = items
                told.append("play \(items[0].title) \(Int(position))")
                state = SonosState(volume: state.volume, session: session, item: items[0].id, state: .playing, position: position, duration: 100)
            }
        }

        func lineUp(_ items: [SonosItem], in room: String, session: String) async throws -> SonosState {
            try answer { self.items = Array(self.items.prefix(1)) + items }
        }

        func seek(to position: Double, in room: String, session: String) async throws -> SonosState {
            try answer { state.position = position }
        }

        func tell(_ command: String, in room: String, session: String) async throws -> SonosState {
            try answer {
                told.append(command)
                if command == "pause" { state.state = .paused }
                if command == "resume" { state.state = .playing }
                if command == "stop" { state.state = .released }
            }
        }

        func setVolume(_ volume: Int, in room: String) async throws {
            volumes.append(volume)
            state.volume = volume
        }

        func stopNow(in room: String, session: String) {}

        /// The song ends: the next one, or nothing.
        func goOver() {
            guard items.count > 1 else { return state.state = .ended }
            items.removeFirst()
            state.item = items[0].id
            state.position = 0
        }
    }

    private let room = SonosRoom(id: "RINCON_A", name: "Kitchen")
    private func songs(_ count: Int) -> [Music] {
        (1...count).map { Music(id: "youtube:track:\($0)", title: "Song \($0)", subtitle: "Artist", kind: .track, durationMs: 90_000) }
    }

    private func until(_ what: String, _ seconds: Double = 5, _ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() > end { return XCTFail("not in time: \(what)") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func playing(_ host: Host, _ music: [Music], handOver: @escaping (Music) async throws -> String = { $0.title }) async throws -> Player {
        let player = Player(resumeFile: nil)
        player.repeatMode = .off
        player.move(to: SonosPlayback(room: room, server: host, handOver: handOver))
        player.play(music, startAt: 0)
        try await until("playing") { player.isPlaying }
        return player
    }

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: "player.repeat")
    }

    func testTheQueuePlaysOnInTheRoom() async throws {
        let host = Host()
        let player = try await playing(host, songs(6))
        XCTAssertNil(player.engine.currentItem, "nothing plays on this device")
        XCTAssertNil(player.videoID)
        try await until("three songs lined up") { host.items.map(\.title) == ["Song 1", "Song 2", "Song 3", "Song 4"] }
        XCTAssertEqual(player.duration, 100, "the length of what plays, not of its listing")

        host.goOver()
        try await until("the next song") { player.index == 1 }
        XCTAssertTrue(player.isPlaying)
        try await until("the line moves on") { host.items.map(\.title) == ["Song 2", "Song 3", "Song 4", "Song 5"] }
        XCTAssertEqual(host.told, ["play Song 1 0"], "the room went on by itself")

        player.addToQueue([Music(id: "youtube:track:9", title: "Added", subtitle: "", kind: .track)])
        try await until("the added song is next") { host.items.map(\.title) == ["Song 2", "Added", "Song 3", "Song 4"] }
        player.repeatMode = .one
        try await until("one song over and over") { host.items.map(\.title) == ["Song 2", "Song 2", "Song 2", "Song 2"] }
        host.goOver()
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertEqual(player.index, 1)
        XCTAssertTrue(player.isPlaying)
    }

    func testControlsAndWhatHappensElsewhere() async throws {
        let host = Host()
        let player = try await playing(host, songs(2))
        player.togglePlayPause()
        XCTAssertFalse(player.isPlaying)
        try await until("paused") { host.state.state == .paused }
        player.seek(to: 42)
        try await until("moved") { host.state.position == 42 }
        player.togglePlayPause()
        try await until("resumed") { host.state.state == .playing }

        // Paused and turned up from the Sonos app.
        host.state.state = .paused
        host.state.volume = 35
        try await until("follows") { !player.isPlaying && player.volume == 0.35 }
        XCTAssertEqual(host.volumes, [], "the room's own volume is not sent back")
        player.volume = 0.1
        try await until("volume") { host.volumes.last == 10 }

        // Something else plays there; Play takes the room back where the song was.
        host.state.session = "another"
        try await until("lost") { player.position == 42 && !player.isPlaying }
        try await Task.sleep(for: .seconds(1.2))
        player.togglePlayPause()
        try await until("back") { host.told.last == "play Song 1 42" }
    }

    func testTheSongMovesBetweenThisDeviceAndTheRoom() async throws {
        let volume = UserDefaults.standard.object(forKey: "player.volume")
        defer { UserDefaults.standard.set(volume, forKey: "player.volume") }
        let host = Host()
        let player = Player(resumeFile: nil)
        player.volume = 0.6
        player.restore(PlaybackResume(queue: songs(3), index: 1, position: 30, context: nil))
        player.move(to: SonosPlayback(room: room, server: host, handOver: { $0.title }))
        XCTAssertFalse(player.isLoading, "a paused song stays paused")
        XCTAssertEqual(player.sonosRoom, room)
        player.togglePlayPause()
        try await until("on from there") { host.told == ["play Song 2 30"] }
        try await until("the room's volume") { player.volume == 0.2 }
        player.togglePlayPause()
        player.move(to: nil)
        XCTAssertNil(player.sonosRoom)
        XCTAssertEqual(player.volume, 0.6)
        XCTAssertEqual(player.index, 1)
        XCTAssertEqual(player.position, 30, accuracy: 2)
        try await until("stopped there") { host.told.last == "stop" }
    }

    func testPausingASongOnItsWay() async throws {
        let host = Host()
        let player = Player(resumeFile: nil)
        player.move(to: SonosPlayback(room: room, server: host) { music in
            try await Task.sleep(for: .milliseconds(300))
            return music.title
        })
        player.play(songs(2), startAt: 0)
        player.togglePlayPause()
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(host.told, [])
        XCTAssertFalse(player.isPlaying || player.isLoading)
        // The latest choice stands.
        player.jump(to: 0)
        player.jump(to: 1)
        try await until("the second") { player.isPlaying }
        XCTAssertEqual(host.told, ["play Song 2 0"])
    }

    func testAServerThatGoesAwayAndASongThatCannotBeHad() async throws {
        let host = Host()
        struct Missing: LocalizedError { var errorDescription: String? { "No recording." } }
        let player = try await playing(host, songs(3)) { music in
            if music.title == "Song 2" { throw Missing() }
            return music.title
        }
        host.goOver()
        try await until("the song that cannot be had is passed over", 8) { player.index == 2 && player.isPlaying }
        host.unreachable = true
        try await until("says so", 10) { player.message == "The Sonos server does not answer." }
        XCTAssertFalse(player.isPlaying)
        host.unreachable = false
        try await until("goes on", 5) { player.message == nil && player.isPlaying }
    }

    func testAddressesAndNames() {
        XCTAssertEqual(SonosServer(" 192.168.1.20 ")?.base.absoluteString, "http://192.168.1.20:8674")
        XCTAssertEqual(SonosServer("pi.local:9000/x?y")?.base.absoluteString, "http://pi.local:9000")
        XCTAssertEqual(SonosServer("https://music.example/")?.base.absoluteString, "https://music.example")
        XCTAssertEqual(SonosServer(announced: "192.168.1.20:8674")?.base.absoluteString, "http://192.168.1.20:8674")
        for elsewhere in ["8.8.8.8:80", "evil.example:80", "192.168.1.20", "192.168.1.20:80/x", ""] { XCTAssertNil(SonosServer(announced: elsewhere)) }
        XCTAssertNil(SonosServer(""))
        XCTAssertNil(SonosServer("ftp://pi"))
        let date = Date(timeIntervalSince1970: 1)
        let name = SonosAudio.name(of: "file:/Ä b.mp3", bytes: 5, changed: date)
        XCTAssertNotNil(name.range(of: "^file-[0-9a-f]{32}$", options: .regularExpression))
        XCTAssertNotEqual(name, SonosAudio.name(of: "file:/Ä b.mp3", bytes: 6, changed: date))
    }

    /// Songs found and read from YouTube Music without an account, played by a real speaker: UNIFY_SONOS is the
    /// server's address and UNIFY_SONOS_ROOM the exact name of the only room this may play in.
    /// The file read over several connections is the one read in order. Needs the network, no account.
    func testLiveQuickDownloadIsTheSameFile() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["UNIFY_LIVE"] == "1", "Live tests are opt-in: set UNIFY_LIVE=1.")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (quick, plain) = (folder.appendingPathComponent("quick"), folder.appendingPathComponent("plain"))
        var began = Date()
        try await YouTubeResourceLoader(videoID: "fa5IWHDbftI").downloadQuickly(to: quick, patience: 0)
        print("quick: \(Date().timeIntervalSince(began)) s")
        began = Date()
        try await YouTubeResourceLoader(videoID: "fa5IWHDbftI").download(to: plain)
        print("plain: \(Date().timeIntervalSince(began)) s")
        let data = try Data(contentsOf: quick)
        XCTAssertGreaterThan(data.count, 1_000_000)
        XCTAssertEqual(data, try Data(contentsOf: plain))
    }

    func testLiveOnARealSpeaker() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["UNIFY_SONOS"], let name = environment["UNIFY_SONOS_ROOM"] else {
            throw XCTSkip("set UNIFY_SONOS and UNIFY_SONOS_ROOM")
        }
        let server = try XCTUnwrap(SonosServer(address))
        let rooms = try await server.rooms(after: nil).rooms
        let room = try XCTUnwrap(rooms.first { $0.name == name }, "\(name) is not a room of its own now")
        let found = try await YouTubeMusic.shared.search("daft punk one more time")
        let tracks = Array(found.filter { $0.kind == .track }.prefix(3))
        XCTAssertEqual(tracks.count, 3)
        let player = Player(resumeFile: nil)
        player.repeatMode = .off
        player.move(to: SonosPlayback(room: room, server: server))
        defer { player.move(to: nil) }
        let asked = Date()
        player.play(tracks, startAt: 0)
        try await until("playing: \(player.message ?? "")", 40) { player.isPlaying && player.position > 2 }
        print("SONOS started after \(Date().timeIntervalSince(asked)) s, \(player.duration) s long")
        try await Task.sleep(for: .seconds(12))
        player.seek(to: player.duration - 6)
        try await until("the next song", 20) { player.index == 1 && player.position > 2 }
        player.togglePlayPause()
        try await Task.sleep(for: .seconds(2))
        let paused = player.position
        XCTAssertFalse(player.isPlaying)
        player.togglePlayPause()
        try await until("on from there", 8) { player.isPlaying && player.position > paused + 1 }
        player.next()
        let skipped = Date()
        try await until("the third", 30) { player.index == 2 && player.isPlaying && player.position > 2 }
        print("SONOS third \(tracks[2].title): index \(player.index ?? -1), playing \(player.isPlaying), loading \(player.isLoading), at \(player.position), \(player.message ?? "no message"), \(Date().timeIntervalSince(skipped)) s")
        XCTAssertNil(player.message)
    }
}
