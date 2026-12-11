import AVFoundation

/// The picture of a music video as a playlist of byte ranges, built from the file's own segment index.
/// Given the file itself, AVPlayer reads every fragment header (all of the file) before it shows a
/// frame, which takes seconds; given the playlist it reads what it plays and starts at once. AVPlayer
/// fetches the ranges itself, with the user agent of the client that obtained the address.
final class YouTubeVideoPlaylist: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    private static let scheme = "unify-ytv"
    /// Enough of the file's start to hold its `moov` and its whole `sidx`.
    private static let headBytes = 65_536

    private let videoID: String
    private let userAgent: String
    private let headers: [String: String]
    private let data: Data
    private let queue = DispatchQueue(label: appIdentifier + ".ytm-video")

    private init(videoID: String, userAgent: String, headers: [String: String], text: String) {
        self.videoID = videoID
        self.userAgent = userAgent
        self.headers = headers
        data = Data(text.utf8)
    }

    static func open(_ stream: YouTubeStream) async throws -> YouTubeVideoPlaylist {
        var request = URLRequest(url: stream.url)
        request.setValue(stream.userAgent, forHTTPHeaderField: "User-Agent")
        for (name, value) in stream.headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("bytes=0-\(headBytes - 1)", forHTTPHeaderField: "Range")
        request.timeoutInterval = 20
        let (head, _) = try await HTTP.data(request, "YouTube video")
        guard let index = FragmentedMP4.segmentIndex(head: head) else {
            throw YouTubeFailure(message: "The video has no segment index.")
        }
        return YouTubeVideoPlaylist(videoID: stream.videoID, userAgent: stream.userAgent, headers: stream.headers,
                                    text: text(address: stream.url, index: index))
    }

    static func text(address: URL, index: FragmentedMP4.SegmentIndex) -> String {
        let address = address.absoluteString
        let longest = Int((index.segments.map(\.duration).max() ?? 1).rounded(.up))
        var lines = [
            "#EXTM3U", "#EXT-X-VERSION:7", "#EXT-X-TARGETDURATION:\(longest)", "#EXT-X-PLAYLIST-TYPE:VOD",
            "#EXT-X-INDEPENDENT-SEGMENTS", "#EXT-X-MAP:URI=\"\(address)\",BYTERANGE=\"\(index.initLength)@0\"",
        ]
        for segment in index.segments {
            lines += ["#EXTINF:\(segment.duration),", "#EXT-X-BYTERANGE:\(segment.length)@\(segment.offset)", address]
        }
        return (lines + ["#EXT-X-ENDLIST", ""]).joined(separator: "\n")
    }

    /// An asset that reads this playlist; keep this object while the asset plays.
    func asset() -> AVURLAsset {
        var options: [String: Any] = [AVURLAssetHTTPUserAgentKey: userAgent]
        // For a picture opened with the account, AVPlayer has to send the same headers as Unify's own
        // requests. This option has no public name in AVFoundation, though it is widely used.
        if !headers.isEmpty { options["AVURLAssetHTTPHeaderFieldsKey"] = headers }
        let asset = AVURLAsset(url: URL(string: "\(Self.scheme)://\(videoID)/video.m3u8")!, options: options)
        asset.resourceLoader.setDelegate(self, queue: queue)
        return asset
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        guard request.request.url?.scheme == Self.scheme else { return false }
        request.contentInformationRequest?.contentType = "public.m3u-playlist"
        request.contentInformationRequest?.contentLength = Int64(data.count)
        request.contentInformationRequest?.isByteRangeAccessSupported = true
        if let wanted = request.dataRequest {
            let start = min(Int(wanted.currentOffset), data.count)
            let end = wanted.requestsAllDataToEndOfResource ? data.count : min(data.count, Int(wanted.requestedOffset) + wanted.requestedLength)
            wanted.respond(with: data.subdata(in: start..<max(start, end)))
        }
        request.finishLoading()
        return true
    }
}
