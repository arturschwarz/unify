import AVFoundation
import os
import UniformTypeIdentifiers

/// Feeds AVPlayer a YouTube Music audio stream. The address is resolved through the player endpoint,
/// then read in bounded ranges with the user agent of the client that obtained it, since the CDN
/// throttles or refuses open-ended requests. A refused address is resolved again through another
/// client (the Android app's YouTubeDataSource does the same for ExoPlayer). AVPlayer is given the
/// audio as an ordinary MP4 built from the fragments' headers (`FragmentedMP4.Remux`): given the
/// fragmented file it reads all of it before it plays, which for an hour-long song is a minute. A
/// file laid out otherwise is passed through with its header's durations corrected.
final class YouTubeResourceLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    static let scheme = "unify-ytm"
    /// The CDN serves ranges of about a megabyte at full speed and slows down larger ones.
    static let rangeBytes: Int64 = 900_000
    static let quickRangeBytes: Int64 = 300_000
    static let quickConnections = 6
    /// Enough of the file's start to hold its `moov` and its `sidx` (a fragment for every ten seconds).
    static let headBytes: Int64 = 65_536
    /// The bytes read at the start of the first fragment for its `moof`, and how many fragments'
    /// headers are asked for in one request (the CDN refuses more than 32 ranges with a 416).
    static let fragmentHeadBytes: Int64 = 8_192
    static let rangesPerRequest = 32
    private static let refused: Set<Int> = [401, 403, 404, 410]
    private static let log = Logger(subsystem: appIdentifier, category: "playback")

    let videoID: String
    let queue = DispatchQueue(label: appIdentifier + ".ytm-loader")
    private let lock = NSLock()
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var stream: YouTubeStream?
    private var total: Int64 = 0
    private var resolving: Task<Resolved, Error>?
    private var excluded = Set<String>()
    private var fetched: Int64 = 0
    private var asked: [(offset: Int64, length: Int64?)] = []

    /// The bytes read from the CDN so far, and the ranges AVPlayer asked for (nil: to the end).
    var traffic: (bytes: Int64, requests: [(offset: Int64, length: Int64?)]) { lock.locked { (bytes: fetched, requests: asked) } }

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
            let resolved = try await resolved()
            let remux = resolved.remux
            // What AVPlayer reads: the ordinary file, or the original one.
            let length = remux?.length ?? resolved.total
            if let information = request.contentInformationRequest {
                information.contentType = UTType.mpeg4Audio.identifier
                information.contentLength = length
                information.isByteRangeAccessSupported = true
            }
            if let data = request.dataRequest {
                lock.locked { asked.append((data.requestedOffset, data.requestsAllDataToEndOfResource ? nil : Int64(data.requestedLength))) }
                var offset = data.currentOffset
                let end = data.requestsAllDataToEndOfResource ? length : min(length, data.requestedOffset + Int64(data.requestedLength))
                // The address another client gave, once the first one was refused.
                var current = lock.locked { stream } ?? resolved.stream
                var attempts = 0
                while offset < end {
                    try Task.checkCancellation()
                    if let remux, offset < Int64(remux.header.count) {
                        let upTo = min(end, Int64(remux.header.count))
                        data.respond(with: remux.header.subdata(in: Int(offset)..<Int(upTo)))
                        offset = upTo
                        continue
                    }
                    // The original bytes this part of the file holds.
                    let from = remux?.original(offset) ?? offset
                    let last = min(from + Self.rangeBytes, remux?.original(end) ?? end) - 1
                    do {
                        // Handed on as it arrives: a slow server does not hold back what came already.
                        let count = try await fetch(current, from: from, through: last) { piece, at in
                            data.respond(with: remux == nil ? FragmentedMP4.apply(resolved.patches, to: piece, at: at) : piece)
                            offset += Int64(piece.count)
                        }
                        if count == 0 { break }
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
        let resolved = try await resolved()
        let (stream, total, patches) = (lock.locked { self.stream } ?? resolved.stream, resolved.total, resolved.patches)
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

    /// The same file sooner, for when nothing plays before all of it is here: some of YouTube's servers send
    /// each connection little more than a song needs to play. When the first piece takes longer than [patience],
    /// several read side by side; otherwise one does, which is as fast and asks YouTube for less. What they are
    /// refused is left to `download`.
    func downloadQuickly(to file: URL, patience: TimeInterval = 1.5) async throws {
        let resolved = try await resolved()
        let stream = lock.locked { self.stream } ?? resolved.stream
        do {
            FileManager.default.createFile(atPath: file.path, contents: nil)
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            try await withThrowingTaskGroup(of: (Int64, Data).self) { group in
                var starts = stride(from: Int64(0), to: resolved.total, by: Int(Self.quickRangeBytes)).makeIterator()
                func readNext() {
                    guard let start = starts.next() else { return }
                    let end = min(start + Self.quickRangeBytes, resolved.total)
                    group.addTask {
                        var data = Data()
                        while start + Int64(data.count) < end {
                            try Task.checkCancellation()
                            let more = try await self.fetch(stream, from: start + Int64(data.count), through: end - 1)
                            if more.isEmpty { throw YouTubeFailure(message: "The audio ended early.") }
                            data += more
                        }
                        return (start, data)
                    }
                }
                let began = Date()
                var isFirst = true
                readNext()
                while let (start, data) = try await group.next() {
                    try handle.seek(toOffset: UInt64(start))
                    try handle.write(contentsOf: FragmentedMP4.apply(resolved.patches, to: data, at: start))
                    if isFirst, Date().timeIntervalSince(began) > patience {
                        for _ in 1..<Self.quickConnections { readNext() }
                    }
                    isFirst = false
                    readNext()
                }
            }
        } catch let failure as HTTPFailure where failure.status.map(Self.refused.contains) == true {
            Self.log.notice("audio server answered \(failure.status ?? 0) to ranges side by side")
            try await download(to: file)
        }
    }

    private struct Resolved {
        let stream: YouTubeStream
        /// The original file's length.
        let total: Int64
        /// The corrections to the original file's header, when it is passed through or downloaded.
        let patches: [FragmentedMP4.Patch]
        /// The ordinary file AVPlayer is given instead, when the fragments allow it.
        let remux: FragmentedMP4.Remux?
    }

    /// The stream, its length, the corrections to its header and the ordinary file made of it,
    /// worked out once per item however many requests AVPlayer starts meanwhile.
    private func resolved() async throws -> Resolved {
        let task = lock.locked { () -> Task<Resolved, Error> in
            if let resolving { return resolving }
            let task = Task { try await self.resolve() }
            resolving = task
            return task
        }
        do {
            return try await task.value
        } catch {
            // A failure is not kept: the next request tries again.
            lock.locked { if resolving == task { resolving = nil } }
            throw error
        }
    }

    private func resolve() async throws -> Resolved {
        let began = Date()
        let stream = try await YouTubeMusic.shared.stream(videoID)
        let resolvedAt = Date()
        // Without the head the song still plays, only with the header's durations uncorrected.
        let head = try? await readHead(stream)
        let headAt = Date()
        let total = stream.contentLength > 0 ? stream.contentLength : try head?.total ?? unknownLength()
        let patches = head.map { FragmentedMP4.durationPatches(head: $0.data) } ?? []
        var remux: FragmentedMP4.Remux?
        if let head {
            remux = await makeRemux(stream, head: head.data, total: total)
            if remux == nil { Self.log.notice("audio of \(self.videoID, privacy: .public) is passed through as fragments") }
        }
        let seconds = { (from: Date, to: Date) in String(format: "%.2f", to.timeIntervalSince(from)) }
        Self.log.info("audio of \(self.videoID, privacy: .public): address \(seconds(began, resolvedAt), privacy: .public) s, head \(seconds(resolvedAt, headAt), privacy: .public) s, fragment headers \(seconds(headAt, Date()), privacy: .public) s")
        lock.locked {
            self.stream = stream
            self.total = total
        }
        return Resolved(stream: stream, total: total, patches: patches, remux: remux)
    }

    /// The ordinary file, from the `moof` at the start of every fragment the `sidx` lists. Nil when
    /// the file is laid out otherwise or a fragment's header cannot be read.
    private func makeRemux(_ stream: YouTubeStream, head: Data, total: Int64) async -> FragmentedMP4.Remux? {
        guard let index = FragmentedMP4.segmentIndex(head: head), let first = index.segments.first,
              let defaults = FragmentedMP4.trackDefaults(head: head) else { return nil }
        do {
            let heads = try await fragmentHeads(stream, index.segments, head: head)
            var runs = [FragmentedMP4.Run]()
            for segment in index.segments {
                guard var moof = heads[segment.offset], moof.count >= 8 else { return nil }
                // A `moof` larger than the bytes read: the rest of it too.
                let size = Self.boxSize(moof)
                if size > Int64(moof.count), size <= segment.length {
                    moof += try await fetch(stream, from: segment.offset + Int64(moof.count), through: segment.offset + size - 1)
                }
                guard let found = FragmentedMP4.runs(moof: moof, at: segment.offset, defaults: defaults) else { return nil }
                runs += found
            }
            return FragmentedMP4.remux(head: head, runs: runs, start: first.offset, total: total)
        } catch {
            Self.log.notice("fragment headers of \(self.videoID, privacy: .public) could not be read: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// The start of every fragment, long enough for its `moof`. The first one is in the file's head
    /// already (else read on its own); its `moof` gives the size to read of the others, which come
    /// many ranges to a request, all requests at once.
    private func fragmentHeads(_ stream: YouTubeStream, _ segments: [FragmentedMP4.Segment], head: Data) async throws -> [Int64: Data] {
        guard let first = segments.first else { return [:] }
        let opening = first.offset + 8 <= Int64(head.count) && first.offset + Self.boxSize(head.subdata(in: Int(first.offset)..<Int(first.offset) + 4)) <= Int64(head.count)
            ? head.subdata(in: Int(first.offset)..<head.count)
            : try await fetch(stream, from: first.offset, through: first.offset + min(Self.fragmentHeadBytes, first.length) - 1)
        var heads = [first.offset: opening]
        // Fragments of about the same length have `moof`s of about the same size (four bytes a
        // sample); a larger one is completed on its own afterwards.
        let wanted = max(Self.boxSize(opening), 64) + 256
        let rest = Array(segments.dropFirst())
        let batches = stride(from: 0, to: rest.count, by: Self.rangesPerRequest).map {
            rest[$0..<min($0 + Self.rangesPerRequest, rest.count)].map { (start: $0.offset, end: $0.offset + min(wanted, $0.length) - 1) }
        }
        try await withThrowingTaskGroup(of: [(start: Int64, data: Data)].self) { group in
            for batch in batches {
                group.addTask { try await self.fetchRanges(stream, batch) }
            }
            for try await parts in group {
                for part in parts { heads[part.start] = part.data }
            }
        }
        return heads
    }

    /// Several ranges of the file in one request. The CDN answers with a multipart body; anything
    /// else (a whole file) is refused before its body is read.
    private func fetchRanges(_ stream: YouTubeStream, _ ranges: [(start: Int64, end: Int64)]) async throws -> [(start: Int64, data: Data)] {
        var request = mediaRequest(stream)
        request.setValue("bytes=" + ranges.map { "\($0.start)-\($0.end)" }.joined(separator: ","), forHTTPHeaderField: "Range")
        request.timeoutInterval = 20
        let (bytes, response) = try await HTTP.wideSession.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 206 else {
            bytes.task.cancel()
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw YouTubeFailure(message: "The audio server answered \(status) to \(ranges.count) ranges at once.")
        }
        var body = Data()
        body.reserveCapacity(ranges.reduce(0) { $0 + Int($1.end - $1.start + 1) } + ranges.count * 120)
        for try await byte in bytes { body.append(byte) }
        lock.locked { fetched += Int64(body.count) }
        let type = http.value(forHTTPHeaderField: "Content-Type") ?? ""
        if let boundary = ByteRanges.boundary(contentType: type) {
            guard let parts = ByteRanges.parts(body, boundary: boundary) else {
                throw YouTubeFailure(message: "The audio server's ranges could not be read.")
            }
            return parts
        }
        // One range asked for, or the server joined them: a single part.
        guard let range = http.value(forHTTPHeaderField: "Content-Range").flatMap(ByteRanges.start(contentRange:)) else {
            throw YouTubeFailure(message: "The audio server's ranges could not be read.")
        }
        return [(range, body)]
    }

    /// The size an MP4 box gives in its first four bytes.
    private static func boxSize(_ data: Data) -> Int64 {
        data.prefix(4).reduce(Int64(0)) { $0 << 8 | Int64($1) }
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
        lock.locked { fetched += Int64(data.count) }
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

    /// The bytes handed on in pieces of this size as a range arrives.
    static let pieceBytes = 65_536

    /// Reads [start] through [last], handing each piece to [deliver] with its offset as it arrives.
    /// Returns how many bytes came; a refusal throws with its status, as `HTTP.data` does.
    private func fetch(_ stream: YouTubeStream, from start: Int64, through last: Int64,
                       delivering deliver: (Data, Int64) -> Void) async throws -> Int64 {
        var request = mediaRequest(stream)
        request.setValue("bytes=\(start)-\(last)", forHTTPHeaderField: "Range")
        request.timeoutInterval = 20
        var count: Int64 = 0
        do {
            let (bytes, response) = try await HTTP.session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { throw HTTPFailure("YouTube audio: no HTTP answer.") }
            // A whole file where a range was asked for is not what this part of the file holds.
            guard (200..<300).contains(http.statusCode), http.statusCode == 206 || start == 0 else {
                bytes.task.cancel()
                throw HTTPFailure("YouTube audio: HTTP response \(http.statusCode).", status: http.statusCode)
            }
            var piece = Data()
            piece.reserveCapacity(Self.pieceBytes)
            for try await byte in bytes {
                piece.append(byte)
                if piece.count >= Self.pieceBytes {
                    deliver(piece, start + count)
                    count += Int64(piece.count)
                    lock.locked { fetched += Int64(piece.count) }
                    piece.removeAll(keepingCapacity: true)
                }
            }
            if !piece.isEmpty {
                deliver(piece, start + count)
                count += Int64(piece.count)
                lock.locked { fetched += Int64(piece.count) }
            }
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError {
            throw HTTPFailure("YouTube audio: connection unavailable (\(error.code.rawValue)).")
        }
        return count
    }

    private func fetch(_ stream: YouTubeStream, from start: Int64, through last: Int64) async throws -> Data {
        var request = mediaRequest(stream)
        request.setValue("bytes=\(start)-\(last)", forHTTPHeaderField: "Range")
        request.timeoutInterval = 20
        let (data, _) = try await HTTP.data(request, "YouTube audio")
        lock.locked { fetched += Int64(data.count) }
        return data
    }
}

/// The parts of an HTTP answer to a request for several byte ranges (`multipart/byteranges`).
enum ByteRanges {
    static func boundary(contentType: String) -> String? {
        guard contentType.lowercased().hasPrefix("multipart/byteranges"),
              let range = contentType.range(of: "boundary=", options: .caseInsensitive) else { return nil }
        let value = contentType[range.upperBound...].split(separator: ";").first.map(String.init) ?? ""
        let boundary = value.trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
        return boundary.isEmpty ? nil : boundary
    }

    /// The first byte a `Content-Range` header names.
    static func start(contentRange: String) -> Int64? {
        let value = contentRange.lowercased().replacingOccurrences(of: "bytes", with: "").trimmingCharacters(in: .whitespaces)
        return value.split(separator: "-").first.flatMap { Int64($0) }
    }

    /// Each part's first byte in the file and its bytes, read by the lengths its `Content-Range`
    /// gives rather than by searching for the boundary in binary data. Nil for a malformed body.
    static func parts(_ body: Data, boundary: String) -> [(start: Int64, data: Data)]? {
        let delimiter = Data("--\(boundary)".utf8)
        let headerEnd = Data("\r\n\r\n".utf8)
        var parts = [(start: Int64, data: Data)]()
        var position = body.startIndex
        while let found = body.range(of: delimiter, in: position..<body.endIndex) {
            position = found.upperBound
            // The closing delimiter ends with two dashes.
            if body[position...].starts(with: Data("--".utf8)) { return parts }
            guard let headersEnd = body.range(of: headerEnd, in: position..<body.endIndex) else { return nil }
            let headers = String(decoding: body[position..<headersEnd.lowerBound], as: UTF8.self)
            guard let line = headers.components(separatedBy: "\r\n").first(where: { $0.lowercased().hasPrefix("content-range:") }) else { return nil }
            let value = line.dropFirst("content-range:".count).trimmingCharacters(in: .whitespaces)
            let numbers = value.lowercased().replacingOccurrences(of: "bytes", with: "")
                .split(whereSeparator: { $0 == "-" || $0 == "/" }).map { $0.trimmingCharacters(in: .whitespaces) }
            guard numbers.count >= 2, let start = Int64(numbers[0]), let end = Int64(numbers[1]), end >= start else { return nil }
            let length = Int(end - start + 1)
            guard body.distance(from: headersEnd.upperBound, to: body.endIndex) >= length else { return nil }
            let dataEnd = body.index(headersEnd.upperBound, offsetBy: length)
            parts.append((start, body.subdata(in: headersEnd.upperBound..<dataEnd)))
            position = dataEnd
        }
        return parts.isEmpty ? nil : parts
    }
}

extension NSLock {
    func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
