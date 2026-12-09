import AVFoundation
import Observation
import os

/// What the picture does to stay with the audio.
enum VideoSync {
    enum Correction: Equatable {
        /// Stay paused on the current frame.
        case hold
        /// Too far apart for a change of speed: seek to the audio.
        case jump
        /// Play at this speed, closing any small gap.
        case run(Float)
    }

    static let farOff = 0.75
    static let inStep = 0.04
    /// The head start a jump gives the picture to load before the audio reaches it.
    static let firstLead = 0.5

    /// [drift] is how far the picture is ahead of the audio, in seconds (negative: behind).
    static func correction(drift: Double, playing: Bool) -> Correction {
        guard playing else { return abs(drift) > 0.25 ? .jump : .hold }
        if abs(drift) > farOff { return .jump }
        if abs(drift) <= inStep { return .run(1) }
        return .run(Float(1 - min(max(drift * 0.5, -0.1), 0.1)))
    }
}

/// Whether the current track's music video is shown and loaded. The setting makes the video the
/// default for YouTube Music tracks; the button on the large player overrides it for one track.
struct VideoPreference {
    let byDefault: Bool
    let source: MusicSource?
    let choice: Bool?

    /// Loaded as the track plays, so the large player opens on it.
    var preloads: Bool { byDefault && source == .youtubeMusic }
    var shows: Bool { choice ?? preloads }

    /// Without the setting the picture is read only while the large player shows it.
    func loads(playerOnScreen: Bool) -> Bool { preloads || (playerOnScreen && shows) }
}

/// The music video of the track playing: a second, silent AVPlayer that follows the audio player. The
/// audio is left as it is, so a picture that fails only brings the cover back. It can load before the
/// audio has: a frame is then ready the moment the large player opens.
@MainActor
@Observable
final class MusicVideo {
    static let maxHeight = 1080
    private static let log = Logger(subsystem: "in.unify.mac", category: "playback")

    /// Whether the picture is loaded and can be shown.
    private(set) var ready = false
    /// Whether the video asked for could not be opened, so the cover takes its place.
    private(set) var failed = false
    /// The picture's width over its height.
    private(set) var aspect: Double = 16.0 / 9

    /// Made on first use: SwiftUI creates spare instances of a view's state and drops them.
    @ObservationIgnored private(set) lazy var engine: AVPlayer = {
        let player = AVPlayer()
        player.isMuted = true
        // The picture starts when told to, to stay with the audio.
        player.automaticallyWaitsToMinimizeStalling = false
        player.actionAtItemEnd = .pause
        // Only a picture on screen keeps the display awake (see `VideoSurface`).
        player.preventsDisplaySleepDuringVideoPlayback = false
        return player
    }()
    @ObservationIgnored private var playlist: YouTubeVideoPlaylist?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var seeking = false
    /// A scheduled start of the picture: the audio time it was scheduled at, and the one it waits for.
    @ObservationIgnored private var scheduled: ClosedRange<Double>?
    @ObservationIgnored private var lead = VideoSync.firstLead
    @ObservationIgnored private var followed: String?
    /// Videos that could not be opened: not tried again, so their cover is there from the start.
    @ObservationIgnored private var unavailable = Set<String>()
    @ObservationIgnored private var following: Task<Void, Never>?

    /// Keeps the picture of [videoID] (nil for none) with the player [audio] gives, in place of
    /// whatever was followed before. Asking again for the same video changes nothing. The player is
    /// asked for each time: a crossfade moves the current track to another one.
    func follow(_ videoID: String?, audio: @escaping @MainActor () -> AVPlayer, visible: @escaping @MainActor () -> Bool) {
        guard videoID != followed else { return }
        followed = videoID
        following?.cancel()
        generation += 1
        stopPicture()
        if let videoID, unavailable.contains(videoID) {
            failed = true
            return
        }
        following = videoID.map { id in
            Task { await show(id, following: audio, visible: visible) }
        }
    }

    /// Shows the music video of [videoID], if it has one, in step with [audio] until the task is
    /// cancelled or another call takes over. [visible] says whether the app can be seen; unseen,
    /// the picture is paused.
    func show(_ videoID: String?, following audio: @escaping @MainActor () -> AVPlayer, visible: @escaping @MainActor () -> Bool = { true }) async {
        generation += 1
        let attempt = generation
        stopPicture()
        guard let videoID, (try? await YouTubeMusic.shared.hasMusicVideo(videoID)) == true,
              attempt == generation, !Task.isCancelled else { return }
        let media = YouTubeMedia.video(maxHeight: Self.maxHeight)
        var refused = Set<String>()
        // A picture the CDN refuses is asked for again through another client.
        while refused.count < 3 {
            let stream: YouTubeStream
            do {
                stream = try await YouTubeMusic.shared.stream(videoID, media: media, excluding: refused)
            } catch {
                Self.log.notice("music video address: \(error.localizedDescription, privacy: .public)")
                break
            }
            let playlist = try? await YouTubeVideoPlaylist.open(stream)
            guard attempt == generation, !Task.isCancelled else { return }
            if let playlist {
                let item = AVPlayerItem(asset: playlist.asset())
                // Little is read ahead: a skipped track then costs little.
                item.preferredForwardBufferDuration = 10
                // Something has to take the frames while no player shows them: without it a seek in a
                // playlist never reports completion, and the picture would not be ready in time.
                item.add(AVPlayerItemVideoOutput())
                self.playlist = playlist
                engine.replaceCurrentItem(with: item)
                while !Task.isCancelled, attempt == generation, item.status != .failed {
                    if item.status == .readyToPlay { step(item, audio(), visible: visible()) }
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
                guard attempt == generation, !Task.isCancelled else { break }
                Self.log.notice("music video picture refused or unreadable via \(stream.client, privacy: .public): \(item.error?.localizedDescription ?? "no reason", privacy: .public)")
            } else {
                Self.log.notice("music video index could not be read via \(stream.client, privacy: .public)")
            }
            refused.insert(stream.client)
            stopPicture()
            await YouTubeMusic.shared.forgetStream(videoID, media: media)
        }
        if attempt == generation {
            stopPicture()
            failed = !Task.isCancelled
            if failed {
                unavailable.insert(videoID)
                Self.log.notice("music video could not be opened")
            }
        }
    }

    private func stopPicture() {
        engine.pause()
        engine.replaceCurrentItem(with: nil)
        playlist = nil
        ready = false
        failed = false
        seeking = false
        scheduled = nil
        lead = VideoSync.firstLead
    }

    private func step(_ item: AVPlayerItem, _ audio: AVPlayer, visible: Bool) {
        let size = item.presentationSize
        if size.width > 0, size.height > 0 { aspect = size.width / size.height }
        guard !seeking else { return }
        // Unseen, or ahead of the audio: one seek puts a frame there to show, then the picture waits.
        guard visible, audio.currentItem != nil else {
            scheduled = nil
            if ready {
                engine.pause()
            } else {
                let time = audio.currentItem == nil ? 0 : audio.currentTime().seconds
                jump(to: time.isFinite ? time : 0, following: audio, playing: false)
            }
            return
        }
        let audioTime = audio.currentTime().seconds
        let videoTime = engine.currentTime().seconds
        guard audioTime.isFinite, videoTime.isFinite else { return }
        let playing = audio.timeControlStatus == .playing
        if let wait = scheduled {
            // Left alone until the audio has passed the scheduled start; a seek cancels it.
            if playing, audioTime >= wait.lowerBound - 0.25, audioTime < wait.upperBound + 0.25 { return }
            scheduled = nil
        }
        // The first look always seeks, so the first frame shown is the right one.
        switch ready ? VideoSync.correction(drift: videoTime - audioTime, playing: playing) : .jump {
        case .hold:
            if engine.rate != 0 { engine.pause() }
        case .jump:
            jump(to: audioTime, following: audio, playing: playing)
        case .run(let rate):
            if engine.rate != rate { engine.rate = rate }
        }
    }

    /// Seeks a little past the audio and starts the picture at the moment the audio gets there.
    private func jump(to audioTime: Double, following audio: AVPlayer, playing: Bool) {
        seeking = true
        let attempt = generation
        let target = playing ? audioTime + lead : audioTime
        let time = CMTime(seconds: target, preferredTimescale: 600)
        engine.pause()
        engine.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            Task { @MainActor in
                guard let self, attempt == self.generation else { return }
                self.seeking = false
                guard finished, self.engine.currentItem?.status == .readyToPlay else { return }
                self.ready = true
                guard playing, audio.timeControlStatus == .playing else { return }
                let now = audio.currentTime().seconds
                let remaining = target - now
                guard remaining > 0, remaining <= self.lead + 0.5 else {
                    // Loading took longer than the head start: give the next jump more.
                    self.lead = min(self.lead * 2, 6)
                    return
                }
                self.lead = VideoSync.firstLead
                self.scheduled = now...target
                // (A start at a host time is not available for a playlist of segments.)
                try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
                guard attempt == self.generation, self.scheduled == now...target, audio.timeControlStatus == .playing else { return }
                self.engine.play()
            }
        }
    }
}
