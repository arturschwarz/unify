import AVFoundation
import os
import UniformTypeIdentifiers

/// Feeds AVPlayer a YouTube Music audio stream. The address is resolved through the player endpoint,
/// then read in bounded ranges with the user agent of the client that obtained it, since the CDN
/// throttles or refuses open-ended requests. A refused address is resolved again through another
/// client (the Android app's YouTubeDataSource does the same for ExoPlayer). The header's durations are
/// corrected on the way through (see `FragmentedMP4`).
final class YouTubeResourceLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    static let scheme = "unify-ytm"
    /// The CDN serves ranges of about a megabyte at full speed and slows down larger ones.
    static let rangeBytes: Int64 = 900_000
    /// Enough of the file's start to hold its whole `moov`.
    static let headBytes: Int64 = 16_384
    private static let refused: Set<Int> = [401, 403, 404, 410]
    private static let log = Logger(subsystem: appIdentifier, category: "playback")

    let videoID: String
    let queue = DispatchQueue(label: appIdentifier + ".ytm-loader")
    private let lock = NSLock()
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var stream: YouTubeStream?
    private var total: Int64 = 0
    private var patches: [FragmentedMP4.Patch] = []
    private var excluded = Set<String>()

    init(videoID: String) {
        self.videoID = videoID
    }

    static func asset(videoID: String) -> (AVURLAsset, YouTubeResourceLoader) {
        let loader = YouTubeResourceLoader(videoID: videoID)
        let asset = AVURLAsset(url: URL(string: "\(scheme)://\(videoID)/audio.m4a")!)
        asset.resourceLoader.setDelegate(loader, queue: loader.queue)
        return (asset, loader)
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        let key = ObjectIdentifier(loadingRequest)
        let task = Task { [weak self] in
            await self?.serve(loadingRequest)
            self?.finished(key)
        }
        lock.locked { tasks[key] = task }
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        lock.locked { tasks.removeValue(forKey: ObjectIdentifier(loadingRequest)) }?.cancel()
    }

    func cancelAll() {
        let running = lock.locked { () -> [Task<Void, Never>] in
            defer { tasks.removeAll() }
            return Array(tasks.values)
        }
        running.forEach { $0.cancel() }
    }

    private func finished(_ key: ObjectIdentifier) {
        lock.locked { _ = tasks.removeValue(forKey: key) }
    }

    private func serve(_ request: AVAssetResourceLoadingRequest) async {
        do {
            let (stream, total, patches) = try await resolved()
            if let information = request.contentInformationRequest {
                information.contentType = UTType.mpeg4Audio.identifier
                information.contentLength = total
                information.isByteRangeAccessSupported = true
            }
            if let data = request.dataRequest {
                var offset = data.currentOffset
                let end = data.requestsAllDataToEndOfResource ? total : min(total, data.requestedOffset + Int64(data.requestedLength))
                var current = stream
                var attempts = 0
                while offset < end {
                    try Task.checkCancellation()
                    let last = min(offset + Self.rangeBytes, end) - 1
                    do {
                        let chunk = try await fetch(current, from: offset, through: last)
                        if chunk.isEmpty { break }
                        data.respond(with: FragmentedMP4.apply(patches, to: chunk, at: offset))
                        offset += Int64(chunk.count)
                    } catch let failure as HTTPFailure where failure.status.map(Self.refused.contains) == true {
                        Self.log.notice("audio server answered \(failure.status ?? 0) to \(current.client, privacy: .public) at byte \(offset)")
                        attempts += 1
                        if attempts >= 3 { throw failure }
                        current = try await replace(current)
                    }
                }
            }
            request.finishLoading()
        } catch is CancellationError {
            // AVPlayer cancelled the request or the item was replaced.
        } catch {
            Self.log.notice("audio could not be read: \(error.localizedDescription, privacy: .public)")
            request.finishLoading(with: error)
        }
    }

    /// Reads the whole audio file into [file], in the same bounded ranges and with the same fallback
    /// to another client as playback, header corrections included. [progress] gets the share done.
    func download(to file: URL, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        let (stream, total, patches) = try await resolved()
        FileManager.default.createFile(atPath: file.path, contents: nil)
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        var offset: Int64 = 0
        var current = stream
        var attempts = 0
        while offset < total {
            try Task.checkCancellation()
            let last = min(offset + Self.rangeBytes, total) - 1
            do {
                let chunk = try await fetch(current, from: offset, through: last)
                if chunk.isEmpty { throw YouTubeFailure(message: "The audio ended early.") }
                try handle.write(contentsOf: FragmentedMP4.apply(patches, to: chunk, at: offset))
                offset += Int64(chunk.count)
                progress(Double(offset) / Double(total))
            } catch let failure as HTTPFailure where failure.status.map(Self.refused.contains) == true {
                attempts += 1
                if attempts >= 3 { throw failure }
                current = try await replace(current)
            }
        }
    }

    /// The stream, its total length and the corrections to its header, resolved once per item.
    private func resolved() async throws -> (YouTubeStream, Int64, [FragmentedMP4.Patch]) {
        if let known = lock.locked({ self.stream.map { ($0, self.total, self.patches) } }) { return known }
        let stream = try await YouTubeMusic.shared.stream(videoID)
        // Without the head the song still plays, only with the header's durations uncorrected.
        let head = try? await readHead(stream)
        let total = stream.contentLength > 0 ? stream.contentLength : try head?.total ?? unknownLength()
        let patches = head.map { FragmentedMP4.durationPatches(head: $0.data) } ?? []
        lock.locked {
            self.stream = stream
            self.total = total
            self.patches = patches
        }
        return (stream, total, patches)
    }

    /// The CDN refused [refused]: another client's address for the same format length, once per client.
    private func replace(_ refused: YouTubeStream) async throws -> YouTubeStream {
        let skip = lock.locked { () -> Set<String> in
            excluded.insert(refused.client)
            return excluded
        }
        await YouTubeMusic.shared.forgetStream(videoID)
        // An anonymous address refused while signed in: ask again with the account.
        if refused.headers["Cookie"] == nil { await YouTubeMusic.shared.askWithAccount(videoID) }
        await YouTubeMusic.shared.renewIdentity()
        let next = try await YouTubeMusic.shared.stream(videoID, excluding: skip)
        let length = next.contentLength > 0 ? next.contentLength : try await readHead(next).total ?? unknownLength()
        guard length == lock.locked({ total }) else {
            throw YouTubeFailure(message: "The replacement stream is a different file.")
        }
        lock.locked { stream = next }
        return next
    }

    /// The first bytes of the file, and its total length when the server states it.
    private func readHead(_ stream: YouTubeStream) async throws -> (data: Data, total: Int64?) {
        var request = mediaRequest(stream)
        request.setValue("bytes=0-\(Self.headBytes - 1)", forHTTPHeaderField: "Range")
        request.timeoutInterval = 20
        let (data, response) = try await HTTP.data(request, "YouTube audio")
        let total = response.value(forHTTPHeaderField: "Content-Range")?
            .split(separator: "/").last.flatMap { Int64($0) }.flatMap { $0 > 0 ? $0 : nil }
        return (data, total)
    }

    private func mediaRequest(_ stream: YouTubeStream) -> URLRequest {
        var request = URLRequest(url: stream.url)
        request.setValue(stream.userAgent, forHTTPHeaderField: "User-Agent")
        for (name, value) in stream.headers { request.setValue(value, forHTTPHeaderField: name) }
        return request
    }

    private func unknownLength() throws -> Int64 {
        throw YouTubeFailure(message: "The audio length is unknown.")
    }

    private func fetch(_ stream: YouTubeStream, from start: Int64, through last: Int64) async throws -> Data {
        var request = mediaRequest(stream)
        request.setValue("bytes=\(start)-\(last)", forHTTPHeaderField: "Range")
        request.timeoutInterval = 20
        let (data, _) = try await HTTP.data(request, "YouTube audio")
        return data
    }
}

extension NSLock {
    func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
