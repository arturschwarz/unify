import AppKit
import ImageIO
import UniformTypeIdentifiers
import XCTest

/// The cover art cache, with pictures made here and a stand-in for the network.
@MainActor
final class ArtworkStoreTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("unify-artwork-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// Serves pictures by address and counts what was asked for.
    private final class Server: @unchecked Sendable {
        private let lock = NSLock()
        private var pictures: [URL: Data]
        private(set) var requests: [URL] = []

        init(_ pictures: [URL: Data]) { self.pictures = pictures }

        func fetch(_ url: URL) -> Data? {
            lock.locked {
                requests.append(url)
                return pictures[url]
            }
        }
    }

    private func store(_ server: Server) -> ArtworkStore {
        ArtworkStore(folder: folder, fetch: { server.fetch($0) })
    }

    private func png(red: CGFloat, side: Int = 64) -> Data {
        let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: red, green: 0.2, blue: 0.4, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    private func blobCount() -> Int {
        (try? FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("blobs").path).count) ?? 0
    }

    func testOnePictureAtTwoAddressesIsKeptOnce() async throws {
        let picture = png(red: 0.9)
        let a = URL(string: "https://a.example/cover.jpg")!, b = URL(string: "https://b.example/same.jpg")!
        let server = Server([a: picture, b: picture])
        let store = store(server)
        let loadedA = await store.image(a), loadedB = await store.image(b)
        let first = try XCTUnwrap(loadedA), second = try XCTUnwrap(loadedB)
        XCTAssertTrue(first === second, "the same content is one decoded picture")
        XCTAssertEqual(blobCount(), 1, "and one file on disk")
        XCTAssertTrue(store.cached(a) === first, "drawn at once the next time")
        _ = await store.image(a)
        XCTAssertEqual(server.requests.count, 2, "a known picture is not asked for again")
    }

    func testPicturesSurviveARestartWithoutTheNetwork() async throws {
        let url = URL(string: "https://a.example/cover.jpg")!
        let online = await store(Server([url: png(red: 0.5)])).image(url)
        XCTAssertNotNil(online)
        let offline = Server([:])
        let image = await store(offline).image(url)
        XCTAssertNotNil(image, "read from disk")
        XCTAssertTrue(offline.requests.isEmpty, "without asking the network")
    }

    func testLargePicturesAreDecodedSmaller() async throws {
        let url = URL(string: "https://a.example/huge.png")!
        let loaded = await store(Server([url: png(red: 0.1, side: 2000)])).image(url)
        let image = try XCTUnwrap(loaded)
        XCTAssertEqual(Int(image.size.width), ArtworkStore.maxPixels)
    }

    func testAFourPictureCoverIsComposedOnceFromItsParts() async throws {
        let urls = (0..<4).map { URL(string: "https://a.example/\($0).jpg")! }
        let server = Server(Dictionary(uniqueKeysWithValues: urls.enumerated().map { ($1, png(red: CGFloat($0) / 4)) }))
        let store = store(server)
        XCTAssertNil(store.cachedComposite(urls))
        let composed = await store.composite(urls)
        let cover = try XCTUnwrap(composed)
        XCTAssertEqual(Int(cover.size.width), ArtworkStore.maxPixels)
        XCTAssertTrue(store.cachedComposite(urls) === cover, "kept for every view that shows it")
        let again = await store.composite(urls)
        XCTAssertTrue(again === cover)
        XCTAssertEqual(server.requests.count, 4, "each part read once")

        let offline = Server([:])
        let restarted = await self.store(offline).composite(urls)
        XCTAssertNotNil(restarted, "composed again from the parts on disk")
        XCTAssertTrue(offline.requests.isEmpty)
    }

    func testAMissingPartLeavesNoCover() async {
        let urls = (0..<4).map { URL(string: "https://a.example/\($0).jpg")! }
        let server = Server(Dictionary(uniqueKeysWithValues: urls.dropLast().map { ($0, png(red: 0.3)) }))
        let cover = await store(server).composite(urls)
        XCTAssertNil(cover)
    }

    func testTheLeastRecentlyUsedPicturesGoFirst() throws {
        let blobs = folder.appendingPathComponent("blobs", isDirectory: true)
        try FileManager.default.createDirectory(at: blobs, withIntermediateDirectories: true)
        for (index, name) in ["old", "middle", "new"].enumerated() {
            let file = blobs.appendingPathComponent(name)
            try Data(count: 100).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(index) * 1000)], ofItemAtPath: file.path)
        }
        ArtworkStore.prune(blobs, limit: 250, target: 150)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: blobs.path).sorted(), ["new"])
    }
}
