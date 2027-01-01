import AVFoundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import MediaPlayer
import Observation

/// How each kind of track becomes audio. A downloaded song plays from its file. Otherwise Spotify
/// supplies metadata only: its tracks play through their YouTube Music match. SoundCloud streams are
/// plain MP3 or unencrypted HLS.
enum PlaybackSource {
    struct Prepared {
        let item: AVPlayerItem
        let loader: YouTubeResourceLoader?
        /// The YouTube video that plays, when the audio comes from YouTube Music.
        let videoID: String?
    }

    static func prepare(_ music: Music) async throws -> Prepared {
        // An audio file on this Mac plays from wherever it is now.
        if music.isLocalFile {
            guard let url = await LocalFiles.shared.url(for: music.id) else {
                throw LocalFileFailure(message: "The file of “\(music.title)” is no longer on this \(deviceName).")
            }
            return Prepared(item: AVPlayerItem(asset: AVURLAsset(url: url)), loader: nil, videoID: nil)
        }
        // A downloaded song plays from its file, with or without the network.
        if let local = await Downloads.shared.local(for: music.id) {
            return Prepared(item: AVPlayerItem(asset: AVURLAsset(url: local.url)), loader: nil, videoID: local.videoID)
        }
        if music.id.hasPrefix(YouTubeIDs.track) {
            return try await youtube(String(music.id.dropFirst(YouTubeIDs.track.count)))
        }
        if music.id.hasPrefix(SoundCloudIDs.track), let id = Int64(music.id.dropFirst(SoundCloudIDs.track.count)) {
            let stream = try await SoundCloud.shared.stream(id)
            return Prepared(item: AVPlayerItem(asset: AVURLAsset(url: stream.url)), loader: nil, videoID: nil)
        }
        if music.id.hasPrefix("spotify:track:") {
            let query = MatchQuery(key: music.id, title: music.title, artists: music.subtitle, durationMs: music.durationMs, album: music.album)
            guard let videoID = try await TrackMatcher.resolve(query) else {
                throw YouTubeFailure(message: "No YouTube Music recording matches “\(music.title)”.")
            }
            return try await youtube(videoID)
        }
        throw YouTubeFailure(message: "This item cannot be played.")
    }

    private static func youtube(_ videoID: String) async throws -> Prepared {
        // Resolved before the item exists, so an unplayable video fails here with its reason.
        _ = try await YouTubeMusic.shared.stream(videoID)
        let (asset, loader) = YouTubeResourceLoader.asset(videoID: videoID)
        return Prepared(item: AVPlayerItem(asset: asset), loader: loader, videoID: videoID)
    }
}

/// What was playing when the app last quit: the queue, the song in it and where it stopped. The
/// next launch shows that song paused there, and Play picks up from that point.
struct PlaybackResume: Codable, Equatable {
    var queue: [Music]
    var index: Int
    var position: Double
    var context: Music?
    /// With shuffle on, where each song of the queue stood before it was shuffled; nil when it was not.
    var shuffleOrder: [Int]? = nil
    /// How many songs after the current one were added with Add to Queue; nil for none.
    var queued: Int? = nil

    var current: Music? { queue.indices.contains(index) ? queue[index] : nil }

    static func read(from file: URL) -> PlaybackResume? {
        AppFiles.read(PlaybackResume.self, from: file).flatMap { $0.current == nil ? nil : $0 }
    }
}

/// What happens at the end of a track, and of the queue.
enum RepeatMode: String, CaseIterable {
    /// The queue plays once and stops after its last track.
    case off
    /// After the last track the queue starts again from the first.
    case all
    /// The current track plays again each time it ends.
    case one

    /// The mode the repeat button turns to next: off, the whole list, one song, off again.
    var cycled: RepeatMode {
        switch self {
        case .off: .all
        case .all: .one
        case .one: .off
        }
    }

    /// The place in a queue of `count` tracks that follows `index`: when a track ends by itself
    /// (`automatic`), or when Next is chosen. Nil when nothing follows. Repeat One holds a track only
    /// as it ends; Next still moves on.
    func following(_ index: Int, count: Int, automatic: Bool) -> Int? {
        guard count > 0 else { return nil }
        if automatic, self == .one { return index }
        if index + 1 < count { return index + 1 }
        return self == .all ? 0 : nil
    }
}

/// A queue's shuffled order: places in the order it had, and the way back to that order.
enum QueueShuffle {
    /// The places 0..<count with `first` at the start, then those in `kept` as they are (the songs
    /// added with Add to Queue), and the others after them at random.
    static func order(count: Int, first: Int, kept: [Int] = []) -> [Int] {
        guard (0..<count).contains(first) else { return Array(0..<count).shuffled() }
        let leading = [first] + kept.filter { $0 != first && (0..<count).contains($0) }
        let taken = Set(leading)
        return leading + (0..<count).filter { !taken.contains($0) }.shuffled()
    }

    /// The items in `order`: the shuffled queue.
    static func apply<Item>(_ order: [Int], to items: [Item]) -> [Item]? {
        guard isValid(order, count: items.count) else { return nil }
        return order.map { items[$0] }
    }

    /// The items of a queue shuffled in `order`, put back in the order they had.
    static func unshuffle<Item>(_ items: [Item], order: [Int]) -> [Item]? {
        guard isValid(order, count: items.count), let first = items.first else { return nil }
        var original = Array(repeating: first, count: items.count)
        for (place, from) in order.enumerated() { original[from] = items[place] }
        return original
    }

    /// The places of `songs` in the order `listed` has them: what a list's page shows. Songs it no
    /// longer has go last; a song listed twice keeps the order its places had.
    static func arrangement(of songs: [Music], listed: [Music]) -> [Int] {
        var rank: [String: Int] = [:]
        for (place, song) in listed.enumerated() where rank[song.id] == nil { rank[song.id] = place }
        // `sorted` is not stable: the place breaks ties.
        return songs.indices.sorted { a, b in
            let first = rank[songs[a].id] ?? Int.max, second = rank[songs[b].id] ?? Int.max
            return first == second ? a < b : first < second
        }
    }

    /// Whether `order` holds each place of a queue of `count` songs exactly once.
    static func isValid(_ order: [Int], count: Int) -> Bool {
        order.count == count && Set(order) == Set(0..<count)
    }
}

/// The queue and the AVPlayer that plays it, with the system's Now Playing and media keys.
@MainActor
@Observable
final class Player {
    static let shared = Player()

    private(set) var queue: [Music] = []
    private(set) var index: Int?
    private(set) var isPlaying = false
    private(set) var isLoading = false
    private(set) var position: Double = 0
    private(set) var duration: Double = 0
    private(set) var message: String?
    /// The YouTube video the current track's audio comes from: at once for a YouTube Music track,
    /// once the audio is loaded for a match.
    private(set) var videoID: String?
    /// Whether that video has a music video. Asked as the track loads, not when the large player
    /// opens, so that the player slides in with its video button already in place.
    private(set) var hasMusicVideo = false
    /// Video or cover as chosen on the large player for this track; nil follows the setting.
    var videoChoice: Bool?
    /// The playlist the queue was started from, when it was one.
    @ObservationIgnored private(set) var context: Music?
    /// Called once for each track heard long enough to count, with the playlist it was played from.
    @ObservationIgnored var onListened: ((Music, Music?) -> Void)?
    /// Called each time a song starts: chosen, the next one, or crossfaded into.
    @ObservationIgnored var onTrackStarted: (() -> Void)?
    /// The songs of the list the queue was started from, in the order its page shows them now; nil
    /// when the list is not known without a request. Turning shuffle off plays the queue in this order.
    @ObservationIgnored var listedOrder: (@MainActor (Music) -> [Music]?)?
    @ObservationIgnored private var listened = false
    var volume: Float = UserDefaults.standard.object(forKey: "player.volume") as? Float ?? 0.8 {
        didSet {
            // On Sonos it is the room's volume, and this device's own is kept for when the music comes back.
            if let sonos {
                if !takingVolume { sonos.setVolume(volume) }
                return
            }
            // During a crossfade the fade sets the players' volumes, from this one.
            if fading == nil { engine.volume = volume }
            UserDefaults.standard.set(volume, forKey: "player.volume")
        }
    }

    /// The output device Unify plays through, by its Core Audio id; nil follows the Mac's sound settings.
    /// Only Unify's sound goes there. A device that is gone is let go of (see `AudioOutputs`).
    var outputDevice: String? = UserDefaults.standard.string(forKey: "player.outputDevice") {
        didSet {
            UserDefaults.standard.set(outputDevice, forKey: "player.outputDevice")
            #if os(macOS)
            for player in [engine, fading?.player, standby?.player].compactMap({ $0 }) { player.audioOutputDeviceUniqueID = outputDevice }
            #endif
        }
    }

    var repeatMode = RepeatMode(rawValue: UserDefaults.standard.string(forKey: "player.repeat") ?? "") ?? .off {
        didSet {
            UserDefaults.standard.set(repeatMode.rawValue, forKey: "player.repeat")
            #if os(iOS)
            updateModes()
            #endif
            lineUp()
        }
    }

    /// With shuffle on, where each song of the queue stood before it was shuffled.
    private(set) var shuffleOrder: [Int]?
    /// How many songs right after the current one were added with Add to Queue and are still to come.
    /// Songs added later go after them; the rest of the list follows them all.
    private(set) var queued = 0
    var isShuffled: Bool { shuffleOrder != nil }

    var current: Music? { index.flatMap { queue.indices.contains($0) ? queue[$0] : nil } }
    /// Whether Next leads anywhere: to the next track, or back to the first with Repeat All.
    var hasNext: Bool { index.flatMap { repeatMode.following($0, count: queue.count, automatic: false) } != nil }

    /// The player of the current track. A crossfade hands the current track to another player, so
    /// whatever follows the audio asks for this each time rather than keeping it.
    @ObservationIgnored private(set) var engine = Player.makeEngine()
    /// Plays the queue in a Sonos room instead of `engine`, while one is chosen.
    @ObservationIgnored private var sonos: SonosPlayback?
    /// The Sonos room chosen, as it was then.
    private var chosenRoom: SonosRoom?
    /// The Sonos room the music plays in, with those grouped with it now; nil for this device.
    var sonosRoom: SonosRoom? {
        chosenRoom.map { chosen in Sonos.shared.rooms.first { $0.holds(chosen.id) } ?? chosen }
    }
    /// Set while the room's own volume is taken over, so it is not sent back.
    @ObservationIgnored private var takingVolume = false
    @ObservationIgnored private let keepAlive = SonosKeepAlive()
    /// Whether the current song is loaded, here or in the Sonos room, and not only shown.
    private var isLoaded: Bool { sonos.map(\.loaded) ?? (engine.currentItem != nil) }
    /// Counts the crossfades that gave the current track a new `engine`, so views that hold on to the
    /// player (the AirPlay picker) take the new one.
    private(set) var engineChanges = 0
    @ObservationIgnored let meter = SignalMeter()
    @ObservationIgnored private(set) var loader: YouTubeResourceLoader?
    /// The next track, made ready in a player of its own as the current one nears its end.
    @ObservationIgnored private var standby: (index: Int, music: Music, player: AVPlayer, prepared: PlaybackSource.Prepared)?
    @ObservationIgnored private var preparing: Task<Void, Never>?
    /// The next track as last made ready or tried: one that cannot be prepared is not asked for again.
    @ObservationIgnored private var standbyTried: (index: Int, music: Music)?
    /// The track fading out under the next one, and what reads its audio.
    @ObservationIgnored private var fading: (player: AVPlayer, loader: YouTubeResourceLoader?)?
    @ObservationIgnored private var fade: Task<Void, Never>?
    /// Where the restored song starts when Play loads it: the point it stopped at when the app quit,
    /// or wherever the slider was moved to since.
    @ObservationIgnored private var resumeAt: (index: Int, seconds: Double)?
    /// Where the last played song is kept between launches; nil under tests.
    @ObservationIgnored private let resumeFile: URL?
    @ObservationIgnored private var terminationObserver: NSObjectProtocol?
    @ObservationIgnored private var generation = 0
    /// While a seek is under way, the periodic time still reports the old position; it is ignored
    /// until the seek completes, so the position does not jump back and forth.
    @ObservationIgnored private var seeking = false
    @ObservationIgnored private var seeks = 0
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var failureObserver: NSObjectProtocol?
    @ObservationIgnored private var rateObservation: NSKeyValueObservation?
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var artwork: (URL, MPMediaItemArtwork)?

    init(resumeFile: URL? = NSClassFromString("XCTestCase") != nil ? nil
            : AppFiles.cacheFolder("Playback").appendingPathComponent("last-played.json")) {
        self.resumeFile = resumeFile
        #if os(macOS)
        // A device chosen last time that is not there now (headphones off): the Mac's choice.
        if let chosen = outputDevice, !AudioOutputs.read().contains(where: { $0.id == chosen }) {
            outputDevice = nil
            UserDefaults.standard.removeObject(forKey: "player.outputDevice")
        }
        engine.audioOutputDeviceUniqueID = outputDevice
        #else
        // Music, on with the screen locked and in the background, and through AirPlay.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, policy: .longFormAudio)
        #endif
        engine.volume = volume
        attach(engine)
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, (note.object as? AVPlayerItem) === self.engine.currentItem else { return }
                self.trackEnded()
            }
        }
        failureObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, (note.object as? AVPlayerItem) === self.engine.currentItem else { return }
                let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
                self.message = error?.localizedDescription ?? "Playback stopped."
            }
        }
        setUpRemoteCommands()
        if let resumeFile {
            if let saved = PlaybackResume.read(from: resumeFile) { restore(saved) }
            #if os(macOS)
            terminationObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.saveResume()
                    // Without the app there is nobody to choose the next song.
                    self?.sonos?.stop(quitting: true)
                }
            }
            #else
            // An iPhone app is ended without notice once in the background: it is kept on the way there.
            terminationObserver = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.saveResume() }
            }
            #endif
        }
    }

    // MARK: Picking up where it stopped

    /// The song playing (or paused) now and where it is, for the next launch; nil with nothing queued.
    var resumeState: PlaybackResume? {
        guard let index, queue.indices.contains(index) else { return nil }
        var seconds = position
        if engine.currentItem != nil {
            let now = engine.currentTime().seconds
            if now.isFinite { seconds = now }
        } else if let resumeAt, resumeAt.index == index {
            seconds = resumeAt.seconds
        }
        return PlaybackResume(queue: queue, index: index, position: max(0, seconds), context: context, shuffleOrder: shuffleOrder,
                              queued: queued > 0 ? queued : nil)
    }

    /// Shows [saved]'s song paused where it stopped, without loading it: Play does that. Whatever
    /// played before stops.
    func restore(_ saved: PlaybackResume) {
        guard let music = saved.current else { return }
        generation += 1
        seeks += 1
        seeking = false
        isLoading = false
        message = nil
        videoID = nil
        hasMusicVideo = false
        videoChoice = nil
        listened = false
        endCrossfade()
        dropStandby()
        loader?.cancelAll()
        loader = nil
        engine.pause()
        engine.replaceCurrentItem(with: nil)
        sonos?.stop()
        if sonos != nil { setPlaying(false) }
        queue = saved.queue
        index = saved.index
        context = saved.context
        shuffleOrder = saved.shuffleOrder.flatMap { QueueShuffle.isValid($0, count: saved.queue.count) ? $0 : nil }
        queued = max(0, min(saved.queued ?? 0, saved.queue.count - saved.index - 1))
        duration = Double(music.durationMs) / 1000
        position = duration > 0 ? min(saved.position, duration) : saved.position
        resumeAt = (saved.index, position)
        updateNowPlaying()
    }

    /// Keeps the song and where it stopped, or forgets them when nothing is queued.
    func saveResume() {
        guard let resumeFile else { return }
        if let state = resumeState {
            AppFiles.write(state, to: resumeFile)
        } else {
            try? FileManager.default.removeItem(at: resumeFile)
        }
    }

    /// Follows [player]'s time and state as those of the current track.
    private func attach(_ player: AVPlayer) {
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time) }
        }
        rateObservation = player.observe(\.timeControlStatus) { [weak self] player, _ in
            let status = player.timeControlStatus
            Task { @MainActor in
                guard let self, player === self.engine else { return }
                self.isPlaying = status != .paused
                self.updateNowPlaying()
            }
        }
    }

    private func detach(_ player: AVPlayer) {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        rateObservation = nil
    }

    // MARK: Controls

    /// Plays `tracks` from `start`; `shuffled` plays them in a random order instead, from a random
    /// song, with shuffle on so that turning it off brings the order back.
    func play(_ tracks: [Music], startAt start: Int, context: Music? = nil, shuffled: Bool = false) {
        let playable = tracks.filter { $0.kind == .track }
        guard !playable.isEmpty else { return }
        let target = tracks.indices.contains(start) ? tracks[start] : playable[0]
        self.context = context
        queued = 0
        if shuffled {
            let order = QueueShuffle.order(count: playable.count, first: Int.random(in: playable.indices))
            queue = QueueShuffle.apply(order, to: playable) ?? playable
            shuffleOrder = order
            load(0)
        } else {
            queue = playable
            shuffleOrder = nil
            load(playable.firstIndex { $0 == target } ?? 0)
        }
    }

    /// Turns shuffle on or off for the queue playing. On, the current song stays and the others
    /// follow it at random; off, the queue goes back to the order its list's page shows now (or to
    /// the order it was started in, when that list is not known), still at the current song.
    func toggleShuffle() {
        guard let index, queue.indices.contains(index) else { return }
        // The songs added with Add to Queue stay right after the current one either way.
        let added = (index + 1)..<min(index + 1 + queued, queue.count)
        let now: Int
        if let order = shuffleOrder {
            guard let original = QueueShuffle.unshuffle(queue, order: order) else { return }
            let current = order[index]
            let kept = added.map { order[$0] }
            let listed = context.flatMap { listedOrder?($0) }
            var arranged = listed.map { QueueShuffle.arrangement(of: original, listed: $0) } ?? Array(original.indices)
            let keptSet = Set(kept)
            arranged.removeAll { keptSet.contains($0) }
            guard let place = arranged.firstIndex(of: current) else { return }
            arranged.insert(contentsOf: kept, at: place + 1)
            queue = arranged.map { original[$0] }
            shuffleOrder = nil
            now = place
        } else {
            guard queue.count > 1 else { return }
            let order = QueueShuffle.order(count: queue.count, first: index, kept: Array(added))
            queue = QueueShuffle.apply(order, to: queue) ?? queue
            shuffleOrder = order
            now = 0
        }
        // The song plays on; only its place in the queue changes, and with it what comes next.
        if resumeAt?.index == index { resumeAt?.index = now }
        self.index = now
        dropStandby()
        lineUp()
        #if os(iOS)
        updateNowPlaying()
        #endif
    }

    /// Plays `songs` after the current one, after those added before them, and before the rest of the
    /// list. With nothing queued they become the queue, waiting for Play.
    func addToQueue(_ songs: [Music]) {
        let tracks = songs.filter { $0.kind == .track }
        guard !tracks.isEmpty else { return }
        guard let index, queue.indices.contains(index) else {
            restore(PlaybackResume(queue: tracks, index: 0, position: 0, context: nil))
            return
        }
        let place = min(index + 1 + queued, queue.count)
        if let order = shuffleOrder {
            // Shuffled, they stand at the end of the order the list had: turning shuffle off keeps
            // them after the current song all the same.
            shuffleOrder = Array(order[..<place]) + Array(order.count..<(order.count + tracks.count)) + Array(order[place...])
        }
        queue.insert(contentsOf: tracks, at: place)
        queued += tracks.count
        // A next song made ready for a crossfade is no longer the next one.
        dropStandby()
        lineUp()
    }

    /// Counts down the songs added with Add to Queue as playback moves on to them; going anywhere
    /// else leaves none of them waiting next.
    private func moveQueued(to position: Int) {
        guard let index else { return }
        queued = Self.queued(queued, movingFrom: index, to: position)
    }

    /// The songs added with Add to Queue still waiting when playback moves from `index` to `position`.
    nonisolated static func queued(_ queued: Int, movingFrom index: Int, to position: Int) -> Int {
        if position == index { return queued }
        return position == index + 1 ? max(queued - 1, 0) : 0
    }

    /// Plays the song restored from the last launch, from where it stopped. Nothing happens if a
    /// song is already loaded or loading, or nothing was restored.
    func playRestored() {
        guard !isLoaded, !isLoading, let index, queue.indices.contains(index) else { return }
        load(index)
    }

    func togglePlayPause() {
        if sonos != nil {
            if isPlaying || isLoading { pause() } else { resume() }
        } else if engine.currentItem == nil || engine.timeControlStatus == .paused {
            resume()
        } else {
            pause()
        }
    }

    private func resume() {
        guard isLoaded else {
            if let index, sonos == nil || !isLoading { load(index) }
            return
        }
        if let sonos {
            setPlaying(true)
            sonos.resume()
        } else {
            engine.play()
        }
    }

    private func pause() {
        if let sonos {
            if isLoading, !sonos.loaded, let index {
                // Not put on yet: it is not, once it is handed over.
                generation += 1
                isLoading = false
                resumeAt = (index, position)
            }
            setPlaying(false)
            if sonos.loaded { sonos.pause() }
        } else {
            endCrossfade()
            engine.pause()
        }
    }

    func next() {
        guard let index, let following = repeatMode.following(index, count: queue.count, automatic: false) else { return }
        load(following)
    }

    func cycleRepeat() { repeatMode = repeatMode.cycled }

    /// The track played to its end: the next one starts, the same one again, or playback stops.
    private func trackEnded() {
        guard let index, let following = repeatMode.following(index, count: queue.count, automatic: true) else {
            isPlaying = false
            return
        }
        if following == index, sonos == nil {
            // The same item plays again from its start, without loading it anew; it counts as heard again.
            listened = false
            seek(to: 0)
            engine.play()
        } else {
            load(following)
        }
    }

    /// Past the first three seconds, back to the start of the song; otherwise the song before.
    func previous() {
        guard let index else { return }
        if position > 3 || index == 0 {
            seek(to: 0)
        } else {
            load(index - 1)
        }
    }

    /// The song Next goes to, and the one before the current one: the covers on either side of it.
    var upcoming: Music? { index.flatMap { repeatMode.following($0, count: queue.count, automatic: false) }.map { queue[$0] } }
    var preceding: Music? { index.flatMap { $0 > 0 ? queue[$0 - 1] : nil } }

    /// Plays the song before, also when the current one has played for a while, which Previous starts again.
    func playPreceding() {
        if let index, index > 0 { load(index - 1) }
    }

    func seek(to seconds: Double) {
        if !isLoaded, let index, sonos != nil || !isLoading {
            resumeAt = (index, seconds)
            position = seconds
            updateNowPlaying()
            return
        }
        if let sonos {
            position = seconds
            sonos.seek(to: seconds)
            updateNowPlaying()
            return
        }
        endCrossfade()
        seeks += 1
        let attempt = seeks
        seeking = true
        position = seconds
        engine.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                // A later seek or a new track supersedes this one.
                guard let self, attempt == self.seeks else { return }
                self.seeking = false
                let now = self.engine.currentTime()
                if now.isNumeric { self.position = now.seconds }
                self.updateNowPlaying()
            }
        }
        updateNowPlaying()
    }

    func jump(to position: Int) {
        guard queue.indices.contains(position) else { return }
        load(position)
    }

    // MARK: Loading

    private func load(_ position: Int) {
        generation += 1
        let attempt = generation
        seeks += 1
        seeking = false
        let startAt = resumeAt?.index == position ? resumeAt?.seconds : nil
        resumeAt = nil
        moveQueued(to: position)
        index = position
        self.position = startAt ?? 0
        duration = Double(queue[position].durationMs) / 1000
        message = nil
        videoID = nil
        hasMusicVideo = false
        videoChoice = nil
        listened = false
        isLoading = true
        onTrackStarted?()
        endCrossfade()
        dropStandby()
        loader?.cancelAll()
        loader = nil
        engine.replaceCurrentItem(with: nil)
        engine.volume = volume
        updateNowPlaying()
        let music = queue[position]
        if let sonos {
            load(music, at: position, from: startAt ?? 0, on: sonos, attempt: attempt)
            return
        }
        // A YouTube Music track's video is the track itself: known before its audio is, so the
        // picture can load alongside.
        if music.id.hasPrefix(YouTubeIDs.track) { learn(videoID: String(music.id.dropFirst(YouTubeIDs.track.count)), attempt: attempt) }
        Task { [self] in
            do {
                let prepared = try await PlaybackSource.prepare(music)
                if let track = try? await prepared.item.asset.loadTracks(withMediaType: .audio).first {
                    prepared.item.audioMix = AudioTap.audioMix(for: track, meter: meter, equalizer: Equalizer.shared.live)
                }
                guard attempt == generation else {
                    prepared.loader?.cancelAll()
                    return
                }
                loader = prepared.loader
                if let id = prepared.videoID, id != videoID { learn(videoID: id, attempt: attempt) }
                isLoading = false
                // A track that cannot start at all fails here, without ever "failing to play to the end".
                statusObservation = prepared.item.observe(\.status) { [weak self] item, _ in
                    guard item.status == .failed else { return }
                    let reason = item.error?.localizedDescription
                    Task { @MainActor in
                        guard let self, attempt == self.generation else { return }
                        self.message = reason.map { "This track could not be played: \($0)" } ?? "This track could not be played."
                        self.engine.pause()
                    }
                }
                engine.replaceCurrentItem(with: prepared.item)
                if let startAt, startAt >= 1 { seek(to: startAt) }
                engine.play()
                updateNowPlaying()
            } catch {
                await notPlayable(error, at: position, attempt: attempt)
            }
        }
    }

    private func notPlayable(_ error: Error, at position: Int, attempt: Int) async {
        guard attempt == generation else { return }
        isLoading = false
        if sonos != nil { setPlaying(false) }
        message = error.localizedDescription
        // An unplayable track is skipped, as a playlist would be in the Android app. Not when YouTube refuses
        // this connection: the next tracks would be refused too, each at the cost of more requests. Nor when
        // it is the Sonos server that fails, which is no fault of the song.
        // Only forward: with Repeat All, a queue of tracks that all fail would go round for ever.
        if position + 1 < queue.count, (error as? YouTubeFailure)?.status != YouTubeFailure.botCheck, sonos == nil || !(error is HTTPFailure) {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if attempt == generation { next() }
        }
    }

    // MARK: Sonos

    /// Plays in a Sonos room from now on, or on this device again (nil). The song goes on there from
    /// where it is, or stays paused.
    func play(on room: SonosRoom?) {
        guard room?.id != sonosRoom?.id else { return }
        guard let room else { return move(to: nil) }
        guard let server = Sonos.shared.server else { return }
        move(to: SonosPlayback(room: room, server: server))
    }

    func move(to playback: SonosPlayback?) {
        let state = resumeState
        let goesOn = isPlaying || isLoading
        sonos?.leave()
        // The song leaves `engine`, or the room before.
        if let state { restore(state) } else { engine.pause() }
        sonos = playback
        chosenRoom = playback?.room
        setPlaying(false)
        if let playback {
            playback.onState = { [weak self] state, volume in self?.follow(state, volume: volume) }
            playback.onTrouble = { [weak self] trouble in
                guard let self else { return }
                self.message = trouble
                if trouble != nil, self.isPlaying { self.setPlaying(false) }
            }
        } else {
            volume = UserDefaults.standard.object(forKey: "player.volume") as? Float ?? 0.8
        }
        if goesOn, let index { load(index) }
    }

    private func load(_ music: Music, at position: Int, from start: Double, on sonos: SonosPlayback, attempt: Int) {
        // Quiet at once, as on this device: the next song may take a moment to be handed over.
        sonos.hush()
        setPlaying(false)
        Task { [self] in
            do {
                // The slider can have been moved while the song was on its way.
                let state = try await sonos.play(music, index: position, at: start) {
                    attempt == self.generation && sonos === self.sonos
                }
                guard let state else { return }
                // Paused, or another song chosen, just as it was put on.
                guard attempt == generation, sonos === self.sonos else { return sonos.hush() }
                isLoading = false
                setPlaying(true)
                follow(state, volume: nil)
                if let moved = resumeAt, moved.index == position {
                    resumeAt = nil
                    seek(to: moved.seconds)
                }
                lineUp()
            } catch {
                guard sonos === self.sonos else { return }
                await notPlayable(error, at: position, attempt: attempt)
            }
        }
    }

    /// Hands the Sonos room the songs that follow the current one.
    private func lineUp() {
        guard let sonos, sonos.loaded, var place = index else { return }
        var songs: [(index: Int, music: Music)] = []
        while songs.count < SonosPlayback.ahead, let following = repeatMode.following(place, count: queue.count, automatic: true) {
            songs.append((following, queue[following]))
            place = following
        }
        sonos.lineUp(songs)
    }

    /// Takes over what the Sonos room does: also when it was paused, or its volume changed, from elsewhere.
    private func follow(_ state: SonosState, volume: Float?) {
        guard let sonos else { return }
        if let volume, volume != self.volume {
            takingVolume = true
            self.volume = volume
            takingVolume = false
        }
        guard sonos.loaded else { return }
        guard state.session == sonos.session, let phase = state.state, phase != .released else {
            // Something else plays there now; Play takes the room back.
            sonos.lost()
            if let index { resumeAt = (index, position) }
            setPlaying(false)
            return
        }
        if let item = state.item, item != sonos.current?.id {
            guard let entry = sonos.advance(to: item), queue.indices.contains(entry.index), queue[entry.index] == entry.music else {
                // A song lined up before the queue changed has started meanwhile: the right one instead.
                trackEnded()
                return
            }
            moveQueued(to: entry.index)
            index = entry.index
            message = nil
            listened = false
            videoChoice = nil
            onTrackStarted?()
            lineUp()
            position = 0
            duration = Double(entry.music.durationMs) / 1000
            updateNowPlaying()
        }
        if let told = state.duration, told > 0, told != duration { duration = told }
        if let told = state.position {
            // Moved from elsewhere: the system's own clock for the song would not know.
            let moved = abs(told - position) > 3
            position = told
            if moved { updateNowPlaying() }
        }
        switch phase {
        case .playing:
            setPlaying(true)
            countListening()
        case .paused:
            setPlaying(false)
        case .ended:
            sonos.lost()
            setPlaying(false)
            trackEnded()
        case .failed:
            sonos.lost()
            setPlaying(false)
            message = "The Sonos speaker could not play this song."
        case .loading, .released:
            break
        }
    }

    private func setPlaying(_ playing: Bool) {
        keepAlive.set(sonos != nil && (playing || isLoading))
        guard isPlaying != playing else { return }
        isPlaying = playing
        updateNowPlaying()
    }

    private func learn(videoID id: String, attempt: Int) {
        videoID = id
        Task {
            let found = (try? await YouTubeMusic.shared.hasMusicVideo(id)) == true
            if attempt == generation { hasMusicVideo = found }
        }
    }

    private func tick(_ time: CMTime) {
        guard engine.currentItem != nil, time.isNumeric else { return }
        if let itemDuration = engine.currentItem?.duration, itemDuration.isNumeric, itemDuration.seconds > 0 {
            duration = itemDuration.seconds
        }
        if !seeking { position = time.seconds }
        considerCrossfade()
        if engine.timeControlStatus == .playing { countListening() }
    }

    private func countListening() {
        guard !listened, position >= Self.listenThreshold(duration: duration), let current else { return }
        listened = true
        onListened?(current, context)
    }

    /// How far into a track it counts as heard: ten seconds, or half of a very short one.
    nonisolated static func listenThreshold(duration: Double) -> Double {
        duration > 0 ? min(10, duration / 2) : 10
    }

    // MARK: Crossfade

    /// How many seconds the end of a song and the start of the next overlap, as set in Settings.
    var crossfadeSeconds: Double { min(max(UserDefaults.standard.double(forKey: Preferences.crossfade), 0), 12) }

    /// Near the end of a song that another follows: the next one is made ready in time, then faded
    /// in as this one fades out. Not for Repeat One, nor for a song too short to overlap.
    private func considerCrossfade() {
        let overlap = crossfadeSeconds
        guard overlap > 0, fading == nil, !seeking, !isLoading, engine.timeControlStatus == .playing, let index,
              let following = repeatMode.following(index, count: queue.count, automatic: true), following != index,
              duration > overlap * 2 + 2 else { return }
        let remaining = duration - position
        if remaining <= overlap + 20, standbyTried?.index != following || standbyTried?.music != queue[following] {
            prepareStandby(following)
        }
        if remaining <= overlap, let ready = standby, ready.index == following, ready.music == queue[following],
           ready.prepared.item.status == .readyToPlay {
            startCrossfade(ready, over: max(remaining, 0.5))
        }
    }

    private func prepareStandby(_ position: Int) {
        guard preparing == nil else { return }
        let attempt = generation
        let music = queue[position]
        standbyTried = (position, music)
        preparing = Task { [self] in
            defer { if attempt == generation { preparing = nil } }
            guard let prepared = try? await PlaybackSource.prepare(music) else { return }
            if let track = try? await prepared.item.asset.loadTracks(withMediaType: .audio).first {
                prepared.item.audioMix = AudioTap.audioMix(for: track, meter: meter, equalizer: Equalizer.shared.live)
            }
            guard attempt == generation, queue.indices.contains(position), queue[position] == music else {
                prepared.loader?.cancelAll()
                return
            }
            releaseStandby()
            let player = Self.makeEngine()
            #if os(macOS)
            player.audioOutputDeviceUniqueID = outputDevice
            #endif
            player.volume = 0
            // Given the item now, the player reads ahead while the current song plays on.
            player.replaceCurrentItem(with: prepared.item)
            standby = (position, music, player, prepared)
        }
    }

    /// A player for songs. Its sound is always decoded here, also on an AirPlay speaker: the equalizer
    /// and the signal meter work on it, and a YouTube Music stream read through its loader could not be
    /// handed to the receiver to fetch.
    private static func makeEngine() -> AVPlayer {
        let player = AVPlayer()
        player.automaticallyWaitsToMinimizeStalling = true
        player.allowsExternalPlayback = false
        return player
    }

    private func dropStandby() {
        preparing?.cancel()
        preparing = nil
        standbyTried = nil
        releaseStandby()
    }

    private func releaseStandby() {
        guard let standby else { return }
        standby.player.pause()
        standby.player.replaceCurrentItem(with: nil)
        standby.prepared.loader?.cancelAll()
        self.standby = nil
    }

    /// The next song becomes the current one at once, in its own player, and the two are crossed
    /// over [seconds] with equal-power curves, so the sum stays as loud as either.
    private func startCrossfade(_ next: (index: Int, music: Music, player: AVPlayer, prepared: PlaybackSource.Prepared), over seconds: Double) {
        standby = nil
        let outgoing = engine
        detach(outgoing)
        fading = (outgoing, loader)
        engine = next.player
        engineChanges += 1
        attach(engine)

        generation += 1
        let attempt = generation
        seeks += 1
        seeking = false
        moveQueued(to: next.index)
        index = next.index
        position = 0
        duration = Double(next.music.durationMs) / 1000
        message = nil
        videoID = nil
        hasMusicVideo = false
        videoChoice = nil
        listened = false
        isLoading = false
        onTrackStarted?()
        loader = next.prepared.loader
        if let id = next.prepared.videoID ?? (next.music.id.hasPrefix(YouTubeIDs.track) ? String(next.music.id.dropFirst(YouTubeIDs.track.count)) : nil) {
            learn(videoID: id, attempt: attempt)
        }
        statusObservation = next.prepared.item.observe(\.status) { [weak self] item, _ in
            guard item.status == .failed else { return }
            let reason = item.error?.localizedDescription
            Task { @MainActor in
                guard let self, attempt == self.generation else { return }
                self.message = reason.map { "This track could not be played: \($0)" } ?? "This track could not be played."
            }
        }
        engine.volume = 0
        engine.play()
        updateNowPlaying()

        let incoming = engine
        fade = Task { [self] in
            let steps = max(Int(seconds * 25), 1)
            for step in 1...steps {
                try? await Task.sleep(nanoseconds: UInt64(seconds / Double(steps) * 1_000_000_000))
                guard !Task.isCancelled, fading?.player === outgoing else { return }
                let progress = Double(step) / Double(steps)
                incoming.volume = volume * Float(sin(progress * .pi / 2))
                outgoing.volume = volume * Float(cos(progress * .pi / 2))
            }
            endCrossfade()
        }
    }

    /// Stops the song fading out, if one is, and gives the current one its full volume.
    private func endCrossfade() {
        fade?.cancel()
        fade = nil
        guard let fading else { return }
        fading.player.pause()
        fading.player.replaceCurrentItem(with: nil)
        fading.loader?.cancelAll()
        self.fading = nil
        engine.volume = volume
    }

    // MARK: Now Playing

    private func updateNowPlaying() {
        let center = MPNowPlayingInfoCenter.default()
        guard let music = current else {
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: music.title,
            MPMediaItemPropertyArtist: music.subtitle,
            MPMediaItemPropertyAlbumTitle: music.album,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
        ]
        if let (url, art) = artwork, url == music.imageURL { info[MPMediaItemPropertyArtwork] = art }
        #if os(iOS)
        // CarPlay shows where the song stands in the queue.
        if let index {
            info[MPNowPlayingInfoPropertyPlaybackQueueIndex] = index
            info[MPNowPlayingInfoPropertyPlaybackQueueCount] = queue.count
        }
        updateModes()
        #endif
        center.nowPlayingInfo = info
        center.playbackState = isPlaying ? .playing : .paused
        if let url = music.imageURL, artwork?.0 != url {
            Task {
                guard let image = await ArtworkStore.shared.image(url) else { return }
                let art = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                artwork = (url, art)
                updateNowPlaying()
            }
        }
    }

    private func setUpRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.resume() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.togglePlayPause() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.next() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.previous() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            MainActor.assumeIsolated { self?.seek(to: event.positionTime) }
            return .success
        }
        #if os(iOS)
        // CarPlay's shuffle and repeat buttons show these modes; Siri can change them.
        center.changeShuffleModeCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangeShuffleModeCommandEvent else { return .commandFailed }
            MainActor.assumeIsolated {
                guard let self, (event.shuffleType != .off) != self.isShuffled else { return }
                self.toggleShuffle()
            }
            return .success
        }
        center.changeRepeatModeCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangeRepeatModeCommandEvent else { return .commandFailed }
            MainActor.assumeIsolated {
                self?.repeatMode = switch event.repeatType {
                case .one: .one
                case .all: .all
                default: .off
                }
            }
            return .success
        }
        #endif
    }

    #if os(iOS)
    /// Tells the system whether the queue is shuffled and what repeats.
    private func updateModes() {
        let center = MPRemoteCommandCenter.shared()
        center.changeShuffleModeCommand.currentShuffleType = isShuffled ? .items : .off
        center.changeRepeatModeCommand.currentRepeatType = switch repeatMode {
        case .off: .off
        case .all: .all
        case .one: .one
        }
    }
    #endif
}
