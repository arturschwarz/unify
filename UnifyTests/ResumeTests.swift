import AVFoundation
import XCTest

/// Picking up the last played song where it stopped. The songs are AAC files made here and played as
/// downloads; the decoded signal is measured after the resumed start, as for every playback test.
@MainActor
final class ResumeTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("unify-resume-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        Downloads.shared.remove(collection.id)
        try? FileManager.default.removeItem(at: folder)
    }

    private let collection = Music(id: "local:playlist:resume", title: "Resume", subtitle: "", kind: .playlist)
    private let songs = [
        Music(id: "ytm:track:resume-a", title: "A", subtitle: "Tone", kind: .track, durationMs: 20_000),
        Music(id: "ytm:track:resume-b", title: "B", subtitle: "Tone", kind: .track, durationMs: 20_000),
    ]

    func testTheSavedStateReadsBackAndAWrongPlaceIsDropped() {
        let file = folder.appendingPathComponent("last-played.json")
        let saved = PlaybackResume(queue: songs, index: 1, position: 73.5, context: collection)
        AppFiles.write(saved, to: file)
        XCTAssertEqual(PlaybackResume.read(from: file), saved)
        AppFiles.write(PlaybackResume(queue: songs, index: 5, position: 1, context: nil), to: file)
        XCTAssertNil(PlaybackResume.read(from: file), "a place outside the queue is no song")
    }

    func testARestoredSongWaitsPausedThenPlaysFromWhereItStopped() async throws {
        try adoptTones()
        let player = Player.shared
        player.volume = 0
        player.restore(PlaybackResume(queue: songs, index: 0, position: 12, context: collection))
        XCTAssertEqual(player.current, songs[0])
        XCTAssertEqual(player.position, 12)
        XCTAssertFalse(player.isPlaying, "shown, not played")
        XCTAssertNil(player.engine.currentItem, "nor loaded")
        XCTAssertEqual(player.resumeState?.position, 12, "kept as it was if the app quits again at once")

        player.togglePlayPause()
        try await waitForPlayback(player, track: songs[0])
        XCTAssertGreaterThanOrEqual(player.engine.currentTime().seconds, 11.9, "the audio starts where it stopped")
        try await assertSound(player, label: "after resuming at 12 s")
        let state = try XCTUnwrap(player.resumeState)
        XCTAssertEqual(state.position, player.engine.currentTime().seconds, accuracy: 0.6, "where it is now is what is saved")
        XCTAssertEqual(state.queue, songs)
        XCTAssertEqual(state.context, collection)
        player.togglePlayPause()
    }

    func testMovingTheSliderBeforePlayMovesTheStart() async throws {
        try adoptTones()
        let player = Player.shared
        player.volume = 0
        player.restore(PlaybackResume(queue: songs, index: 1, position: 3, context: nil))
        player.seek(to: 15)
        XCTAssertEqual(player.position, 15)
        XCTAssertNil(player.engine.currentItem, "still not loaded")
        player.togglePlayPause()
        try await waitForPlayback(player, track: songs[1])
        XCTAssertGreaterThanOrEqual(player.engine.currentTime().seconds, 14.9, "the audio starts at the slider's place")
        try await assertSound(player, label: "after resuming at the slider's 15 s")
        player.togglePlayPause()
    }

    private func adoptTones() throws {
        for (index, song) in songs.enumerated() {
            try Downloads.shared.adopt(try tone(hertz: 440 + 110 * Double(index), seconds: 20), as: song, in: collection)
        }
    }

    private func tone(hertz: Double, seconds: Double) throws -> URL {
        let url = folder.appendingPathComponent("tone-\(Int(hertz)).m4a")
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
            if player.current == track, player.isPlaying, !player.isLoading, player.engine.currentItem != nil,
               player.engine.currentTime().seconds > 0.5 { return }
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
        print("resume: \(label): rms=\(rms) samples=\(samples) position=\(player.position)")
        XCTAssertGreaterThan(samples, 44_100, "\(label): the tap saw rendered audio")
        XCTAssertGreaterThan(rms, 0.05, "\(label): the decoded signal is not silence")
    }
}
