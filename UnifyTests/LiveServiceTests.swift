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
        let videoID = await TrackMatcher.resolve(query)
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
