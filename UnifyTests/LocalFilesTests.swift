import AVFoundation
import XCTest

/// Audio files from this Mac: read with their tags, found again after a move, counted as downloaded,
/// added to local playlists, and played from where they are. The files are tones made here; playback is
/// checked on the decoded signal, after a seek and into the next file too.
@MainActor
final class LocalFilesTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("unify-files-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        for added in LocalFiles.shared.folders { LocalFiles.shared.removeFolder(added.id) }
        LocalFiles.shared.remove(Set(LocalFiles.shared.all.map(\.id)))
        try? FileManager.default.removeItem(at: folder)
    }

    private func library() -> LocalFiles { LocalFiles(folder: folder.appendingPathComponent("library", isDirectory: true)) }

    // MARK: The library

    func testAFileIsReadWithItsTagsAndCover() async throws {
        let tone = try tone(hertz: 440, seconds: 3, name: "plain")
        let tagged = try await tagged(tone, title: "Sine Song", artist: "Test Artist", album: "Test Album")
        let files = library()
        let added = await files.add([tagged])
        XCTAssertEqual(added.skipped, [])
        XCTAssertEqual(added.folders, [], "a file on its own goes to Added Files")
        let track = try XCTUnwrap(added.tracks.first)
        XCTAssertEqual(files.files(in: LocalFileIDs.addedFiles).map(\.id), [track.id])
        XCTAssertTrue(track.isLocalFile)
        XCTAssertEqual(track.source, .file)
        XCTAssertEqual(track.title, "Sine Song")
        XCTAssertEqual(track.subtitle, "Test Artist")
        XCTAssertEqual(track.album, "Test Album")
        XCTAssertEqual(Double(track.durationMs), 3000, accuracy: 100)
        let cover = try XCTUnwrap(track.imageURL, "the embedded cover is kept")
        XCTAssertNotNil(NSImage(contentsOf: cover), "and it is a picture")
    }

    func testAnUntaggedFileIsNamedAfterItsFile() async throws {
        let files = library()
        let added = await files.add([try tone(hertz: 440, seconds: 2, name: "My Recording")])
        let track = try XCTUnwrap(added.tracks.first)
        XCTAssertEqual(track.title, "My Recording")
        XCTAssertEqual(track.subtitle, "")
        XCTAssertNil(track.imageURL)
    }

    func testAFolderIsAddedAsAFolderWithItsSongsInNameOrder() async throws {
        let album = folder.appendingPathComponent("Album", isDirectory: true)
        let disc = album.appendingPathComponent("Disc 2", isDirectory: true)
        try FileManager.default.createDirectory(at: disc, withIntermediateDirectories: true)
        _ = try tone(hertz: 550, seconds: 1, name: "02 Second", in: album)
        _ = try tone(hertz: 440, seconds: 1, name: "01 First", in: album)
        _ = try tone(hertz: 660, seconds: 1, name: "01 Deeper", in: disc)
        try Data("notes".utf8).write(to: album.appendingPathComponent("notes.txt"))
        // Called .mp3, but no audio: it cannot play.
        try Data("not audio".utf8).write(to: album.appendingPathComponent("broken.mp3"))

        let files = library()
        let first = await files.add([album])
        let id = try XCTUnwrap(first.folders.first)
        XCTAssertEqual(files.folders.map(\.name), ["Album"])
        XCTAssertEqual(files.name(of: id), "Album")
        XCTAssertEqual(first.tracks.map(\.title), ["01 First", "02 Second", "01 Deeper"], "audio files only, subfolders too, in name order")
        XCTAssertEqual(files.files(in: id).map(\.music.title), ["01 First", "02 Second", "01 Deeper"])
        XCTAssertEqual(first.skipped, ["broken.mp3"])
        XCTAssertTrue(files.files(in: LocalFileIDs.addedFiles).isEmpty)

        let again = await files.add([album])
        XCTAssertEqual(again.folders, [id], "the same folder is searched again, not added twice")
        XCTAssertEqual(files.folders.count, 1)
        XCTAssertEqual(files.all.count, 3)

        let reread = LocalFiles(folder: folder.appendingPathComponent("library", isDirectory: true))
        XCTAssertEqual(reread.all, files.all, "the library is kept for the next launch")
        XCTAssertEqual(reread.folders, files.folders)
    }

    func testASongAddedOnItsOwnMovesIntoAFolderAddedLater() async throws {
        let album = folder.appendingPathComponent("Later", isDirectory: true)
        try FileManager.default.createDirectory(at: album, withIntermediateDirectories: true)
        let song = try tone(hertz: 440, seconds: 1, name: "Loose", in: album)
        let files = library()
        let looseAdded = await files.add([song])
        let loose = try XCTUnwrap(looseAdded.tracks.first)
        XCTAssertEqual(files.files(in: LocalFileIDs.addedFiles).map(\.id), [loose.id])
        let folderAdded = await files.add([album])
        let id = try XCTUnwrap(folderAdded.folders.first)
        XCTAssertEqual(files.files(in: id).map(\.id), [loose.id], "the same track, now in its folder")
        XCTAssertTrue(files.files(in: LocalFileIDs.addedFiles).isEmpty)
    }

    func testSearchingAFolderAgainFindsNewSongsAndLetsGoOfDeletedOnes() async throws {
        let album = folder.appendingPathComponent("Changing", isDirectory: true)
        try FileManager.default.createDirectory(at: album, withIntermediateDirectories: true)
        let old = try tone(hertz: 440, seconds: 1, name: "Old", in: album)
        let files = library()
        let added = await files.add([album])
        let id = try XCTUnwrap(added.folders.first)
        let oldID = try XCTUnwrap(files.files(in: id).first?.id)

        try FileManager.default.removeItem(at: old)
        _ = try tone(hertz: 550, seconds: 1, name: "New", in: album)
        let gone = await files.rescan(id)
        XCTAssertEqual(gone, [oldID])
        XCTAssertEqual(files.files(in: id).map(\.music.title), ["New"])

        // A folder that cannot be found (a disk not connected) keeps its songs.
        try FileManager.default.removeItem(at: album)
        let none = await files.rescan(id)
        XCTAssertEqual(none, [])
        XCTAssertEqual(files.files(in: id).map(\.music.title), ["New"])

        XCTAssertEqual(files.removeFolder(id).count, 1)
        XCTAssertTrue(files.folders.isEmpty)
        XCTAssertTrue(files.all.isEmpty)
    }

    func testALibraryKeptBeforeFoldersIsReadAsAddedFiles() throws {
        let place = folder.appendingPathComponent("old", isDirectory: true)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        let entry = LocalFile(music: Music(id: LocalFileIDs.track + "old", title: "Old", subtitle: "", kind: .track),
                              path: "/tmp/old.m4a", bookmark: nil, addedAt: Date(), folder: nil)
        AppFiles.write([entry], to: place.appendingPathComponent("local-files.json"))
        let files = LocalFiles(folder: place)
        XCTAssertEqual(files.files(in: LocalFileIDs.addedFiles).map(\.id), [entry.id])
        XCTAssertTrue(files.folders.isEmpty)
    }

    func testAMovedFileIsFoundAgainAndARemovedOneIsGone() async throws {
        let files = library()
        let original = try tone(hertz: 440, seconds: 1, name: "Wandering")
        let added = await files.add([original])
        let track = try XCTUnwrap(added.tracks.first)
        XCTAssertEqual(files.url(for: track.id)?.path, original.standardizedFileURL.path)

        let moved = folder.appendingPathComponent("Moved Here.m4a")
        try FileManager.default.moveItem(at: original, to: moved)
        XCTAssertEqual(files.url(for: track.id)?.resolvingSymlinksInPath().path, moved.resolvingSymlinksInPath().path,
                       "the bookmark finds the file at its new place")
        XCTAssertEqual(URL(fileURLWithPath: try XCTUnwrap(files.file(track.id)).path).resolvingSymlinksInPath().path,
                       moved.resolvingSymlinksInPath().path, "and the new place is kept")

        try FileManager.default.removeItem(at: moved)
        XCTAssertNil(files.url(for: track.id), "a deleted file cannot play")
        files.remove([track.id])
        XCTAssertTrue(files.all.isEmpty)
    }

    // MARK: Downloads

    func testFilesCountAsDownloadedAndAreNeverFetched() {
        let file = Music(id: LocalFileIDs.track + "a", title: "File", subtitle: "", kind: .track)
        let song = Music(id: "ytm:track:x", title: "Song", subtitle: "", kind: .track)
        var manifest = DownloadManifest()
        manifest.collections = [DownloadedCollection(item: Music(id: "local:playlist:p", title: "P", subtitle: "", kind: .playlist),
                                                     tracks: [file, song])]
        XCTAssertEqual(manifest.missing.map(\.id), [song.id], "only the song is fetched")
        XCTAssertEqual(manifest.progress(of: "local:playlist:p")?.done, 1, "the file is there already")
        XCTAssertEqual(manifest.progress(of: "local:playlist:p")?.total, 2)
        XCTAssertTrue(Downloads.shared.isDownloaded(file.id))
    }

    // MARK: Local playlists

    func testFilesAddedToAPlaylistJoinTheLibraryAndLeaveWithIt() async throws {
        let model = makeModel()
        let playlist = model.createLocalPlaylist(named: "Mix", opening: false)
        let tones = [try tone(hertz: 440, seconds: 1, name: "One"), try tone(hertz: 550, seconds: 1, name: "Two")]
        let tracks = await model.importLocalFiles(tones, to: playlist.id)
        XCTAssertEqual(model.local.playlist(playlist.id)?.tracks.map(\.title), ["One", "Two"])
        XCTAssertEqual(Set(LocalFiles.shared.all.map(\.id)), Set(tracks.map(\.id)), "they are in Local Audio Files too")
        XCTAssertEqual(model.cachedList(for: .localFolder(LocalFileIDs.addedFiles))?.tracks.map(\.title), ["One", "Two"])

        model.removeLocalFiles([tracks[0]])
        XCTAssertEqual(model.local.playlist(playlist.id)?.tracks.map(\.title), ["Two"], "a removed file leaves the playlists")
        XCTAssertEqual(LocalFiles.shared.all.map(\.music.title), ["Two"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: tones[0].path), "and stays on disk")
    }

    func testAFolderOpensAsAListAndItsSongsLeavePlaylistsWithIt() async throws {
        let model = makeModel()
        let album = folder.appendingPathComponent("Shared", isDirectory: true)
        try FileManager.default.createDirectory(at: album, withIntermediateDirectories: true)
        let one = try tone(hertz: 440, seconds: 1, name: "One", in: album)
        _ = try tone(hertz: 550, seconds: 1, name: "Two", in: album)
        let tracks = await model.importLocalFiles([album])
        let id = try XCTUnwrap(LocalFiles.shared.folders.first?.id)
        XCTAssertEqual(model.selection, .localFolder(id), "the folder added opens")
        XCTAssertEqual(model.cachedList(for: .localFolder(id))?.tracks.map(\.title), ["One", "Two"])
        XCTAssertEqual(model.context(for: .localFolder(id))?.title, "Shared")
        XCTAssertEqual(model.page(for: try XCTUnwrap(model.context(for: .localFolder(id)))), .localFolder(id))

        let playlist = model.createLocalPlaylist(named: "Mix", tracks: tracks, opening: false)
        try FileManager.default.removeItem(at: one)
        await model.rescanLocalFolder(id)
        XCTAssertEqual(model.local.playlist(playlist.id)?.tracks.map(\.title), ["Two"], "a song deleted from the folder leaves the playlist")

        model.removeLocalFolder(id)
        XCTAssertTrue(LocalFiles.shared.folders.isEmpty)
        XCTAssertEqual(model.local.playlist(playlist.id)?.tracks, [], "and so does a removed folder's")
        XCTAssertEqual(model.selection, .localFolder(LocalFileIDs.addedFiles))
    }

    private func makeModel() -> AppModel {
        AppModel(history: ListeningHistory(file: folder.appendingPathComponent("history.json")),
                 local: LocalPlaylists(file: folder.appendingPathComponent("playlists.json")),
                 library: folder.appendingPathComponent("library.json"))
    }

    // MARK: Search

    func testTheGeneralSearchFindsLocalFilesFirst() async throws {
        let model = makeModel()
        await model.importLocalFiles([try tone(hertz: 440, seconds: 1, name: "Sunrise Over Café"),
                                      try tone(hertz: 550, seconds: 1, name: "Midnight")], opening: false)
        let found = await model.search("sunrise cafe", in: [.file])
        XCTAssertEqual(found.tracks.map(\.title), ["Sunrise Over Café"], "every word, without case or accents")
        XCTAssertEqual(found.errors, [])
        let none = await model.search("midnight", in: Set<MusicSource>())
        XCTAssertTrue(none.tracks.isEmpty, "without .file, local files are not searched")
    }

    // MARK: Playback

    func testFilesPlayFromWhereTheyAreWithSoundAfterASeekAndIntoTheNext() async throws {
        let tones = [try tone(hertz: 440, seconds: 20, name: "Tone A"), try tone(hertz: 660, seconds: 20, name: "Tone B")]
        let tracks = await LocalFiles.shared.add(tones).tracks
        XCTAssertEqual(tracks.count, 2)
        let player = Player.shared
        player.volume = 0
        player.play(tracks, startAt: 0, context: LocalFiles.shared.music(of: LocalFileIDs.addedFiles))
        try await waitForPlayback(player, track: tracks[0])
        try await assertSound(player, label: "first file")

        player.seek(to: 12)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertGreaterThanOrEqual(player.engine.currentTime().seconds, 11.9)
        try await assertSound(player, label: "after a seek to 12 s")

        player.next()
        try await waitForPlayback(player, track: tracks[1])
        try await assertSound(player, label: "the next file")
        player.togglePlayPause()
    }

    func testAMissingFileSaysSo() async throws {
        let url = try tone(hertz: 440, seconds: 1, name: "Gone")
        let added = await LocalFiles.shared.add([url])
        let track = try XCTUnwrap(added.tracks.first)
        try FileManager.default.removeItem(at: url)
        do {
            _ = try await PlaybackSource.prepare(track)
            XCTFail("a missing file cannot play")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("no longer on this Mac"), error.localizedDescription)
        }
    }

    // MARK: Helpers

    private func tone(hertz: Double, seconds: Double, name: String, in directory: URL? = nil) throws -> URL {
        let url = (directory ?? folder).appendingPathComponent(name + ".m4a")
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

    /// A copy of [source] with title, artist, album and a cover in its tags.
    private func tagged(_ source: URL, title: String, artist: String, album: String) async throws -> URL {
        func item(_ identifier: AVMetadataIdentifier, _ value: NSCopying & NSObjectProtocol) -> AVMetadataItem {
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = value
            item.extendedLanguageTag = "und"
            return item
        }
        let cover = NSImage(size: NSSize(width: 8, height: 8), flipped: false) { rect in
            NSColor.systemGreen.setFill(); rect.fill(); return true
        }
        let png = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(cover.tiffRepresentation))?.representation(using: .png, properties: [:]))
        let target = folder.appendingPathComponent("tagged.m4a")
        let export = try XCTUnwrap(AVAssetExportSession(asset: AVURLAsset(url: source), presetName: AVAssetExportPresetPassthrough))
        export.metadata = [
            item(.commonIdentifierTitle, title as NSString), item(.commonIdentifierArtist, artist as NSString),
            item(.commonIdentifierAlbumName, album as NSString), item(.commonIdentifierArtwork, png as NSData),
        ]
        try await export.export(to: target, as: .m4a)
        return target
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
        print("files: \(label): rms=\(rms) samples=\(samples) position=\(player.position)")
        XCTAssertGreaterThan(samples, 44_100, "\(label): the tap saw rendered audio")
        XCTAssertGreaterThan(rms, 0.05, "\(label): the decoded signal is not silence")
    }
}
