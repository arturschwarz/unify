import Foundation

struct HTTPFailure: LocalizedError {
    let message: String
    let status: Int?
    init(_ message: String, status: Int? = nil) {
        self.message = message
        self.status = status
    }
    var errorDescription: String? { message }
}

/// Plain HTTP over a session that keeps no cookies of its own: each service sends exactly the
/// cookies and tokens it is given, nothing a previous answer left behind.
enum HTTP {
    static let session = makeSession(connectionsPerHost: 6)

    /// The same kind of session with more connections to one host, for many small reads that are
    /// all needed at once (the headers of a long song's fragments).
    static let wideSession = makeSession(connectionsPerHost: 16)

    private static func makeSession(connectionsPerHost: Int) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 60
        configuration.httpMaximumConnectionsPerHost = connectionsPerHost
        return URLSession(configuration: configuration, delegate: NoRedirects.shared, delegateQueue: nil)
    }

    /// Sends [request]; any status outside 200–299 throws with the status attached.
    static func data(_ request: URLRequest, _ operation: String) async throws -> (Data, HTTPURLResponse) {
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw HTTPFailure("\(operation): connection unavailable.")
        }
        guard let http = response as? HTTPURLResponse else { throw HTTPFailure("\(operation): no HTTP answer.") }
        guard (200..<300).contains(http.statusCode) else {
            throw HTTPFailure("\(operation): HTTP response \(http.statusCode).", status: http.statusCode)
        }
        return (data, http)
    }

    static func request(_ url: URL, method: String = "GET", headers: [String: String] = [:], body: Data? = nil) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = body == nil ? method : (method == "GET" ? "POST" : method)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.httpBody = body
        return request
    }
}

/// Credentials go where they were meant for: redirects are only followed to the same host, or from one
/// of YouTube's media servers to another, which hand a stream on among themselves.
final class NoRedirects: NSObject, URLSessionTaskDelegate {
    static let shared = NoRedirects()
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(Self.redirected(task.originalRequest, to: request))
    }

    /// The request to follow a redirect with, or nil to stop at it.
    static func redirected(_ original: URLRequest?, to proposed: URLRequest) -> URLRequest? {
        guard let original, let from = original.url, let to = proposed.url else { return nil }
        if from.host == to.host { return proposed }
        guard isMediaServer(from), isMediaServer(to) else { return nil }
        // The same request (range, identity and cookie) at the new address.
        var request = original
        request.url = to
        return request
    }

    private static func isMediaServer(_ url: URL) -> Bool {
        url.scheme == "https" && url.host?.hasSuffix(".googlevideo.com") == true
    }
}

extension URL {
    /// A URL from a string literal known to be valid.
    init(static string: StaticString) {
        self.init(string: "\(string)")!
    }

    func appendingQuery(_ items: [(String, String)]) -> URL {
        var components = URLComponents(url: self, resolvingAgainstBaseURL: false)!
        var query = components.queryItems ?? []
        for (name, value) in items {
            query.removeAll { $0.name == name }
            query.append(URLQueryItem(name: name, value: value))
        }
        components.queryItems = query
        // `+` is a space for most servers' form decoding: send it encoded.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url!
    }

    func queryValue(_ name: String) -> String? {
        URLComponents(url: self, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
    }
}
