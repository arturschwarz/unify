import AVFoundation
import CryptoKit
import Foundation
import Network
import Observation
import os
#if os(iOS)
import UIKit
#endif

/// A Sonos room, or several that play as one.
struct SonosRoom: Codable, Equatable, Identifiable {
    let id: String
    let name: String
    /// The speakers in it: one's id stays the same as rooms are grouped and ungrouped.
    var members: [String]?

    func holds(_ speaker: String) -> Bool { id == speaker || members?.contains(speaker) == true }
}

/// The rooms, and the version to ask for changes with.
struct SonosRooms: Decodable {
    let version: String?
    let rooms: [SonosRoom]
}

/// What the Sonos server says of a room: its volume, and what Unify plays there.
struct SonosState: Decodable, Equatable {
    enum Phase: String, Decodable {
        case loading, playing, paused, ended, failed
        /// Something else plays there now.
        case released
    }

    var volume: Int
    var session: String?
    var item: String?
    var state: Phase?
    var position: Double?
    var duration: Double?
}

/// A song as the server is told of it: [id] is this place in the queue, [audio] the file it plays.
struct SonosItem: Encodable, Equatable {
    let id: String
    let audio: String
    let title: String
    let artist: String
    let album: String
    let artwork: String
    let duration: Double

    init(id: String, audio: String, music: Music) {
        self.id = id
        self.audio = audio
        title = music.title
        artist = music.subtitle
        album = music.album
        artwork = music.imageURL?.absoluteString ?? ""
        duration = Double(music.durationMs) / 1000
    }
}

/// What plays in a room, as `SonosPlayback` uses it: the server, or a double in tests.
protocol SonosHost {
    func state(of room: String) async throws -> SonosState
    func play(_ items: [SonosItem], at position: Double, in room: String, session: String) async throws -> SonosState
    func lineUp(_ items: [SonosItem], in room: String, session: String) async throws -> SonosState
    func seek(to position: Double, in room: String, session: String) async throws -> SonosState
    func tell(_ command: String, in room: String, session: String) async throws -> SonosState
    func setVolume(_ volume: Int, in room: String) async throws
    func stopNow(in room: String, session: String)
}

/// The server at home that plays on the Sonos speakers (UnifySonos in this repository), over HTTP.
struct SonosServer: SonosHost, Equatable {
    static let defaultPort = 8674
    let base: URL

    /// A server by its address, with a port or `http://` or without.
    init?(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty,
              var parts = URLComponents(string: text.contains("://") ? text : "http://" + text),
              ["http", "https"].contains(parts.scheme), let host = parts.host, !host.isEmpty else { return nil }
        if parts.port == nil, parts.scheme == "http" { parts.port = Self.defaultPort }
        (parts.path, parts.query, parts.fragment, parts.user, parts.password) = ("", nil, nil, nil, nil)
        guard let url = parts.url else { return nil }
        base = url
    }

    /// A server by what it says of itself on the network: only an address at home is believed.
    init?(announced text: String) {
        guard text.wholeMatch(of: /(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.)[\d.]+:\d+/) != nil else { return nil }
        self.init(text)
    }

    private struct Refusal: Decodable { let error: String }
    private struct Command: Encodable {
        var session: String?
        var items: [SonosItem]?
        var position: Double?
        var volume: Int?
    }

    private static let log = Logger(subsystem: appIdentifier, category: "sonos")
    /// Commands answer at once; a long song takes its time to arrive and be prepared.
    private static let session = make(request: 10, whole: 15)
    private static let uploads = make(request: 600, whole: 1800)
    /// The server answers when the rooms change, or after 25 seconds.
    private static let waiting = make(request: 35, whole: 40)

    private static func make(request: TimeInterval, whole: TimeInterval) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = request
        configuration.timeoutIntervalForResource = whole
        return URLSession(configuration: configuration)
    }

    /// The rooms now; or, given the version last told, once they are others (or after a while the same).
    func rooms(after known: String?) async throws -> SonosRooms {
        var request = request("v1/rooms")
        if let known { request.url?.append(queryItems: [URLQueryItem(name: "known", value: known)]) }
        return try JSONDecoder().decode(SonosRooms.self, from: await send(request, over: Self.waiting))
    }

    func state(of room: String) async throws -> SonosState {
        try JSONDecoder().decode(SonosState.self, from: await send(request("v1/rooms/\(room)")))
    }

    func play(_ items: [SonosItem], at position: Double, in room: String, session: String) async throws -> SonosState {
        try await tell("play", room, Command(session: session, items: items, position: position))
    }

    func lineUp(_ items: [SonosItem], in room: String, session: String) async throws -> SonosState {
        try await tell("upcoming", room, Command(session: session, items: items))
    }

    func seek(to position: Double, in room: String, session: String) async throws -> SonosState {
        try await tell("seek", room, Command(session: session, position: position))
    }

    /// `pause`, `resume` or `stop`.
    func tell(_ command: String, in room: String, session: String) async throws -> SonosState {
        try await tell(command, room, Command(session: session))
    }

    func setVolume(_ volume: Int, in room: String) async throws {
        _ = try await tell("volume", room, Command(volume: volume))
    }

    func has(_ audio: String) async throws -> Bool {
        do {
            _ = try await send(request("v1/audio/\(audio)", "HEAD"))
            return true
        } catch let failure as HTTPFailure where failure.status == 404 {
            return false
        }
    }

    func upload(_ file: URL, as audio: String) async throws {
        let (data, response) = try await Self.reaching { try await Self.uploads.upload(for: request("v1/audio/\(audio)", "PUT"), fromFile: file) }
        try Self.check(data, response)
    }

    /// Stops what plays there before the app quits, waiting a moment at most.
    func stopNow(in room: String, session: String) {
        var stop = request("v1/rooms/\(room)/stop", "POST")
        stop.httpBody = try? JSONEncoder().encode(Command(session: session))
        let done = DispatchSemaphore(value: 0)
        Self.session.dataTask(with: stop) { _, _, _ in done.signal() }.resume()
        _ = done.wait(timeout: .now() + 1.5)
    }

    private func tell(_ command: String, _ room: String, _ body: Command) async throws -> SonosState {
        var request = request("v1/rooms/\(room)/\(command)", "POST")
        request.httpBody = try JSONEncoder().encode(body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return try JSONDecoder().decode(SonosState.self, from: await send(request))
    }

    private func request(_ path: String, _ method: String = "GET") -> URLRequest {
        var request = URLRequest(url: base.appendingPathComponent(path))
        request.httpMethod = method
        return request
    }

    private func send(_ request: URLRequest, over session: URLSession = Self.session) async throws -> Data {
        let (data, response) = try await Self.reaching { try await session.data(for: request) }
        try Self.check(data, response)
        return data
    }

    #if os(macOS)
    private static let settings = "System Settings"
    #else
    private static let settings = "Settings"
    #endif
    private static let notAllowed = "This \(deviceName) keeps Unify off your home network. Allow it in \(settings) › Privacy & Security › Local Network."

    private static func reaching<Answer>(_ work: () async throws -> Answer) async throws -> Answer {
        do {
            return try await work()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError {
            log.notice("server: \(error.code.rawValue, privacy: .public) \(error.localizedDescription, privacy: .public)")
            // What the system says while Unify may not reach the local network, or has not been allowed to yet.
            if error.code == .notConnectedToInternet {
                throw HTTPFailure(notAllowed)
            }
            throw HTTPFailure("The Sonos server does not answer.")
        }
    }

    private static func check(_ data: Data, _ response: URLResponse) throws {
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw HTTPFailure("The Sonos server does not answer.") }
        guard !(200..<300).contains(status) else { return }
        let reason = (try? JSONDecoder().decode(Refusal.self, from: data))?.error
        throw HTTPFailure(reason ?? "The Sonos server answered with an error (\(status)).", status: status)
    }
}

/// A song's audio as a file for the server, under a name that stays the same for the same recording, so
/// that one handed over before (by any of the house's devices) is not sent again.
enum SonosAudio {
    private static let log = Logger(subsystem: appIdentifier, category: "sonos")

    /// Makes sure the server has the song, and gives the name it has it under.
    static func handOver(_ music: Music, to server: SonosServer) async throws -> String {
        let (name, song, local) = try await find(music)
        if try await server.has(name) { return name }
        if let local {
            try await server.upload(local, as: name)
            return name
        }
        let folder = AppFiles.cacheFolder("Sonos").appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let started = Date()
        let track = try await TrackDownloader.download(song, into: folder, quickly: true) { _ in }
        let fetched = Date()
        try await server.upload(folder.appendingPathComponent(track.file), as: name)
        log.notice("\(name, privacy: .public): \(track.bytes, privacy: .public) bytes, fetched in \(fetched.timeIntervalSince(started), format: .fixed(precision: 1), privacy: .public) s, handed over in \(Date().timeIntervalSince(fetched), format: .fixed(precision: 1), privacy: .public) s")
        return name
    }

    /// The song's name on the server, the song to fetch for it, and its file when it is on this device.
    private static func find(_ music: Music) async throws -> (name: String, song: Music, file: URL?) {
        if music.isLocalFile {
            guard let url = await LocalFiles.shared.url(for: music.id) else {
                throw LocalFileFailure(message: "The file of “\(music.title)” is no longer on this \(deviceName).")
            }
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            return (name(of: music.id, bytes: values?.fileSize ?? 0, changed: values?.contentModificationDate), music, url)
        }
        let local = await Downloads.shared.local(for: music.id)
        if music.id.hasPrefix(SoundCloudIDs.track) { return ("sc-" + music.id.dropFirst(SoundCloudIDs.track.count), music, local?.url) }
        if let local, let videoID = local.videoID { return ("yt-" + videoID, music, local.url) }
        if music.id.hasPrefix(YouTubeIDs.track) { return ("yt-" + music.id.dropFirst(YouTubeIDs.track.count), music, local?.url) }
        guard music.id.hasPrefix("spotify:track:") else { throw YouTubeFailure(message: "This item cannot be played.") }
        let query = MatchQuery(key: music.id, title: music.title, artists: music.subtitle, durationMs: music.durationMs, album: music.album)
        guard let videoID = try await TrackMatcher.resolve(query) else { throw NoRecording(title: music.title) }
        return ("yt-" + videoID, music, nil)
    }

    /// A file's name on the server: another one once the file has changed.
    static func name(of id: String, bytes: Int, changed: Date?) -> String {
        let text = "\(id)|\(bytes)|\(Int(changed?.timeIntervalSince1970 ?? 0))"
        return "file-" + SHA256.hash(data: Data(text.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

/// The Sonos server on the home network, and the rooms it knows.
@MainActor
@Observable
final class Sonos {
    static let shared = Sonos()

    private(set) var rooms: [SonosRoom] = []
    /// The server that told the network of itself.
    private(set) var server: SonosServer?
    /// Whether it did not answer when last asked.
    @ObservationIgnored private var isLost = false
    /// What the server calls the rooms as last told.
    @ObservationIgnored private var version: String?
    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var looking: Task<Void, Never>?

    private init() {
        guard NSClassFromString("XCTestCase") == nil else { return }
        look()
        #if os(iOS)
        // Asleep in the background, it heard of nothing.
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.look() }
        }
        #endif
    }

    /// Follows the rooms: the server tells of speakers being grouped and ungrouped as it happens.
    private func look() {
        looking?.cancel()
        looking = Task { [weak self] in
            while !Task.isCancelled, let self {
                // Asked again while there is none, or the one found is gone: it may have a new address.
                if self.server == nil || self.isLost { self.browse() }
                await self.refresh()
                let pause = self.server == nil ? 30 : self.isLost ? 5 : self.version == nil ? 30 : 0
                if pause > 0 { try? await Task.sleep(for: .seconds(pause)) }
            }
        }
    }

    private func browse() {
        browser?.cancel()
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: "_unify-sonos._tcp", domain: nil), using: .tcp)
        self.browser = browser
        browser.browseResultsChangedHandler = { [weak self, weak browser] results, _ in
            let servers = results.compactMap { result -> SonosServer? in
                guard case .bonjour(let text) = result.metadata, let address = text["address"] else { return nil }
                return SonosServer(announced: address)
            }
            guard let first = servers.min(by: { $0.base.absoluteString < $1.base.absoluteString }) else { return }
            Task { @MainActor in
                guard let self, self.browser === browser, self.server != first else { return }
                self.server = first
                (self.isLost, self.version) = (false, nil)
                self.look()
            }
        }
        browser.start(queue: .main)
    }

    private func refresh() async {
        guard let server else { return }
        do {
            let found = try await server.rooms(after: version)
            guard server == self.server else { return }
            if rooms != found.rooms { rooms = found.rooms }
            version = found.version
            isLost = false
        } catch is CancellationError {
            return
        } catch {
            guard server == self.server else { return }
            isLost = true
        }
    }
}

/// Plays the queue in a Sonos room: hands the songs over and passes on what the room does. The
/// queue stays the player's. Requests go out one after another, so the last command stands.
@MainActor
final class SonosPlayback {
    /// A song handed over, and its place in the player's queue.
    struct Entry: Equatable {
        let id: String
        let index: Int
        let music: Music
    }

    /// The songs after the current one that wait on the server: playing goes on through them even
    /// while this device sleeps.
    static let ahead = 3

    let room: SonosRoom
    private let server: any SonosHost
    private let handOver: (Music) async throws -> String
    /// Whether a song was put on in the room and is still Unify's there.
    private(set) var loaded = false
    private(set) var session = ""
    private(set) var current: Entry?
    private var entries: [Entry] = []
    private var handing: [String: Task<String, Error>] = [:]
    private var filling: Task<Void, Never>?
    private var following: Task<Void, Never>?
    private var last: Task<Void, Never>?
    /// Counts the commands given, so an answer from before the latest one is not taken for what it did.
    private var given = 0
    private var volumeWanted: Int?
    private var volumeSet = Date.distantPast
    private var failures = 0

    /// What the room does: asked every second while a song is on.
    var onState: ((SonosState, _ volume: Float?) -> Void)?
    /// The server could not be reached for a while, or can be again (nil).
    var onTrouble: ((String?) -> Void)?

    convenience init(room: SonosRoom, server: SonosServer) {
        self.init(room: room, server: server) { try await SonosAudio.handOver($0, to: server) }
    }

    init(room: SonosRoom, server: any SonosHost, handOver: @escaping (Music) async throws -> String) {
        self.room = room
        self.server = server
        self.handOver = handOver
        following = Task { [weak self] in
            while !Task.isCancelled {
                await self?.ask()
                guard let loaded = self?.loaded else { return }
                try? await Task.sleep(for: .seconds(loaded ? 1 : 4))
            }
        }
    }

    deinit { following?.cancel() }

    /// Puts [music] on, once it is handed over. Nil when another song was asked for meanwhile.
    func play(_ music: Music, index: Int, at position: Double, isWanted: () -> Bool) async throws -> SonosState? {
        filling?.cancel()
        entries = []
        loaded = false
        let audio = try await hand(music)
        guard isWanted() else { return nil }
        let entry = Entry(id: UUID().uuidString, index: index, music: music)
        let identity = UUID().uuidString
        (current, session) = (entry, identity)
        let state = try await send { try await $0.play([SonosItem(id: entry.id, audio: audio, music: music)], at: position, in: $1, session: identity) }
        guard session == identity else { return nil }
        loaded = true
        return state
    }

    /// Hands over the songs that follow, in order, each lined up as soon as it is there. One that cannot
    /// be had ends the line: the player deals with it when it gets there.
    func lineUp(_ songs: [(index: Int, music: Music)]) {
        filling?.cancel()
        guard loaded, let current else { return }
        entries = [current]
        let identity = session
        filling = Task { [weak self] in
            var items: [SonosItem] = []
            var lined: [Entry] = []
            // The songs lined up before are not to follow any more, whatever comes now.
            if songs.isEmpty { _ = try? await self?.send { try await $0.lineUp([], in: $1, session: identity) } }
            for song in songs.prefix(Self.ahead) {
                guard let self, let audio = try? await self.hand(song.music), !Task.isCancelled, identity == self.session else { break }
                let entry = Entry(id: UUID().uuidString, index: song.index, music: song.music)
                items.append(SonosItem(id: entry.id, audio: audio, music: song.music))
                lined.append(entry)
                self.entries = [current] + lined
                let now = items
                _ = try? await self.send { try await $0.lineUp(now, in: $1, session: identity) }
            }
            if items.isEmpty, !songs.isEmpty, !Task.isCancelled { _ = try? await self?.send { try await $0.lineUp([], in: $1, session: identity) } }
        }
    }

    /// The song the room went on to, when it is one of those lined up.
    func advance(to id: String) -> Entry? {
        guard let place = entries.firstIndex(where: { $0.id == id }) else { return nil }
        entries.removeFirst(place)
        current = entries[0]
        return current
    }

    /// Quiet, before another song is put on.
    func hush() {
        filling?.cancel()
        guard loaded else { return }
        loaded = false
        tell("pause")
    }

    func pause() { tell("pause") }
    func resume() { tell("resume") }

    func seek(to position: Double) {
        let identity = session
        perform { try await $0.seek(to: position, in: $1, session: identity) }
    }

    /// Lets go of the song. [quitting] waits for the server to hear it.
    func stop(quitting: Bool = false) {
        filling?.cancel()
        guard loaded else { return }
        loaded = false
        if quitting { return server.stopNow(in: room.id, session: session) }
        tell("stop")
    }

    /// The song there is no longer Unify's.
    func lost() {
        filling?.cancel()
        loaded = false
    }

    /// Ends following the room.
    func leave() {
        onState = nil
        onTrouble = nil
        stop()
        following?.cancel()
    }

    /// Sets the room's volume; while a slider is dragged, only as often as the speaker follows.
    func setVolume(_ volume: Float) {
        volumeSet = Date()
        let waiting = volumeWanted != nil
        volumeWanted = Int((volume * 100).rounded())
        guard !waiting else { return }
        Task {
            while let wanted = volumeWanted {
                try? await server.setVolume(wanted, in: room.id)
                if volumeWanted == wanted { volumeWanted = nil }
            }
            volumeSet = Date()
        }
    }

    private func tell(_ command: String) {
        let identity = session
        perform { try await $0.tell(command, in: $1, session: identity) }
    }

    private func perform(_ work: @escaping (any SonosHost, String) async throws -> SonosState) {
        Task {
            do {
                let (state, latest) = try await sendCounting(work)
                if latest { report(state) }
            } catch let failure as HTTPFailure where failure.status == 409 {
                if loaded { report(SonosState(volume: 0, session: session, state: .released), volume: false) }
            } catch {
                onTrouble?(error.localizedDescription)
            }
        }
    }

    private func send(_ work: @escaping (any SonosHost, String) async throws -> SonosState) async throws -> SonosState {
        try await sendCounting(work).state
    }

    /// Sends one request after those before it; also tells whether no other was given meanwhile.
    private func sendCounting(_ work: @escaping (any SonosHost, String) async throws -> SonosState) async throws -> (state: SonosState, latest: Bool) {
        given += 1
        let number = given
        let before = last
        let (server, room) = (server, room.id)
        let task = Task { () async throws -> SonosState in
            await before?.value
            return try await work(server, room)
        }
        last = Task { _ = try? await task.value }
        let state = try await task.value
        return (state, number == given)
    }

    private func ask() async {
        let number = given
        await last?.value
        do {
            let state = try await server.state(of: room.id)
            if failures >= 4 { onTrouble?(nil) }
            failures = 0
            if number == given { report(state) }
        } catch is CancellationError {
        } catch {
            failures += 1
            if failures == 4 { onTrouble?(error.localizedDescription) }
        }
    }

    private func report(_ state: SonosState, volume: Bool = true) {
        let settled = volumeWanted == nil && Date().timeIntervalSince(volumeSet) > 2
        onState?(state, volume && settled ? Float(state.volume) / 100 : nil)
    }

    /// The song on the server, handed over once however often it is asked for.
    private func hand(_ music: Music) async throws -> String {
        if let running = handing[music.id] { return try await running.value }
        let task = Task { try await handOver(music) }
        handing[music.id] = task
        defer { handing[music.id] = nil }
        return try await task.value
    }
}

#if os(iOS)
/// Plays silence on the iPhone while the music plays on Sonos: iOS would otherwise put the app to sleep
/// with the screen locked, and take its controls off the lock screen.
@MainActor
final class SonosKeepAlive {
    private lazy var silence: AVAudioPlayer? = {
        let player = try? AVAudioPlayer(data: Self.wav)
        player?.numberOfLoops = -1
        return player
    }()

    func set(_ on: Bool) {
        if on {
            guard silence?.isPlaying != true else { return }
            try? AVAudioSession.sharedInstance().setActive(true)
            silence?.play()
        } else {
            silence?.pause()
        }
    }

    /// Two seconds of nothing, 8 kHz, 16 bits, one channel.
    private static let wav: Data = {
        let bytes = 32_000
        func number<Number: FixedWidthInteger>(_ value: Number) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        var wav = Data("RIFF".utf8)
        wav += number(UInt32(36 + bytes))
        wav += Data("WAVEfmt ".utf8)
        wav += number(UInt32(16))
        wav += number(UInt16(1))
        wav += number(UInt16(1))
        wav += number(UInt32(8000))
        wav += number(UInt32(16_000))
        wav += number(UInt16(2))
        wav += number(UInt16(16))
        wav += Data("data".utf8)
        wav += number(UInt32(bytes))
        return wav + Data(count: bytes)
    }()
}
#else
/// Keeps the Mac from falling asleep, its display aside, while the music plays on Sonos: nothing sounds here
/// to keep it up, and the songs that follow have to be handed over.
@MainActor
final class SonosKeepAlive {
    private var activity: NSObjectProtocol?

    func set(_ on: Bool) {
        if on, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Music plays on Sonos")
        } else if !on, let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
    }
}
#endif
