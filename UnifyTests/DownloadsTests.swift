import AVFoundation
import XCTest

/// Downloads, checked with a stand-in for the network and with audio files made here. The playback
/// test renders real audio from downloaded files and measures the decoded signal.
@MainActor
final class DownloadsTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("unify-downloads-test-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func track(_ id: String, seconds: Int = 200) -> Music {
        Music(id: id, title: id, subtitle: "Artist", kind: .track, durationMs: seconds * 1000)
    }

    private func playlist(_ id: String) -> Music {
        Music(id: id, title: id, subtitle: "", kind: .playlist)
    }

    /// Writes a small file for each song asked for, and can be told to refuse some.
    private final class Stub: @unchecked Sendable {
        private let lock = NSLock()
        private var refused: Set<String>
        private(set) var asked: [String] = []

        init(refusing refused: Set<String> = []) { self.refused = refused }

        func allow(_ id: String) { lock.locked { _ = refused.remove(id) } }

        func fetch(_ music: Music, _ folder: URL) throws -> DownloadedTrack {
            let refuse = lock.locked { () -> Bool in
                asked.append(music.id)
                return refused.contains(music.id)
            }
            if refuse { throw YouTubeFailure(message: "refused") }
            let name = TrackDownloader.fileName(music.id) + ".m4a"
            try Data(repeating: 7, count: 100).write(to: folder.appendingPathComponent(name))
            return DownloadedTrack(file: name, bytes: 100, videoID: nil)
        }
    }

    private func store(_ stub: Stub) -> Downloads {
        Downloads(folder: folder) { music, folder, _ in try stub.fetch(music, folder) }
    }

    private func settle(_ downloads: Downloads) async throws {
        for _ in 0..<100 {
            if downloads.active.isEmpty, downloads.manifest.missing.allSatisfy({ downloads.failures[$0.id] != nil }) { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("downloads did not settle")
    }

    private func files() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0 != "downloads.json" }.sorted()
    }

    // MARK: HLS

    func testHLSPlaylistsGiveTheirInitialisationAndSegmentsInOrder() {
        let text = """
        #EXTM3U
        #EXT-X-VERSION:7
        #EXT-X-MAP:URI="init.mp4",BYTERANGE="700@0"
        #EXTINF:10.0,
        #EXT-X-BYTERANGE:1000@700
        media.mp4
        #EXTINF:10.0,
        #EXT-X-BYTERANGE:900
        media.mp4
        #EXTINF:4.5,
        https://cdn.example/other/last.m4s?x=1
        #EXT-X-ENDLIST
        """
        let base = URL(string: "https://cdn.example/a/playlist.m3u8")!
        let playlist = HLSMediaPlaylist.parse(text, base: base)
        XCTAssertEqual(playlist.initialization, .init(url: URL(string: "https://cdn.example/a/init.mp4")!, range: 0...699))
        XCTAssertEqual(playlist.segments, [
            .init(url: URL(string: "https://cdn.example/a/media.mp4")!, range: 700...1699),
            .init(url: URL(string: "https://cdn.example/a/media.mp4")!, range: 1700...2599),
            .init(url: URL(string: "https://cdn.example/other/last.m4s?x=1")!, range: nil),
        ])
    }

    func testPlainMP3PlaylistsHaveNoInitialisation() {
        let playlist = HLSMediaPlaylist.parse("#EXTM3U\n#EXTINF:10,\nseg0.mp3\n#EXTINF:10,\nseg1.mp3\n", base: URL(string: "https://x.example/p.m3u8")!)
        XCTAssertNil(playlist.initialization)
        XCTAssertEqual(playlist.segments.map(\.url.lastPathComponent), ["seg0.mp3", "seg1.mp3"])
    }

    // MARK: Store

    func testAKeptListFetchesItsSongsAndLetsGoOfWhatNoListHolds() async throws {
        let stub = Stub()
        let downloads = store(stub)
        let a = playlist("spotify:playlist:a"), b = playlist("spotify:playlist:b")
        downloads.keep(a, tracks: [track("ytm:track:1"), track("ytm:track:2")])
        downloads.keep(b, tracks: [track("ytm:track:2"), track("ytm:track:3")])
        try await settle(downloads)
        XCTAssertEqual(files(), ["ytm_track_1.m4a", "ytm_track_2.m4a", "ytm_track_3.m4a"])
        XCTAssertEqual(stub.asked.filter { $0 == "ytm:track:2" }.count, 1, "a song two lists share is fetched once")
        XCTAssertTrue(downloads.isComplete(a.id))
        XCTAssertNotNil(downloads.local(for: "ytm:track:1"))
        XCTAssertTrue(downloads.isDownloaded("ytm:track:2"), "a song shows as downloaded in every list it is in")
        XCTAssertFalse(downloads.isDownloaded("ytm:track:9"))
        XCTAssertNil(downloads.share(of: "ytm:track:1"), "no ring once it is done")

        // A newer copy of A without song 2: B still holds it.
        downloads.update(a, tracks: [track("ytm:track:1"), track("ytm:track:4")])
        try await settle(downloads)
        XCTAssertEqual(files(), ["ytm_track_1.m4a", "ytm_track_2.m4a", "ytm_track_3.m4a", "ytm_track_4.m4a"])

        downloads.remove(b.id)
        XCTAssertEqual(files(), ["ytm_track_1.m4a", "ytm_track_4.m4a"], "songs only B held are deleted")
        XCTAssertNil(downloads.local(for: "ytm:track:3"))

        // Kept between launches.
        let again = store(Stub())
        XCTAssertTrue(again.isComplete(a.id))
        XCTAssertNotNil(again.local(for: "ytm:track:4"))

        again.removeAll()
        XCTAssertEqual(files(), [])
    }

    func testASongWithNoRecordingIsSkippedAndTheListCountsAsDone() async throws {
        final class Missing: @unchecked Sendable {
            var asked = 0
        }
        let missing = Missing()
        let downloads = Downloads(folder: folder) { music, folder, _ in
            if music.id == "spotify:track:gone" {
                missing.asked += 1
                throw NoRecording(title: music.title)
            }
            return try Stub().fetch(music, folder)
        }
        let a = playlist("local:playlist:a")
        downloads.keep(a, tracks: [track("ytm:track:1"), track("spotify:track:gone")])
        try await settle(downloads)
        XCTAssertTrue(downloads.isComplete(a.id), "the list is done without the song that has no recording")
        XCTAssertEqual(downloads.progress(of: a.id)?.total, 1)
        XCTAssertEqual(downloads.skipped(in: a.id), 1)
        XCTAssertEqual(downloads.failed(in: a.id), 0)

        let again = Downloads(folder: folder) { _, _, _ in
            missing.asked += 1
            throw NoRecording(title: "gone")
        }
        try await settle(again)
        XCTAssertEqual(missing.asked, 1, "remembered between launches: not searched for again by itself")
        again.retry()
        try await settle(again)
        XCTAssertEqual(missing.asked, 2, "until tried again by hand")
    }

    func testAListNotKeptIsNotChangedByUpdates() {
        let downloads = store(Stub())
        downloads.update(playlist("spotify:playlist:x"), tracks: [track("ytm:track:1")])
        XCTAssertTrue(downloads.collections.isEmpty)
    }

    func testFailedSongsAreTriedAgainWhenAsked() async throws {
        let stub = Stub(refusing: ["ytm:track:2"])
        let downloads = store(stub)
        let a = playlist("spotify:playlist:a")
        downloads.keep(a, tracks: [track("ytm:track:1"), track("ytm:track:2")])
        try await settle(downloads)
        XCTAssertEqual(downloads.progress(of: a.id)?.done, 1)
        XCTAssertEqual(downloads.failed(in: a.id), 1)
        XCTAssertFalse(downloads.isComplete(a.id))
        XCTAssertEqual(stub.asked.filter { $0 == "ytm:track:2" }.count, 1, "not asked again by itself")

        stub.allow("ytm:track:2")
        downloads.retry()
        try await settle(downloads)
        XCTAssertTrue(downloads.isComplete(a.id))
        XCTAssertEqual(downloads.failed(in: a.id), 0)
    }

    func testAListFinishesWithSongsSkippedOrFailedAndSaysWhy() async throws {
        let stub = Stub(refusing: ["ytm:track:2"])
        let downloads = Downloads(folder: folder) { music, folder, _ in
            if music.id == "spotify:track:gone" { throw NoRecording(title: music.title) }
            return try stub.fetch(music, folder)
        }
        let a = playlist("spotify:playlist:a")
        downloads.keep(a, tracks: [track("ytm:track:1"), track("ytm:track:2"), track("spotify:track:gone")])
        try await settle(downloads)
        XCTAssertTrue(downloads.isFinished(a.id), "finished though not every song is here")
        XCTAssertFalse(downloads.isComplete(a.id))
        let problems = downloads.problems(in: a.id)
        XCTAssertEqual(problems.map(\.music.id), ["ytm:track:2", "spotify:track:gone"], "in list order")
        XCTAssertEqual(problems.map(\.skipped), [false, true])
        XCTAssertEqual(problems[0].reason, "refused")
        XCTAssertEqual(problems[1].reason, "YouTube Music has no recording of this song.")

        // Tried again, and still failing: finished again, with the same reasons.
        downloads.retry(a.id)
        XCTAssertFalse(downloads.isFinished(a.id), "running again")
        try await settle(downloads)
        XCTAssertTrue(downloads.isFinished(a.id))
        XCTAssertEqual(downloads.problems(in: a.id).count, 2)
        XCTAssertEqual(stub.asked.filter { $0 == "ytm:track:2" }.count, 2)

        // Tried again once it works.
        stub.allow("ytm:track:2")
        downloads.retry(a.id)
        try await settle(downloads)
        XCTAssertTrue(downloads.isFinished(a.id))
        XCTAssertEqual(downloads.problems(in: a.id).map(\.music.id), ["spotify:track:gone"])

        downloads.pause(a.id)
        XCTAssertFalse(downloads.isFinished(a.id), "a paused list is not finished")
    }

    /// Holds every song until opened, and counts the songs stopped while they wait.
    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var isOpen = false
        private var stops = 0

        var stopped: Int { lock.locked { stops } }
        func open() { lock.locked { isOpen = true } }

        func fetch(_ music: Music, _ folder: URL) async throws -> DownloadedTrack {
            while !lock.locked({ isOpen }) {
                do {
                    try await Task.sleep(nanoseconds: 5_000_000)
                } catch {
                    lock.locked { stops += 1 }
                    throw error
                }
            }
            return try Stub().fetch(music, folder)
        }
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<100 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("the condition was not met")
    }

    func testAPausedListStopsItsSongsAndGoesOnWhenResumed() async throws {
        let gate = Gate()
        let downloads = Downloads(folder: folder) { music, folder, _ in try await gate.fetch(music, folder) }
        let a = playlist("spotify:playlist:a"), b = playlist("spotify:playlist:b")
        downloads.keep(a, tracks: [track("ytm:track:1"), track("ytm:track:2"), track("ytm:track:3")])
        downloads.keep(b, tracks: [track("ytm:track:1")])
        try await waitUntil { downloads.reading(in: a.id).count == 2 }
        XCTAssertEqual(downloads.reading(in: a.id).map(\.music.id), ["ytm:track:1", "ytm:track:2"])

        downloads.pause(a.id)
        XCTAssertTrue(downloads.isPaused(a.id))
        XCTAssertEqual(downloads.reading(in: a.id).map(\.music.id), ["ytm:track:1"], "a song another list downloads goes on")
        try await waitUntil { gate.stopped == 1 }
        gate.open()
        try await settle(downloads)
        XCTAssertEqual(downloads.progress(of: a.id)?.done, 1)
        XCTAssertEqual(downloads.failed(in: a.id), 0, "a pause is not a failure")
        XCTAssertEqual(files(), ["ytm_track_1.m4a"], "nothing else is fetched while paused")

        // Still paused at the next launch.
        let again = store(Stub())
        XCTAssertTrue(again.isPaused(a.id))
        try await settle(again)
        XCTAssertEqual(again.progress(of: a.id)?.done, 1)

        again.resume(a.id)
        XCTAssertFalse(again.isPaused(a.id))
        try await settle(again)
        XCTAssertTrue(again.isComplete(a.id))
    }

    func testACancelledDownloadStopsItsSongsAndDeletesWhatItFetched() async throws {
        let gate = Gate()
        let downloads = Downloads(folder: folder) { music, folder, _ in
            if music.id == "ytm:track:1" { return try Stub().fetch(music, folder) }
            return try await gate.fetch(music, folder)
        }
        let a = playlist("spotify:playlist:a")
        downloads.keep(a, tracks: [track("ytm:track:1"), track("ytm:track:2"), track("ytm:track:3")])
        try await waitUntil { downloads.progress(of: a.id)?.done == 1 && downloads.reading(in: a.id).count == 2 }

        downloads.remove(a.id)
        XCTAssertFalse(downloads.isKept(a.id))
        XCTAssertTrue(downloads.active.isEmpty, "its songs stop at once")
        try await waitUntil { gate.stopped == 2 }
        XCTAssertTrue(downloads.failures.isEmpty, "a cancel is not a failure")
        XCTAssertEqual(files(), [], "the song it fetched is deleted")

        // Downloading it again starts over, not paused.
        gate.open()
        downloads.keep(a, tracks: [track("ytm:track:2")])
        try await settle(downloads)
        XCTAssertTrue(downloads.isComplete(a.id))
    }

    // MARK: Model

    private func model() -> AppModel {
        AppModel(history: ListeningHistory(file: folder.appendingPathComponent("history.json")),
                 local: LocalPlaylists(file: folder.appendingPathComponent("playlists.json")),
                 library: folder.appendingPathComponent("library.json"))
    }

    func testADownloadedListOpensWithoutItsService() async throws {
        let model = model()
        let list = playlist("spotify:playlist:offline-\(UUID().uuidString)")
        defer { Downloads.shared.remove(list.id) }
        Downloads.shared.keep(list, tracks: [track("spotify:track:a"), track("spotify:track:b")])
        // Not signed in to Spotify: the request fails, as it would without the network.
        let opened = try await model.trackList(for: .playlist(list))
        XCTAssertEqual(opened.tracks.map(\.id), ["spotify:track:a", "spotify:track:b"])
    }

    func testADownloadedLocalPlaylistFollowsItsChanges() async throws {
        let model = model()
        let made = model.createLocalPlaylist(named: "Trip", tracks: [track("ytm:track:x")], opening: false)
        defer { Downloads.shared.remove(made.id) }
        await model.download(.playlist(made.music))
        XCTAssertEqual(Downloads.shared.collections.first { $0.id == made.id }?.tracks.map(\.id), ["ytm:track:x"])

        model.local.add([track("ytm:track:y")], to: made.id)
        XCTAssertEqual(Downloads.shared.collections.first { $0.id == made.id }?.tracks.map(\.id), ["ytm:track:x", "ytm:track:y"])
        model.renameLocalPlaylist(made.id, to: "Road Trip")
        XCTAssertEqual(Downloads.shared.collections.first { $0.id == made.id }?.item.title, "Road Trip")

        model.removeLocalPlaylist(made.id)
        XCTAssertFalse(Downloads.shared.isKept(made.id), "a removed playlist's download goes with it")
    }

    /// A song taken out of a downloaded playlist is deleted from this Mac, unless another downloaded
    /// playlist still holds it.
    func testASongTakenOutOfAPlaylistIsDeletedWhenNoOtherDownloadedPlaylistHoldsIt() throws {
        let model = model()
        let x = track("ytm:track:leave-x"), y = track("ytm:track:leave-y")
        let trip = model.createLocalPlaylist(named: "Trip", tracks: [x, y], opening: false)
        let other = model.createLocalPlaylist(named: "Other", tracks: [y], opening: false)
        defer { Downloads.shared.remove(trip.id); Downloads.shared.remove(other.id) }
        // The songs on disk, as their downloads would leave them.
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let source = folder.appendingPathComponent("song.m4a")
        try Data("audio".utf8).write(to: source)
        try Downloads.shared.adopt(source, as: x, in: trip.music)
        try Downloads.shared.adopt(source, as: y, in: trip.music)
        try Downloads.shared.adopt(source, as: y, in: other.music)
        let xFile = try XCTUnwrap(Downloads.shared.local(for: x.id)).url
        let yFile = try XCTUnwrap(Downloads.shared.local(for: y.id)).url

        model.local.remove([x], from: trip.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: xFile.path), "only Trip held it: its file is deleted")
        XCTAssertFalse(Downloads.shared.isDownloaded(x.id))

        model.removeRows([0], from: trip.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: yFile.path), "Other still holds it")
        XCTAssertTrue(Downloads.shared.isDownloaded(y.id))

        model.local.remove([y], from: other.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: yFile.path), "now no downloaded playlist holds it")
        XCTAssertFalse(Downloads.shared.isDownloaded(y.id))
    }

    func testTheLibraryIsKeptForTheNextLaunch() {
        let file = folder.appendingPathComponent("library.json")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let saved = ["spotify": [playlist("spotify:playlist:p")], "youtubeMusic": [], "soundCloud": []]
        try? JSONEncoder().encode(saved).write(to: file)
        let model = AppModel(history: ListeningHistory(file: folder.appendingPathComponent("h.json")),
                             local: LocalPlaylists(file: folder.appendingPathComponent("p.json")), library: file)
        XCTAssertEqual(model.spotifyPlaylists.map(\.id), ["spotify:playlist:p"], "shown before the network answers, or without it")
    }

    // MARK: Playback

    /// Two downloaded songs play from their files: sound after a seek, and after the first runs into
    /// the second. Measured from the decoded signal, as every playback test must be.
    func testDownloadedSongsPlayFromTheirFilesWithSound() async throws {
        let collection = playlist("local:playlist:offline-playback")
        let songs = [track("ytm:track:offline-a", seconds: 20), track("ytm:track:offline-b", seconds: 20)]
        defer { Downloads.shared.remove(collection.id) }
        for (index, song) in songs.enumerated() {
            let file = try tone(hertz: 330 + 110 * Double(index), seconds: 20)
            try Downloads.shared.adopt(file, as: song, in: collection)
        }
        let player = Player.shared
        player.volume = 0
        player.play(songs, startAt: 0)
        try await waitForPlayback(player, track: songs[0])
        try await assertSound(player, label: "a downloaded song")
        player.seek(to: 12)
        try await assertSound(player, label: "after a seek in a downloaded song")
        XCTAssertGreaterThan(player.position, 12)
        player.seek(to: player.duration - 2)
        try await waitForPlayback(player, track: songs[1], timeout: 15)
        try await assertSound(player, label: "after the first downloaded song ran into the second")
        player.togglePlayPause()
    }

    /// An AAC file of a sine at [hertz], as downloads are.
    private func tone(hertz: Double, seconds: Double) throws -> URL {
        let url = folder.appendingPathComponent("tone-\(Int(hertz)).m4a")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let rate = 44_100.0
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000,
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
        let frames = AVAudioFrameCount(rate * seconds)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        for channel in 0..<2 {
            let samples = buffer.floatChannelData![channel]
            for frame in 0..<Int(frames) { samples[frame] = Float(0.4 * sin(2 * .pi * hertz * Double(frame) / rate)) }
        }
        try file.write(from: buffer)
        return url
    }

    private func waitForPlayback(_ player: Player, track: Music, timeout: TimeInterval = 15) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if player.current == track, player.isPlaying, !player.isLoading, player.position > 0.5 { return }
            if let message = player.message { XCTFail("\(track.title): \(message)"); throw CancellationError() }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTFail("\(track.title) did not start within \(Int(timeout)) s")
        throw CancellationError()
    }

    private func assertSound(_ player: Player, label: String) async throws {
        try await Task.sleep(nanoseconds: 500_000_000)
        _ = player.meter.take()
        try await Task.sleep(nanoseconds: 1_500_000_000)
        let (rms, samples) = player.meter.take()
        print("offline: \(label): rms=\(rms) samples=\(samples) position=\(player.position)")
        XCTAssertGreaterThan(samples, 44_100, "\(label): the tap saw rendered audio")
        XCTAssertGreaterThan(rms, 0.05, "\(label): the decoded signal is not silence")
    }
}
