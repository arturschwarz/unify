import Foundation
import Observation
import os

// MARK: Manifest

/// A song kept on this Mac: its file in the downloads folder, its size, and the YouTube video its
/// audio came from (for the music video, when online).
struct DownloadedTrack: Codable, Equatable {
    var file: String
    var bytes: Int64
    var videoID: String?
}

/// A playlist or list of likes kept on this Mac, with its songs as last seen.
struct DownloadedCollection: Codable, Equatable {
    /// The list as its page and the sidebar know it; its id is the collection's key.
    var item: Music
    var tracks: [Music]

    var id: String { item.id }
}

/// What is downloaded: songs by id, and the lists that asked for them, in the order they were added.
struct DownloadManifest: Codable, Equatable {
    var tracks: [String: DownloadedTrack] = [:]
    var collections: [DownloadedCollection] = []
    /// Songs with no recording to download (a Spotify track YouTube Music has no match for), by id with
    /// why: skipped, and left out of a list's progress, until tried again by hand.
    var unavailable: [String: String] = [:]

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tracks = try container.decode([String: DownloadedTrack].self, forKey: .tracks)
        collections = try container.decode([DownloadedCollection].self, forKey: .collections)
        // Kept before songs could be skipped: none are.
        unavailable = try container.decodeIfPresent([String: String].self, forKey: .unavailable) ?? [:]
    }

    /// Every song a kept list holds, each once, in list order. Audio files on this Mac are there
    /// already: they are never fetched.
    var wanted: [Music] {
        var seen = Set<String>()
        return collections.flatMap(\.tracks).filter { $0.kind == .track && !$0.isLocalFile && seen.insert($0.id).inserted }
    }

    /// Songs the lists hold that are not on disk yet.
    var missing: [Music] { wanted.filter { tracks[$0.id] == nil && unavailable[$0.id] == nil } }

    /// Songs on disk that no kept list holds any more.
    var unreferenced: [String] {
        let ids = Set(wanted.map(\.id))
        return tracks.keys.filter { !ids.contains($0) }.sorted()
    }

    func collection(_ id: String) -> DownloadedCollection? { collections.first { $0.id == id } }

    /// How many of a list's songs are on disk, of how many it has. Audio files on this Mac count as done.
    func progress(of id: String) -> (done: Int, total: Int)? {
        guard let collection = collection(id) else { return nil }
        let songs = collection.tracks.filter { $0.kind == .track }
        let available = songs.filter { unavailable[$0.id] == nil }
        return (available.filter { $0.isLocalFile || tracks[$0.id] != nil }.count, available.count)
    }

    var bytes: Int64 { tracks.values.reduce(0) { $0 + $1.bytes } }
}

// MARK: HLS

/// The parts of an HLS media playlist needed to put its audio in one file: the initialisation
/// section (fragmented MP4) and the segments, in order, each with its byte range when it has one.
struct HLSMediaPlaylist: Equatable {
    struct Part: Equatable {
        let url: URL
        let range: ClosedRange<Int64>?
    }

    var initialization: Part?
    var segments: [Part] = []

    static func parse(_ text: String, base: URL) -> HLSMediaPlaylist {
        var playlist = HLSMediaPlaylist()
        var range: ClosedRange<Int64>?
        var nextOffset: Int64 = 0
        func byteRange(_ value: String) -> ClosedRange<Int64>? {
            let parts = value.split(separator: "@")
            guard let length = parts.first.flatMap({ Int64($0) }), length > 0 else { return nil }
            let start = parts.count > 1 ? Int64(parts[1]) ?? nextOffset : nextOffset
            nextOffset = start + length
            return start...(start + length - 1)
        }
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#EXT-X-MAP:") {
                guard let uri = line.firstMatch("URI=\"([^\"]+)\"")?[1], let url = URL(string: uri, relativeTo: base) else { continue }
                let mapRange = line.firstMatch("BYTERANGE=\"([^\"]+)\"").flatMap { byteRange($0[1]) }
                playlist.initialization = Part(url: url.absoluteURL, range: mapRange)
            } else if line.hasPrefix("#EXT-X-BYTERANGE:") {
                range = byteRange(String(line.dropFirst("#EXT-X-BYTERANGE:".count)))
            } else if !line.isEmpty, !line.hasPrefix("#"), let url = URL(string: line, relativeTo: base) {
                playlist.segments.append(Part(url: url.absoluteURL, range: range))
                range = nil
            }
        }
        return playlist
    }
}

// MARK: Fetching one song

/// A song with nothing to download: YouTube Music has no recording that matches it.
struct NoRecording: LocalizedError {
    let title: String
    var errorDescription: String? { "No YouTube Music recording matches “\(title)”." }
}

/// Puts one song's audio in a file. YouTube Music tracks (and Spotify tracks, through their match)
/// are read like playback reads them; SoundCloud MP3 files are copied, and HLS is joined into one
/// file: an MP3 stream of its segments, or the fragmented MP4 of its initialisation and fragments.
enum TrackDownloader {
    static func download(_ music: Music, into folder: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> DownloadedTrack {
        let name = fileName(music.id)
        if music.id.hasPrefix(SoundCloudIDs.track), let id = Int64(music.id.dropFirst(SoundCloudIDs.track.count)) {
            let stream = try await SoundCloud.shared.stream(id)
            let file = folder.appendingPathComponent(name + (stream.mimeType.contains("mp4") ? ".m4a" : ".mp3"))
            if stream.hls {
                try await joinHLS(stream.url, into: file, progress: progress)
            } else {
                let (data, _) = try await HTTP.data(URLRequest(url: stream.url), "SoundCloud audio")
                try data.write(to: file, options: .atomic)
            }
            return DownloadedTrack(file: file.lastPathComponent, bytes: size(of: file), videoID: nil)
        }
        let videoID: String
        if music.id.hasPrefix(YouTubeIDs.track) {
            videoID = String(music.id.dropFirst(YouTubeIDs.track.count))
        } else if music.id.hasPrefix("spotify:track:") {
            let query = MatchQuery(key: music.id, title: music.title, artists: music.subtitle, durationMs: music.durationMs, album: music.album)
            guard let match = await TrackMatcher.resolve(query) else {
                throw NoRecording(title: music.title)
            }
            videoID = match
        } else {
            throw YouTubeFailure(message: "This item cannot be downloaded.")
        }
        let file = folder.appendingPathComponent(name + ".m4a")
        let partial = file.appendingPathExtension("part")
        defer { try? FileManager.default.removeItem(at: partial) }
        try await YouTubeResourceLoader(videoID: videoID).download(to: partial, progress: progress)
        try? FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: partial, to: file)
        return DownloadedTrack(file: file.lastPathComponent, bytes: size(of: file), videoID: videoID)
    }

    /// The id as a file name: letters, digits, dots and dashes only.
    static func fileName(_ id: String) -> String {
        String(id.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." ? $0 : "_" })
    }

    private static func joinHLS(_ address: URL, into file: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let (text, _) = try await HTTP.data(URLRequest(url: address), "SoundCloud playlist")
        let playlist = HLSMediaPlaylist.parse(String(decoding: text, as: UTF8.self), base: address)
        guard !playlist.segments.isEmpty else { throw SoundCloudFailure(message: "The SoundCloud stream has no segments.") }
        let parts = (playlist.initialization.map { [$0] } ?? []) + playlist.segments
        let partial = file.appendingPathExtension("part")
        defer { try? FileManager.default.removeItem(at: partial) }
        FileManager.default.createFile(atPath: partial.path, contents: nil)
        let handle = try FileHandle(forWritingTo: partial)
        for (index, part) in parts.enumerated() {
            try Task.checkCancellation()
            var request = URLRequest(url: part.url)
            if let range = part.range { request.setValue("bytes=\(range.lowerBound)-\(range.upperBound)", forHTTPHeaderField: "Range") }
            let (data, _) = try await HTTP.data(request, "SoundCloud audio")
            try handle.write(contentsOf: data)
            progress(Double(index + 1) / Double(parts.count))
        }
        try handle.close()
        try? FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: partial, to: file)
    }

    private static func size(of file: URL) -> Int64 {
        Int64((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
    }
}

// MARK: Store

/// The playlists kept on this Mac and their songs' files. A kept list follows its playlist: a newer
/// copy seen online adds its new songs and lets go of those taken out, and a song no kept list holds
/// any more is deleted. Songs download two at a time, in list order; one that fails is tried again
/// the next time downloads start. YouTube's bot check pauses them all, since every song after would
/// be refused too.
@MainActor
@Observable
final class Downloads {
    /// Under tests: a folder of its own, and nothing fetched from the network.
    static let shared = NSClassFromString("XCTestCase") != nil
        ? Downloads(folder: FileManager.default.temporaryDirectory.appendingPathComponent("unify-downloads-\(UUID().uuidString)", isDirectory: true),
                    fetch: { _, _, _ in throw YouTubeFailure(message: "Unit tests do not download.") })
        : Downloads(folder: AppFiles.url("Downloads"))

    typealias Fetch = (Music, URL, @escaping @Sendable (Double) -> Void) async throws -> DownloadedTrack

    private(set) var manifest: DownloadManifest
    /// The songs being read now, with how far each has got.
    private(set) var active: [String: Double] = [:]
    /// Songs that failed since downloads last started, with why.
    private(set) var failures: [String: String] = [:]
    /// Why downloads stopped by themselves, when they did.
    private(set) var paused: String?

    let folder: URL
    @ObservationIgnored private let file: URL
    @ObservationIgnored private let fetch: Fetch
    @ObservationIgnored private var workers: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var unsaved = 0
    private static let concurrent = 2
    private static let log = Logger(subsystem: "in.unify.mac", category: "downloads")

    init(folder: URL, fetch: Fetch? = nil) {
        self.folder = folder
        file = folder.appendingPathComponent("downloads.json")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        manifest = AppFiles.read(DownloadManifest.self, from: file) ?? DownloadManifest()
        self.fetch = fetch ?? { music, folder, progress in try await TrackDownloader.download(music, into: folder, progress: progress) }
        // A list kept while the app quit picks up where it stopped.
        Task { self.schedule() }
    }

    // MARK: Questions

    func isKept(_ id: String) -> Bool { manifest.collection(id) != nil }

    /// Whether every song of the list is on disk.
    func isComplete(_ id: String) -> Bool {
        guard let progress = manifest.progress(of: id) else { return false }
        return progress.done == progress.total
    }

    func progress(of id: String) -> (done: Int, total: Int)? { manifest.progress(of: id) }

    /// How much of the list is on disk, counting songs partly read.
    func fraction(of id: String) -> Double {
        guard let collection = manifest.collection(id), let progress = manifest.progress(of: id), progress.total > 0 else { return 0 }
        let partial = Set(collection.tracks.map(\.id)).reduce(0.0) { $0 + (active[$1] ?? 0) }
        return min((Double(progress.done) + partial) / Double(progress.total), 1)
    }

    /// Songs of the list that failed since downloads last started.
    func failed(in id: String) -> Int {
        manifest.collection(id)?.tracks.filter { failures[$0.id] != nil }.count ?? 0
    }

    /// Songs of the list skipped because there is nothing to download.
    func skipped(in id: String) -> Int {
        manifest.collection(id)?.tracks.filter { manifest.unavailable[$0.id] != nil }.count ?? 0
    }

    /// Whether songs of the list are being read now.
    func isDownloading(_ id: String) -> Bool {
        manifest.collection(id)?.tracks.contains { active[$0.id] != nil } ?? false
    }

    /// The file a song plays from without the network, and the video its audio came from.
    func local(for trackID: String) -> (url: URL, videoID: String?)? {
        guard let track = manifest.tracks[trackID] else { return nil }
        let url = folder.appendingPathComponent(track.file)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return (url, track.videoID)
    }

    var collections: [DownloadedCollection] { manifest.collections }

    /// Whether the song is on this Mac, as the manifest knows it: cheap enough for every row of a list.
    func isDownloaded(_ trackID: String) -> Bool { trackID.hasPrefix(LocalFileIDs.track) || manifest.tracks[trackID] != nil }

    /// How far the song's download has got, while it is being read.
    func share(of trackID: String) -> Double? { active[trackID] }

    // MARK: Changes

    /// Keeps [item]'s songs on this Mac from now on.
    func keep(_ item: Music, tracks: [Music]) {
        if let index = manifest.collections.firstIndex(where: { $0.id == item.id }) {
            manifest.collections[index] = DownloadedCollection(item: item, tracks: tracks)
        } else {
            manifest.collections.append(DownloadedCollection(item: item, tracks: tracks))
        }
        failures = [:]
        paused = nil
        changed()
    }

    /// A newer copy of a kept list: its new songs are fetched, songs taken out are let go. Lists not
    /// kept are left alone.
    func update(_ item: Music, tracks: [Music]) {
        guard let index = manifest.collections.firstIndex(where: { $0.id == item.id }) else { return }
        let updated = DownloadedCollection(item: item, tracks: tracks)
        guard manifest.collections[index] != updated else { return }
        manifest.collections[index] = updated
        changed()
    }

    /// Stops keeping a list; songs no other kept list holds are deleted.
    func remove(_ id: String) {
        manifest.collections.removeAll { $0.id == id }
        changed()
    }

    /// Tries the songs that failed again, and goes on after a pause.
    func retry() {
        failures = [:]
        manifest.unavailable = [:]
        paused = nil
        schedule()
    }

    func removeAll() {
        manifest.collections = []
        changed()
    }

    /// Adds a file already on disk as the download of [track], as kept by [collection]. For tests that
    /// play downloads without the network.
    func adopt(_ source: URL, as track: Music, in collection: Music) throws {
        let name = TrackDownloader.fileName(track.id) + "." + source.pathExtension
        let target = folder.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.copyItem(at: source, to: target)
        let size = Int64((try? target.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        manifest.tracks[track.id] = DownloadedTrack(file: name, bytes: size, videoID: nil)
        var tracks = manifest.collection(collection.id)?.tracks ?? []
        if !tracks.contains(track) { tracks.append(track) }
        keep(collection, tracks: tracks)
    }

    private func changed() {
        prune()
        save()
        schedule()
    }

    /// Deletes the files of songs no kept list holds.
    private func prune() {
        for id in manifest.unreferenced where workers[id] == nil {
            if let track = manifest.tracks.removeValue(forKey: id) {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(track.file))
            }
        }
    }

    private func save() {
        unsaved = 0
        AppFiles.write(manifest, to: file)
    }

    // MARK: Work

    /// Starts reading missing songs, as many at a time as allowed.
    private func schedule() {
        guard paused == nil else { return }
        let waiting = manifest.missing.filter { workers[$0.id] == nil && failures[$0.id] == nil }
        for music in waiting.prefix(max(0, Self.concurrent - workers.count)) {
            workers[music.id] = Task { await self.run(music) }
        }
    }

    private func run(_ music: Music) async {
        active[music.id] = 0
        let id = music.id
        do {
            let track = try await fetch(music, folder) { share in
                Task { @MainActor [weak self] in
                    if self?.active[id] != nil { self?.active[id] = share }
                }
            }
            if Set(manifest.wanted.map(\.id)).contains(id) {
                manifest.tracks[id] = track
                unsaved += 1
                if unsaved >= 5 || manifest.missing.isEmpty { save() }
            } else {
                // The list let go of it while it was on its way.
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(track.file))
            }
        } catch {
            // Every failure is noted, so the song is not asked for again at once.
            Self.log.notice("download failed: \(error.localizedDescription, privacy: .public)")
            if error is NoRecording {
                manifest.unavailable[id] = error.localizedDescription
                save()
            } else {
                failures[id] = error.localizedDescription
            }
            if (error as? YouTubeFailure)?.status == YouTubeFailure.botCheck {
                paused = "YouTube asked to confirm this connection is not a bot, so downloads are paused. They go on the next time you start one."
            }
        }
        active[id] = nil
        workers[id] = nil
        if manifest.missing.isEmpty || workers.isEmpty { save() }
        schedule()
    }
}
