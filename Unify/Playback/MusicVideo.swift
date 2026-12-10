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
    /// A seek of the picture not finished by then is cancelled and made again: AVFoundation sometimes
    /// never finishes one, and nothing else would move the picture again. (Measured live, a seek
    /// takes up to about 0.2 s.)
    static let seekTimeout = 2.0
    /// Seeks cancelled one after another before the picture is loaded again.
    static let stalledSeeksBeforeReload = 2
    /// Reloads of one video before it counts as unreadable.
    static let maxReloads = 3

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
    /// The menu bar player plays any track's video behind its controls, unless the cover was chosen
    /// for this track.
    var showsInMenuBar: Bool { choice ?? true }

    /// Without the setting the picture is read only while the large player or the menu bar player
    /// shows it.
    func loads(playerOnScreen: Bool, menuBarShown: Bool = false) -> Bool {
        preloads || (playerOnScreen && shows) || (menuBarShown && showsInMenuBar)
    }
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
    /// The part of the frame that is picture and not black bars baked into the video, as fractions
    /// of the frame with the origin at the top left. The whole frame until measured.
    private(set) var content = VideoBars.wholeFrame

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
    /// Counts the seeks, so a seek's completion and its watchdog only act for the latest one.
    @ObservationIgnored private var seekNumber = 0
    @ObservationIgnored private var stalledSeeks = 0
    /// Set when seeks keep stalling: the item is let go and the picture loaded again.
    @ObservationIgnored private var wedged = false
    /// Seeks the picture exactly. Tests replace it with seeks that never finish.
    @ObservationIgnored var seekPicture: (AVPlayer, CMTime, @escaping @Sendable (Bool) -> Void) -> Void = { player, time, done in
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero, completionHandler: done)
    }
    /// A scheduled start of the picture: the audio time it was scheduled at, and the one it waits for.
    @ObservationIgnored private var scheduled: ClosedRange<Double>?
    @ObservationIgnored private var lead = VideoSync.firstLead
    @ObservationIgnored private var followed: String?
    /// Videos that could not be opened: not tried again, so their cover is there from the start.
    @ObservationIgnored private var unavailable = Set<String>()
    @ObservationIgnored private var following: Task<Void, Never>?
    /// Takes the decoded frames, which are also measured for black bars.
    @ObservationIgnored private var output: AVPlayerItemVideoOutput?
    /// Everything found lit in the frames measured so far; nil until a frame has been read.
    @ObservationIgnored private(set) var lit: CGRect?
    @ObservationIgnored private var lastMeasure = Date.distantPast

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
        var reloads = 0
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
                // Luma in its own plane, which the bar measure reads.
                let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                ])
                item.add(output)
                self.output = output
                self.playlist = playlist
                engine.replaceCurrentItem(with: item)
                while !Task.isCancelled, attempt == generation, item.status != .failed, !wedged {
                    if item.status == .readyToPlay { step(item, audio(), visible: visible()) }
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
                if wedged, attempt == generation, !Task.isCancelled, reloads < VideoSync.maxReloads {
                    reloads += 1
                    Self.log.notice("music video seeks keep stalling: loading the picture again (\(reloads, privacy: .public))")
                    stopPicture()
                    continue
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
        seekNumber += 1
        stalledSeeks = 0
        wedged = false
        scheduled = nil
        lead = VideoSync.firstLead
        output = nil
        lit = nil
        lastMeasure = .distantPast
        content = VideoBars.wholeFrame
    }

    /// Finds the black bars in the frame on show, about once a second. Each frame can only widen what
    /// counts as picture, so a dark scene does not crop into the picture.
    private func measureBars(_ item: AVPlayerItem) {
        guard ready, let output, Date().timeIntervalSince(lastMeasure) >= 1 else { return }
        lastMeasure = Date()
        guard let buffer = output.copyPixelBuffer(forItemTime: item.currentTime(), itemTimeForDisplay: nil),
              let found = VideoBars.lit(in: buffer) else { return }
        let merged = lit.map { $0.union(found) } ?? found
        lit = merged
        let measured = VideoBars.content(lit: merged)
        if measured != content { content = measured }
    }

    private func step(_ item: AVPlayerItem, _ audio: AVPlayer, visible: Bool) {
        let size = item.presentationSize
        if size.width > 0, size.height > 0 { aspect = size.width / size.height }
        measureBars(item)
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
        seekNumber += 1
        let number = seekNumber
        let attempt = generation
        let target = playing ? audioTime + lead : audioTime
        let time = CMTime(seconds: target, preferredTimescale: 600)
        engine.pause()
        seekPicture(engine, time) { [weak self] finished in
            Task { @MainActor in
                guard let self, attempt == self.generation, number == self.seekNumber else { return }
                self.seeking = false
                guard finished, self.engine.currentItem?.status == .readyToPlay else { return }
                self.stalledSeeks = 0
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
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(VideoSync.seekTimeout * 1_000_000_000))
            guard let self, attempt == self.generation, number == self.seekNumber, self.seeking else { return }
            self.stalledSeeks += 1
            Self.log.notice("music video seek unfinished after \(VideoSync.seekTimeout, privacy: .public) s: cancelled (\(self.stalledSeeks, privacy: .public) in a row)")
            // Its completion, if it ever comes, changes nothing: the next step seeks again.
            self.seekNumber += 1
            self.engine.currentItem?.cancelPendingSeeks()
            self.seeking = false
            if self.stalledSeeks >= VideoSync.stalledSeeksBeforeReload { self.wedged = true }
        }
    }
}

/// Black bars baked into a video's frames (a wide film letterboxed in a 16:9 file), and how to lay
/// the frame out so the picture inside them fills a view.
enum VideoBars {
    static let wholeFrame = CGRect(x: 0, y: 0, width: 1, height: 1)
    /// Brighter than this (on the 16–235 video range) is picture.
    static let threshold: UInt8 = 40
    /// A row or column with at least this share of its pixels lit is picture: an edge of noise or a
    /// small logo in a bar is not.
    static let litShare = 0.02
    /// Bars thinner than this share of the frame are left: cropping them gains nothing.
    static let minimumBar = 0.01
    /// Picture smaller than this share of the frame, either way, is more likely a dark scene.
    static let minimumPicture = 0.3

    /// The lit part of a decoded frame, or nil for a frame that is black throughout or unreadable.
    static func lit(in buffer: CVPixelBuffer) -> CGRect? {
        let format = CVPixelBufferGetPixelFormatType(buffer)
        guard format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                || format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return nil }
        return lit(luma: base.assumingMemoryBound(to: UInt8.self),
                   width: CVPixelBufferGetWidthOfPlane(buffer, 0), height: CVPixelBufferGetHeightOfPlane(buffer, 0),
                   bytesPerRow: CVPixelBufferGetBytesPerRowOfPlane(buffer, 0))
    }

    /// The lit part of a plane of luma, as fractions of the plane with the origin at the top left.
    static func lit(luma: UnsafePointer<UInt8>, width: Int, height: Int, bytesPerRow: Int) -> CGRect? {
        guard width > 0, height > 0 else { return nil }
        let step = 2
        func isLit(_ count: Int, of total: Int) -> Bool { Double(count) >= Double(total) * litShare }
        func rowLit(_ y: Int) -> Bool {
            var count = 0
            for x in stride(from: 0, to: width, by: step) where luma[y * bytesPerRow + x] > threshold { count += 1 }
            return isLit(count, of: (width + step - 1) / step)
        }
        guard let top = (0..<height).first(where: rowLit), let bottom = (0..<height).last(where: rowLit) else { return nil }
        func columnLit(_ x: Int) -> Bool {
            var count = 0
            for y in stride(from: top, through: bottom, by: step) where luma[y * bytesPerRow + x] > threshold { count += 1 }
            return isLit(count, of: (bottom - top) / step + 1)
        }
        guard let left = (0..<width).first(where: columnLit), let right = (0..<width).last(where: columnLit) else { return nil }
        return CGRect(x: Double(left) / Double(width), y: Double(top) / Double(height),
                      width: Double(right - left + 1) / Double(width), height: Double(bottom - top + 1) / Double(height))
    }

    /// The picture to fill a view with, from what the frames measured so far lit. Bars come in even
    /// pairs, so only what both sides leave dark is cut: one dark side is a dark scene. Thin bars are
    /// kept, and an implausibly small picture leaves the whole frame.
    static func content(lit: CGRect) -> CGRect {
        let lit = lit.intersection(wholeFrame)
        guard !lit.isNull else { return wholeFrame }
        func bar(_ near: Double, _ far: Double) -> Double {
            let bar = min(near, far)
            return bar < minimumBar ? 0 : bar
        }
        let x = bar(lit.minX, 1 - lit.maxX), y = bar(lit.minY, 1 - lit.maxY)
        guard 1 - 2 * x >= minimumPicture, 1 - 2 * y >= minimumPicture else { return wholeFrame }
        return CGRect(x: x, y: y, width: 1 - 2 * x, height: 1 - 2 * y)
    }

    /// Where to put the whole frame, of width over height [aspect], so that its [content] covers a view
    /// of [size] and is centred in it. The rest is cut off by the view's edges.
    static func frame(covering size: CGSize, aspect: Double, content: CGRect) -> CGRect {
        guard aspect > 0, content.width > 0, content.height > 0 else { return CGRect(origin: .zero, size: size) }
        // A point more than needed, so no hairline of bar shows at an edge.
        let width = max((size.width + 1) / content.width, (size.height + 1) * aspect / content.height)
        let height = width / aspect
        return CGRect(x: size.width / 2 - content.midX * width, y: size.height / 2 - content.midY * height,
                      width: width, height: height)
    }
}
