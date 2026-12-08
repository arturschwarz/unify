import XCTest

/// The header corrections, checked with hand-built MP4 headers (doubles). Nothing here talks to the services.
final class FragmentedMP4Tests: XCTestCase {
    private func box(_ type: String, _ body: [UInt8]) -> [UInt8] {
        let size = UInt32(8 + body.count)
        return withUnsafeBytes(of: size.bigEndian, Array.init) + Array(type.utf8) + body
    }

    private func be32(_ value: UInt32) -> [UInt8] { withUnsafeBytes(of: value.bigEndian, Array.init) }

    /// Version 0 `mvhd`/`mdhd` body: version and flags, creation, modification, timescale, duration, rest.
    private func header(_ type: String, timescale: UInt32, duration: UInt32, rest: Int) -> [UInt8] {
        box(type, [0, 0, 0, 0] + be32(0) + be32(0) + be32(timescale) + be32(duration) + [UInt8](repeating: 0, count: rest))
    }

    /// A file start like YouTube's: `ftyp`, then a `moov` whose track has no samples of its own.
    private func youtubeHead(fragmented: Bool = true, sttsEntries: UInt32 = 0) -> [UInt8] {
        let stts = box("stts", [0, 0, 0, 0] + be32(sttsEntries) + (sttsEntries > 0 ? be32(1) + be32(1024) : []))
        let mdia = box("mdia", header("mdhd", timescale: 44_100, duration: 11_600_652, rest: 4)
            + box("minf", box("stbl", stts)))
        let trak = box("trak", box("tkhd", [UInt8](repeating: 0, count: 84)) + mdia)
        let mvex = fragmented ? box("mvex", box("trex", [UInt8](repeating: 0, count: 24))) : []
        let moov = box("moov", header("mvhd", timescale: 44_100, duration: 11_600_652, rest: 80) + mvex + trak)
        return box("ftyp", Array("dash".utf8) + be32(0)) + moov + box("sidx", [UInt8](repeating: 0, count: 24))
    }

    private func durations(_ bytes: [UInt8]) -> [UInt32] {
        ["mvhd", "mdhd"].map { type in
            let at = bytes.indices.first { bytes[$0..<min($0 + 4, bytes.count)].elementsEqual(type.utf8) }!
            return bytes[at + 4 + 16..<at + 4 + 20].reduce(0) { $0 << 8 | UInt32($1) }
        }
    }

    func testFragmentedHeaderDurationsAreCleared() {
        let head = youtubeHead()
        let patches = FragmentedMP4.durationPatches(head: Data(head))
        XCTAssertEqual(patches.count, 2, "the movie and the media duration")
        let patched = [UInt8](FragmentedMP4.apply(patches, to: Data(head), at: 0))
        XCTAssertEqual(durations(head), [11_600_652, 11_600_652])
        XCTAssertEqual(durations(patched), [0, 0])
        XCTAssertEqual(patched.count, head.count)
    }

    func testPatchesApplyAcrossChunkBoundaries() {
        let head = youtubeHead()
        let patches = FragmentedMP4.durationPatches(head: Data(head))
        let whole = [UInt8](FragmentedMP4.apply(patches, to: Data(head), at: 0))
        // Split right through the first duration field, as a range request might.
        let split = Int(patches[0].offset) + 2
        let first = FragmentedMP4.apply(patches, to: Data(head[..<split]), at: 0)
        let second = FragmentedMP4.apply(patches, to: Data(head[split...]), at: Int64(split))
        XCTAssertEqual([UInt8](first + second), whole)
        // A chunk after the header is passed through untouched.
        let later = Data([1, 2, 3])
        XCTAssertEqual(FragmentedMP4.apply(patches, to: later, at: Int64(head.count)), later)
    }

    func testOrdinaryFilesAreLeftAlone() {
        XCTAssertEqual(FragmentedMP4.durationPatches(head: Data(youtubeHead(fragmented: false))), [],
                       "without mvex the durations describe the samples in moov")
        XCTAssertEqual(FragmentedMP4.durationPatches(head: Data(youtubeHead(sttsEntries: 1))), [],
                       "a moov with samples of its own keeps its durations")
        XCTAssertEqual(FragmentedMP4.durationPatches(head: Data(youtubeHead().prefix(300))), [],
                       "a head that cuts moov short is not patched")
    }
}
