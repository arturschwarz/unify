import AVFoundation
import XCTest

/// Runs against the real services, without any account. Opt in with
/// `TEST_RUNNER_UNIFY_LIVE=1 xcodebuild test …` (see README). The playback tests measure the decoded
/// signal AVPlayer renders, through an audio tap: a moving position is not proof of sound.
@MainActor
final class LiveServiceTests: XCTestCase {
    override func setUp() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["UNIFY_LIVE"] == "1", "Live tests are opt-in: set UNIFY_LIVE=1.")
    }

    func testSpotifyClientTokenWithoutAccount() async throws {
        let domains = try await SpotifySession.shared.clientTokenDomains()
        print("live: client token domains", domains.sorted())
    }

    func testSpotifyTrackFindsItsYouTubeMusicMatch() async throws {
        let key = "spotify:track:live-test-\(UUID().uuidString)"
        let query = MatchQuery(key: key, title: "Get Lucky (feat. Pharrell Williams and Nile Rodgers)",
                               artists: "Daft Punk, Pharrell Williams, Nile Rodgers", durationMs: 369_626, album: "Random Access Memories")
        defer { TrackMatcher.forget(key) }
        let videoID = try await TrackMatcher.resolve(query)
        XCTAssertNotNil(videoID)
        print("live: match", videoID ?? "none")
    }

    func testYouTubeSignalAfterSeekAndAcrossTransition() async throws {
        let found = try await YouTubeMusic.shared.search("Daft Punk Get Lucky")
        let tracks = Array(found.filter { $0.durationMs > 90_000 }.prefix(2))
        XCTAssertEqual(tracks.count, 2, "two long enough tracks to play")
        let player = Player.shared
        player.volume = 0
        player.play(tracks, startAt: 0)
        try await waitForPlayback(player, track: tracks[0])

        // YouTube's fragmented MP4 header once made AVFoundation report twice the song's length.
        let expected = Double(tracks[0].durationMs) / 1000
        XCTAssertEqual(player.duration, expected, accuracy: 2, "the player reports the song's own length")

        // A seek far ahead, into audio not loaded yet, takes a while; the position holds at the target
        // meanwhile instead of falling back to the old time first.
        let far = (player.duration * 0.6).rounded()
        player.seek(to: far)
        for _ in 0..<40 {
            XCTAssertGreaterThanOrEqual(player.position, far - 0.1, "the position never falls back behind the seek target")
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        try await assertSound(player, label: "after a seek to \(Int(far)) s")
        XCTAssertGreaterThan(player.position, far - 1)

        // Played to its end, the song hands over to the next one instead of running on in silence.
        player.seek(to: player.duration - 4)
        try await waitForPlayback(player, track: tracks[1], timeout: 20)
        try await assertSound(player, label: "after the song ran to its end into the next one")
        XCTAssertEqual(player.duration, Double(tracks[1].durationMs) / 1000, accuracy: 2)
        player.togglePlayPause()
    }

    /// A song of an hour or more starts as quickly as a short one, without the whole file read first,
    /// and a seek far into it plays with sound at once.
    func testLongYouTubeTrackStartsQuicklyWithSoundAfterASeek() async throws {
        let found = try await YouTubeMusic.shared.search("1 hour relaxing piano music")
        let long = try XCTUnwrap(found.first { $0.id.hasPrefix(YouTubeIDs.track) && $0.durationMs >= 3_600_000 },
                                 "a track of an hour or more")
        let player = Player.shared
        player.volume = 0
        let started = Date()
        player.play([long], startAt: 0)
        try await waitForPlayback(player, track: long, timeout: 120)
        let startup = Date().timeIntervalSince(started)
        let traffic = try XCTUnwrap(player.loader?.traffic)
        print("live: requests", traffic.requests.prefix(8).map { "\($0.offset)+\($0.length.map(String.init) ?? "end")" })
        print("live: \(long.title), \(long.durationMs / 60_000) min: playing after \(String(format: "%.1f", startup)) s, \(traffic.bytes) bytes read")
        XCTAssertEqual(player.duration, Double(long.durationMs) / 1000, accuracy: 2, "the song's own length")
        // Reading the whole file first took over 30 s for this song; the time left depends on the
        // network, the bytes read do not.
        XCTAssertLessThan(startup, 15, "a long song starts without waiting for the whole file")
        XCTAssertLessThan(traffic.bytes, 8_000_000, "only the fragments' headers and the start are read before it plays")
        try await assertSound(player, label: "at the start of a long song")

        let far = (player.duration * 0.8).rounded()
        let seeking = Date()
        player.seek(to: far)
        while player.position < far + 0.5, Date().timeIntervalSince(seeking) < 20 {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        let after = try XCTUnwrap(player.loader?.traffic.bytes)
        print("live: seek to \(Int(far)) s playing after \(String(format: "%.1f", Date().timeIntervalSince(seeking))) s, \(after) bytes read")
        try await assertSound(player, label: "after a seek to \(Int(far)) s of a long song")
        XCTAssertLessThan(after, 16_000_000, "the seek reads from there on, not everything before it")
        player.togglePlayPause()
    }

    /// The equalizer runs in the same tap the meter reads: with a preset on, there is still sound after
    /// a seek, measured after the equalizer.
    func testEqualizedYouTubeSignalAfterSeek() async throws {
        let found = try await YouTubeMusic.shared.search("Daft Punk Get Lucky")
        let track = try XCTUnwrap(found.first { $0.durationMs > 90_000 })
        let equalizer = Equalizer.shared
        let saved = (equalizer.enabled, equalizer.gains)
        defer { (equalizer.enabled, equalizer.gains) = saved }
        equalizer.apply(EqualizerPreset.all.first { $0.name == "Bass Boost" }!)
        equalizer.enabled = true
        let player = Player.shared
        player.volume = 0
        player.play([track], startAt: 0)
        try await waitForPlayback(player, track: track)
        try await assertSound(player, label: "equalized, from the start")
        player.seek(to: (player.duration * 0.5).rounded())
        try await assertSound(player, label: "equalized, after a seek")
        player.togglePlayPause()
    }

    /// With songs overlapping, the next one takes over before the first has ended, and there is sound
    /// while both play and after the first has faded out.
    func testCrossfadeHandsOverBeforeTheEndWithSoundThroughout() async throws {
        let found = try await YouTubeMusic.shared.search("Daft Punk Get Lucky")
        let tracks = Array(found.filter { $0.durationMs > 90_000 }.prefix(2))
        XCTAssertEqual(tracks.count, 2, "two long enough tracks to play")
        let overlap = 4.0
        let saved = UserDefaults.standard.double(forKey: Preferences.crossfade)
        UserDefaults.standard.set(overlap, forKey: Preferences.crossfade)
        defer { UserDefaults.standard.set(saved, forKey: Preferences.crossfade) }
        let player = Player.shared
        player.volume = 0
        player.play(tracks, startAt: 0)
        try await waitForPlayback(player, track: tracks[0])

        let lead = 26.0
        player.seek(to: player.duration - lead)
        let seekedAt = Date()
        let deadline = seekedAt.addingTimeInterval(lead + 10)
        while player.current != tracks[1], Date() < deadline {
            if let message = player.message { XCTFail(message); return }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertEqual(player.current, tracks[1], "the next song took over")
        let handedOver = Date().timeIntervalSince(seekedAt)
        print("live: crossfade began \(handedOver) s after the seek, \(lead - handedOver) s before the end")
        XCTAssertLessThan(handedOver, lead - overlap + 2, "it began about \(Int(overlap)) s before the first song's end")
        XCTAssertGreaterThan(handedOver, lead - overlap - 2, "and not long before")
        try await assertSound(player, label: "while both songs play")
        try await Task.sleep(nanoseconds: UInt64(overlap * 1_000_000_000))
        try await assertSound(player, label: "after the first song faded out")
        XCTAssertTrue(player.isPlaying)
        XCTAssertGreaterThan(player.position, overlap, "the new song's own position")
        player.togglePlayPause()
    }

    /// A YouTube Music track and a SoundCloud HLS track are downloaded as playback reads them, each
    /// file is as long as its song, and each plays from the file with sound after a seek.
    func testDownloadedYouTubeAndSoundCloudHLSFilesPlayWithSound() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("unify-live-downloads-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let collection = Music(id: "local:playlist:live-downloads", title: "Live", subtitle: "", kind: .playlist)
        defer { Downloads.shared.remove(collection.id) }

        var songs = [Music]()
        let results = try await YouTubeMusic.shared.search("Daft Punk Get Lucky")
        let youtube = try XCTUnwrap(results.first { $0.durationMs > 90_000 })
        songs.append(youtube)
        for candidate in try await SoundCloud.shared.searchTracks("lofi hip hop beat", limit: 20) where candidate.durationMs > 60_000 {
            guard let id = Int64(candidate.id.dropFirst(SoundCloudIDs.track.count)),
                  let stream = try? await SoundCloud.shared.stream(id), stream.hls else { continue }
            songs.append(candidate)
            break
        }
        XCTAssertEqual(songs.count, 2, "a SoundCloud track served over HLS")

        let player = Player.shared
        player.volume = 0
        for song in songs {
            let started = Date()
            let downloaded = try await TrackDownloader.download(song, into: folder) { _ in }
            let file = folder.appendingPathComponent(downloaded.file)
            let length = try await AVURLAsset(url: file).load(.duration).seconds
            print("live: downloaded \(song.source.label) as \(downloaded.file), \(downloaded.bytes) bytes in \(Int(Date().timeIntervalSince(started))) s, \(length) s long")
            XCTAssertGreaterThan(downloaded.bytes, 500_000)
            XCTAssertEqual(length, Double(song.durationMs) / 1000, accuracy: 3, "\(song.source.label): the file is the whole song")

            try Downloads.shared.adopt(file, as: song, in: collection)
            player.play([song], startAt: 0)
            try await waitForPlayback(player, track: song)
            try await assertSound(player, label: "\(song.source.label) download, from the start")
            player.seek(to: (length * 0.6).rounded())
            try await assertSound(player, label: "\(song.source.label) download, after a seek")
            player.togglePlayPause()
        }
    }

    /// Home's new music reads artists' pages: each liked artist's is found by name, gives releases with
    /// their years, and relates other artists whose pages are read too. A release opens as a list of songs.
    func testArtistPagesGiveReleasesAndRelatedArtists() async throws {
        let taste = [TasteArtist(name: "Daft Punk", weight: 10), TasteArtist(name: "Justice", weight: 5)]
        let found = await NewMusicFeed.shared.releases(for: taste)
        for page in found.own + found.related {
            print("live: \(page.artist) (\(page.weight)): \(page.releases.count) releases, newest \(page.releases.compactMap { YouTubeParsing.releaseYear($0.subtitle) }.max() ?? 0)")
        }
        XCTAssertEqual(found.own.map(\.artist), ["Daft Punk", "Justice"], "both pages found by name")
        let releases = found.own.flatMap(\.releases)
        XCTAssertGreaterThan(releases.count, 5)
        let dated = releases.filter { YouTubeParsing.releaseYear($0.subtitle) != nil }
        XCTAssertGreaterThan(Double(dated.count), Double(releases.count) * 0.8, "releases carry their year")
        XCTAssertFalse(found.related.isEmpty, "related artists' pages were read")
        XCTAssertTrue(found.related.allSatisfy { !["daft punk", "justice"].contains($0.artist.lowercased()) })

        let model = AppModel(history: ListeningHistory(file: FileManager.default.temporaryDirectory.appendingPathComponent("h-\(UUID().uuidString).json")),
                             local: LocalPlaylists(file: FileManager.default.temporaryDirectory.appendingPathComponent("p-\(UUID().uuidString).json")))
        let album = try XCTUnwrap(releases.first)
        let songs = try await model.trackList(for: model.page(for: album))
        print("live: \(album.title) (\(album.subtitle)) opens with \(songs.tracks.count) songs")
        XCTAssertFalse(songs.tracks.isEmpty, "a release opens as its songs")

        let shelves = NewMusicPicks.shelves(own: found.own, related: found.related, everyone: [],
                                            year: Calendar.current.component(.year, from: Date()))
        print("live: shelves", shelves.map { "\($0.title): \($0.items.count)" })
    }

    /// Repeat One plays the same item again from its start when it ends, without loading it anew; Repeat
    /// All goes from the last track back to the first. Both must give sound, not just a moving position.
    func testRepeatOneAndRepeatAllKeepTheSoundGoing() async throws {
        let found = try await YouTubeMusic.shared.search("Daft Punk Get Lucky")
        let tracks = Array(found.filter { $0.durationMs > 90_000 }.prefix(2))
        XCTAssertEqual(tracks.count, 2, "two long enough tracks to play")
        let player = Player.shared
        let mode = player.repeatMode
        defer { player.repeatMode = mode }
        player.volume = 0

        player.repeatMode = .one
        player.play(tracks, startAt: 0)
        try await waitForPlayback(player, track: tracks[0])
        player.seek(to: player.duration - 4)
        try await waitForRestart(player, of: tracks[0])
        try await assertSound(player, label: "Repeat One, after the song started over")
        XCTAssertEqual(player.current, tracks[0], "still the same song")

        player.repeatMode = .all
        player.jump(to: 1)
        try await waitForPlayback(player, track: tracks[1])
        player.seek(to: player.duration - 4)
        try await waitForPlayback(player, track: tracks[0], timeout: 20)
        try await assertSound(player, label: "Repeat All, after the last song handed over to the first")
        player.togglePlayPause()
    }

    /// SoundCloud serves HLS only, and AVFoundation runs no audio tap on HLS items. So this checks the
    /// player reaches playback and moves past a seek, and separately decodes the HLS segment at the
    /// seek point. The player's rendered output is not measured here.
    func testSoundCloudHLSPlaysAndSegmentAtSeekHasSignal() async throws {
        let found = try await SoundCloud.shared.searchTracks("lofi hip hop beat", limit: 20)
        let player = Player.shared
        player.volume = 0
        for candidate in found where candidate.durationMs > 60_000 {
            guard let id = Int64(candidate.id.dropFirst(SoundCloudIDs.track.count)),
                  let stream = try? await SoundCloud.shared.stream(id) else { continue }
            player.play([candidate], startAt: 0)
            try await waitForPlayback(player, track: candidate)
            player.seek(to: 30)
            try await Task.sleep(nanoseconds: 3_000_000_000)
            XCTAssertTrue(player.isPlaying)
            XCTAssertGreaterThan(player.position, 31, "the position moves on after the seek")
            player.togglePlayPause()
            let rms = try await hlsSegmentRMS(stream.url, at: 30)
            print("live: SoundCloud \(stream.hls ? "HLS" : "file") \(stream.mimeType): segment rms=\(rms) position=\(player.position)")
            XCTAssertGreaterThan(rms, 0.005, "the segment at 30 s decodes to sound")
            return
        }
        XCTFail("No SoundCloud track among the results could be opened.")
    }

    /// The Home page as anyone gets it, and an album of the new releases opened as a playlist.
    func testYouTubeMusicHomeAndNewReleases() async throws {
        let home = try await YouTubeMusic.shared.homeShelves()
        XCTAssertFalse(home.isEmpty, "the anonymous Home page has rows")
        print("live: home", home.map { "\($0.title) (\($0.items.count))" })
        let releases = try await YouTubeMusic.shared.newReleaseShelves()
        print("live: new releases", releases.map { "\($0.title) (\($0.items.count))" })
        let album = try XCTUnwrap(releases.flatMap(\.items).first { $0.kind == .album }, "a new album is listed")
        let tracks = try await YouTubeMusic.shared.playlist(String(album.id.dropFirst(YouTubeIDs.playlist.count)))
        XCTAssertFalse(tracks.isEmpty)
        XCTAssertGreaterThan(tracks.first?.durationMs ?? 0, 0)
    }

    /// With video by default the picture loads from the moment the track starts: a frame must be
    /// there to show within moments, without waiting for the audio first.
    func testMusicVideoIsReadyMomentsAfterTheTrackStarts() async throws {
        let player = Player.shared
        player.volume = 0
        let video = MusicVideo()
        // Two videos of different lengths: the wait must not grow with the file.
        for (id, name) in [("dQw4w9WgXcQ", "Never Gonna Give You Up"), ("fJ9rUzIMcZQ", "Bohemian Rhapsody")] {
            let track = Music(id: "ytm:track:\(id)", title: name, subtitle: "", kind: .track)
            let start = Date()
            player.play([track], startAt: 0)
            XCTAssertEqual(player.videoID, id, "known before the audio is")
            video.follow(player.videoID, audio: { player.engine }) { true }
            while !video.ready, !video.failed, Date().timeIntervalSince(start) < 15 { try await Task.sleep(nanoseconds: 20_000_000) }
            let wait = Date().timeIntervalSince(start)
            print("live: video of \(name) ready \(String(format: "%.2f", wait)) s after play")
            XCTAssertTrue(video.ready)
            XCTAssertLessThan(wait, 2.5)
            try await waitForPlayback(player, track: track)
            try await assertPicture(video, player, label: "preloaded \(name)")
        }
        video.follow(nil, audio: { player.engine }) { true }
        player.togglePlayPause()
    }

    /// The music video beside the audio, as the large player shows it: the picture is decoded (not
    /// only loaded), stays with the audio after a seek and a pause, and follows into the next track,
    /// while the audio's decoded signal stays audible.
    func testMusicVideoFollowsTheAudioAfterASeekAndAcrossTransition() async throws {
        // Official music videos, and a "song" whose picture is only its cover.
        let first = Music(id: "ytm:track:dQw4w9WgXcQ", title: "Never Gonna Give You Up", subtitle: "Rick Astley", kind: .track)
        let second = Music(id: "ytm:track:djV11Xbc914", title: "Take On Me", subtitle: "a-ha", kind: .track)
        let artTrack = try await YouTubeMusic.shared.searchSongs("Rick Astley Never Gonna Give You Up").first
        let song = try XCTUnwrap(artTrack)
        let songHasVideo = try await YouTubeMusic.shared.hasMusicVideo(String(song.id.dropFirst(YouTubeIDs.track.count)))
        XCTAssertFalse(songHasVideo, "a song shows its cover")

        let player = Player.shared
        player.volume = 0
        player.play([first, second], startAt: 0)
        try await waitForPlayback(player, track: first)
        let video = MusicVideo()
        var following = Task { await video.show(player.videoID, following: { player.engine }) }
        defer { following.cancel() }

        try await assertPicture(video, player, label: "at the start")
        XCTAssertTrue(player.hasMusicVideo, "known from the track's loading, for the large player's button")
        XCTAssertGreaterThan(video.aspect, 1.2, "a widescreen picture")

        player.seek(to: (player.duration * 0.6).rounded())
        try await assertPicture(video, player, label: "after a seek")
        try await assertSound(player, label: "video: after a seek")

        player.togglePlayPause()
        try await Task.sleep(nanoseconds: 1_500_000_000)
        XCTAssertEqual(video.engine.rate, 0, "the picture pauses with the audio")
        XCTAssertEqual(video.engine.currentTime().seconds, player.engine.currentTime().seconds, accuracy: 0.3)
        player.togglePlayPause()
        try await assertPicture(video, player, label: "after a pause")

        player.seek(to: player.duration - 4)
        try await waitForPlayback(player, track: second, timeout: 20)
        // The large player restarts this when the video playing changes.
        following.cancel()
        following = Task { await video.show(player.videoID, following: { player.engine }) }
        try await assertPicture(video, player, label: "in the next track")
        try await assertSound(player, label: "video: after the transition")

        following.cancel()
        try await Task.sleep(nanoseconds: 800_000_000)
        XCTAssertNil(video.engine.currentItem, "stopping the picture stops reading it")
        try await assertSound(player, label: "video: after the large player closed")
        player.togglePlayPause()
    }

    /// Black bars are measured in decoded frames of real videos, and the picture found is in the frame.
    func testMusicVideoBlackBarsAreMeasured() async throws {
        let player = Player.shared
        player.volume = 0
        let video = MusicVideo()
        for (id, name) in [("dQw4w9WgXcQ", "Never Gonna Give You Up"), ("djV11Xbc914", "Take On Me"), ("4NRXx6U8ABQ", "Blinding Lights")] {
            let track = Music(id: "ytm:track:\(id)", title: name, subtitle: "", kind: .track)
            player.play([track], startAt: 0)
            video.follow(player.videoID, audio: { player.engine }) { true }
            try await waitForPlayback(player, track: track)
            let deadline = Date().addingTimeInterval(20)
            // Past the first seconds, which are often black.
            while Date() < deadline, !(video.ready && player.position > 8 && video.lit != nil) {
                try await Task.sleep(nanoseconds: 200_000_000)
            }
            let lit = try XCTUnwrap(video.lit, "\(name): a decoded frame was read")
            print("live: bars of \(name): lit \(lit), cropped to \(video.content), aspect \(video.aspect)")
            XCTAssertTrue(VideoBars.wholeFrame.contains(video.content), name)
            XCTAssertGreaterThanOrEqual(video.content.width, VideoBars.minimumPicture, name)
        }
        video.follow(nil, audio: { player.engine }) { true }
        player.togglePlayPause()
    }

    /// The menu bar player's panel closed and opened again at different speeds, and seeks made from
    /// it: each time the picture must be back in step with the audio within moments.
    func testMusicVideoResumesAfterThePanelReopensAndAfterSeeks() async throws {
        let player = Player.shared
        player.volume = 0
        let track = Music(id: "ytm:track:dQw4w9WgXcQ", title: "Never Gonna Give You Up", subtitle: "", kind: .track)
        player.play([track], startAt: 0)
        try await waitForPlayback(player, track: track)
        let video = MusicVideo()
        var visible = true
        let id = try XCTUnwrap(player.videoID)
        video.follow(id, audio: { player.engine }) { visible }
        var slow = [String]()
        // How long the picture's seeks take, for the stall timeout.
        let realSeek = video.seekPicture
        var seekTimes = [Double]()
        video.seekPicture = { engine, time, done in
            let start = Date()
            realSeek(engine, time) { finished in
                Task { @MainActor in if finished { seekTimes.append(Date().timeIntervalSince(start)) } }
                done(finished)
            }
        }
        defer { print("live: picture seeks took \(seekTimes.sorted().map { String(format: "%.2f", $0) }.joined(separator: " ")) s") }
        // The panel's layer on the picture, in no window, as while the panel is closed: nothing draws it.
        // (A test cannot make windows: xctest has no application of its own.)
        let playerLayer = AVPlayerLayer(player: video.engine)
        defer { playerLayer.player = nil }

        func inStep(_ label: String) async throws {
            let start = Date()
            var steady = 0
            func drift() -> Double { video.engine.currentTime().seconds - player.engine.currentTime().seconds }
            while Date().timeIntervalSince(start) < 8, steady < 5 {
                let ok = video.ready && video.engine.rate != 0 && player.engine.timeControlStatus == .playing && abs(drift()) < 0.15
                steady = ok ? steady + 1 : 0
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            let took = Date().timeIntervalSince(start)
            let state = "ready=\(video.ready) failed=\(video.failed) rate=\(video.engine.rate) status=\(video.engine.currentItem?.status.rawValue ?? -1) "
                + "video=\(video.engine.timeControlStatus.rawValue) audio=\(player.engine.timeControlStatus.rawValue) drift=\(String(format: "%.2f", drift()))"
            print("live: panel \(label): \(steady == 5 ? "in step" : "STUCK") after \(String(format: "%.1f", took)) s — \(state)")
            if steady < 5 { slow.append(label) } else { try await assertPicture(video, player, label: "panel \(label)") }
        }

        try await inStep("first open")
        // Closed and opened again: without the setting the picture is let go and loaded again.
        for gap in [0.05, 0.3, 1.0, 3.0] {
            video.follow(nil, audio: { player.engine }) { visible }
            try await Task.sleep(nanoseconds: UInt64(gap * 1e9))
            video.follow(id, audio: { player.engine }) { visible }
            try await inStep("reopened after \(gap) s")
        }
        // With the setting the picture stays loaded and only pauses while nothing shows it.
        for gap in [0.05, 0.3, 1.0, 3.0] {
            visible = false
            try await Task.sleep(nanoseconds: UInt64(gap * 1e9))
            visible = true
            try await inStep("shown again after \(gap) s hidden")
        }
        // Seeks from the panel's slider: single ones, and a second one while the first is settling.
        for fraction in [0.2, 0.7, 0.35] {
            player.seek(to: (player.duration * fraction).rounded())
            try await inStep("seek to \(fraction)")
        }
        for gap in [0.1, 0.4, 0.8] {
            player.seek(to: (player.duration * 0.5).rounded())
            try await Task.sleep(nanoseconds: UInt64(gap * 1e9))
            player.seek(to: (player.duration * 0.6).rounded())
            try await inStep("two seeks \(gap) s apart")
        }
        // A seek while the picture is hidden, then shown.
        visible = false
        player.seek(to: (player.duration * 0.3).rounded())
        try await Task.sleep(nanoseconds: 500_000_000)
        visible = true
        try await inStep("seek while hidden")

        video.follow(nil, audio: { player.engine }) { true }
        player.togglePlayPause()
        XCTAssertEqual(slow, [], "the picture got stuck")
    }

    /// AVFoundation sometimes never finishes a seek of the picture, which left it paused until the
    /// next track. A seek that does not finish is cancelled and made again; seeks that keep stalling
    /// load the picture again.
    func testMusicVideoRecoversFromSeeksThatNeverFinish() async throws {
        let player = Player.shared
        player.volume = 0
        let track = Music(id: "ytm:track:dQw4w9WgXcQ", title: "Never Gonna Give You Up", subtitle: "", kind: .track)
        player.play([track], startAt: 0)
        try await waitForPlayback(player, track: track)
        let video = MusicVideo()
        video.follow(player.videoID, audio: { player.engine }) { true }
        try await assertPicture(video, player, label: "before any stall")

        for stalls in [1, VideoSync.stalledSeeksBeforeReload] {
            var swallowed = 0
            let real = video.seekPicture
            // The next seeks are never made and never finish.
            video.seekPicture = { engine, time, done in
                if swallowed < stalls { swallowed += 1 } else { real(engine, time, done) }
            }
            player.seek(to: (player.duration * (stalls == 1 ? 0.3 : 0.6)).rounded())
            let start = Date()
            try await assertPicture(video, player, label: "after \(stalls) stalled seek(s)")
            let took = Date().timeIntervalSince(start)
            print("live: video back in step \(String(format: "%.1f", took)) s after \(stalls) stalled seek(s)")
            XCTAssertEqual(swallowed, stalls)
            video.seekPicture = real
        }
        video.follow(nil, audio: { player.engine }) { true }
        player.togglePlayPause()
    }

    /// Waits for the picture to be in step with the audio, then decodes frames over two seconds and
    /// checks that they hold an image that moves.
    private func assertPicture(_ video: MusicVideo, _ player: Player, label: String) async throws {
        func drift() -> Double { video.engine.currentTime().seconds - player.engine.currentTime().seconds }
        let deadline = Date().addingTimeInterval(25)
        // In step: not just once while seeking past each other, but over a second.
        var steady = 0
        while Date() < deadline, steady < 5 {
            let inStep = video.ready && video.engine.rate != 0 && player.engine.timeControlStatus == .playing && abs(drift()) < 0.15
            steady = inStep ? steady + 1 : 0
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        XCTAssertEqual(steady, 5, "\(label): the picture caught up with the audio (drift \(drift()))")
        let item = try XCTUnwrap(video.engine.currentItem, "\(label): a picture is loaded")
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        item.add(output)
        defer { item.remove(output) }
        var frames = [[UInt8]]()
        var drifts = [Double]()
        for _ in 0..<10 {
            try await Task.sleep(nanoseconds: 200_000_000)
            drifts.append(drift())
            if let buffer = output.copyPixelBuffer(forItemTime: output.itemTime(forHostTime: CACurrentMediaTime()), itemTimeForDisplay: nil) {
                frames.append(luma(buffer))
            }
        }
        let contrast = frames.map { frame -> Double in
            let mean = frame.reduce(0.0) { $0 + Double($1) } / Double(frame.count)
            return (frame.reduce(0.0) { $0 + (Double($1) - mean) * (Double($1) - mean) } / Double(frame.count)).squareRoot()
        }.max() ?? 0
        let moving = zip(frames, frames.dropFirst()).contains { $0 != $1 }
        let worst = drifts.map(abs).max() ?? .infinity
        print("live: video \(label): frames=\(frames.count) contrast=\(contrast) worst drift=\(worst) size=\(item.presentationSize)")
        XCTAssertGreaterThanOrEqual(frames.count, 5, "\(label): frames are decoded")
        XCTAssertGreaterThan(contrast, 10, "\(label): the frames are not blank")
        XCTAssertTrue(moving, "\(label): the picture moves")
        XCTAssertLessThan(worst, 0.2, "\(label): the picture stays with the audio")
    }

    /// A coarse grid of brightness values of a BGRA frame.
    private func luma(_ buffer: CVPixelBuffer) -> [UInt8] {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self) else { return [] }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let row = CVPixelBufferGetBytesPerRow(buffer)
        return (0..<32).flatMap { y in
            (0..<32).map { x in
                let pixel = base + (y * height / 32) * row + (x * width / 32) * 4
                return UInt8((Int(pixel[0]) + Int(pixel[1]) + Int(pixel[2])) / 3)
            }
        }
    }

    /// Downloads the init section and the media segment covering [seconds], and decodes them.
    private func hlsSegmentRMS(_ playlist: URL, at seconds: Double) async throws -> Double {
        let (data, _) = try await HTTP.data(URLRequest(url: playlist), "HLS playlist")
        let lines = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init)
        var initURL: URL?
        var elapsed = 0.0
        var duration = 0.0
        var segment: URL?
        for line in lines {
            if line.hasPrefix("#EXT-X-MAP:"), let uri = line.firstMatch("URI=\"([^\"]+)\"")?[1] {
                initURL = URL(string: uri, relativeTo: playlist)
            } else if line.hasPrefix("#EXTINF:") {
                duration = Double(line.dropFirst(8).prefix { $0 != "," }) ?? 0
            } else if !line.hasPrefix("#"), !line.isEmpty {
                if elapsed + duration > seconds { segment = URL(string: line, relativeTo: playlist); break }
                elapsed += duration
            }
        }
        let media = try XCTUnwrap(segment, "a segment covers \(seconds) s")
        var bytes = Data()
        if let initURL { bytes += try await HTTP.data(URLRequest(url: initURL), "HLS init").0 }
        bytes += try await HTTP.data(URLRequest(url: media), "HLS segment").0
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("unify-hls-\(UUID().uuidString).\(initURL == nil ? "mp3" : "mp4")")
        try bytes.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let asset = AVURLAsset(url: file)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        let track = try XCTUnwrap(tracks.first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
        ])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var sum = 0.0
        var count = 0
        while let buffer = output.copyNextSampleBuffer(), let block = CMSampleBufferGetDataBuffer(buffer) {
            var length = 0
            var pointer: UnsafeMutablePointer<CChar>?
            CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &pointer)
            guard let pointer else { continue }
            pointer.withMemoryRebound(to: Float.self, capacity: length / 4) { floats in
                for index in 0..<(length / 4) { sum += Double(floats[index] * floats[index]) }
            }
            count += length / 4
        }
        XCTAssertGreaterThan(count, 44_100, "the segment holds at least a second of audio")
        return count > 0 ? (sum / Double(count)).squareRoot() : 0
    }

    // MARK: Helpers

    private func waitForPlayback(_ player: Player, track: Music, timeout: TimeInterval = 30) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if player.current == track, player.isPlaying, !player.isLoading, player.position > 0.5 { return }
            if let message = player.message { XCTFail("\(track.title): \(message)"); throw CancellationError() }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        XCTFail("\(track.title) did not start within \(Int(timeout)) s")
        throw CancellationError()
    }

    /// Waits for `track` to run to its end and play again from its start.
    private func waitForRestart(_ player: Player, of track: Music, timeout: TimeInterval = 20) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        var reachedEnd = false
        while Date() < deadline {
            if player.position > player.duration - 2 { reachedEnd = true }
            if reachedEnd, player.current == track, player.isPlaying, player.position > 0.5, player.position < 5 { return }
            if let message = player.message { XCTFail("\(track.title): \(message)"); throw CancellationError() }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTFail("\(track.title) did not start over within \(Int(timeout)) s")
        throw CancellationError()
    }

    private func assertSound(_ player: Player, label: String) async throws {
        try await Task.sleep(nanoseconds: 800_000_000)
        _ = player.meter.take()
        try await Task.sleep(nanoseconds: 2_500_000_000)
        let (rms, samples) = player.meter.take()
        print("live: \(label): rms=\(rms) samples=\(samples) position=\(player.position)")
        XCTAssertGreaterThan(samples, 44_100, "\(label): the tap saw rendered audio")
        XCTAssertGreaterThan(rms, 0.005, "\(label): the decoded signal is not silence")
    }
}
