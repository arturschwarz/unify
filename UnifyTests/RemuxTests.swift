import AVFoundation
import XCTest

/// The ordinary MP4 built from YouTube's fragments, checked with AVFoundation's own reader, and the
/// parts of an answer to a request for several ranges. No network: the fragments are made here
/// behind the header of a real YouTube Music file.
final class RemuxTests: XCTestCase {
    /// `ftyp` and `moov` of a YouTube Music audio file (AAC, 44.1 kHz, fragmented, `trex` without defaults).
    private let youTubeHead = Data(hex: """
        0000001866747970646173680000000069736f366d703431000002846d6f6f760000006c6d76686400000000e10e2020e10e20200000ac44
        0a380edf00010000010000000000000000000000000100000000000000000000000000000001000000000000000000000000000040000000
        00000000000000000000000000000000000000000000000000000002000000286d7665780000002074726578000000000000000100000001
        000000000000000000000000000001e87472616b0000005c746b686400000003e10e2020e10e202000000001000000000a380edf00000000
        0000000000000000010000000001000000000000000000000000000000010000000000000000000000000000400000000000000000000000
        00000024656474730000001c656c737400000000000000010a380edf0000064000010000000001606d646961000000206d64686400000000
        e10e2020e10e20200000ac440a380edf55c400000000004768646c720000000000000000736f756e00000000000000000000000049534f20
        4d656469612066696c652070726f647563656420627920476f6f676c6520496e632e00000000f16d696e660000002464696e660000001c64
        72656600000000000000010000000c75726c2000000001000000b57374626c00000069737473640000000000000001000000596d70346100
        0000000000000100000000000000000002001000000000ac4400000000003565736473000000000327000100041f40150000000000000000
        0000000510121000000000000000000000000000000601020000001073747473000000000000000000000010737473630000000000000000
        000000107374636f0000000000000000000000147374737a00000000000000000000000000000010736d68640000000000000000
        """.filter(\.isHexDigit))!

    func testRemuxedFragmentsReadAsAnOrdinaryFileWithEverySampleInPlace() async throws {
        let samples: [[Data]] = [[1, 2, 3], [4, 5]].map { fragment in
            fragment.map { number in Data((0..<(90 + number * 13)).map { UInt8(truncatingIfNeeded: $0 * number + number) }) }
        }
        var file = youTubeHead
        var offsets = [Int64]()
        for (index, fragment) in samples.enumerated() {
            offsets.append(Int64(file.count))
            file += fragmentBytes(sequence: index + 1, decodeTime: UInt32(index * 3 * 1024), samples: fragment)
        }
        let defaults = try XCTUnwrap(FragmentedMP4.trackDefaults(head: youTubeHead))
        var runs = [FragmentedMP4.Run]()
        for (index, offset) in offsets.enumerated() {
            let fragment = file.subdata(in: Int(offset)..<(index + 1 < offsets.count ? Int(offsets[index + 1]) : file.count))
            let found = try XCTUnwrap(FragmentedMP4.runs(moof: fragment, at: offset, defaults: defaults))
            XCTAssertEqual(found.map(\.sizes), [samples[index].map { UInt32($0.count) }])
            XCTAssertEqual(found.first?.durations, Array(repeating: 1024, count: samples[index].count), "the duration the fragment gives")
            runs += found
        }
        let remux = try XCTUnwrap(FragmentedMP4.remux(head: youTubeHead, runs: runs, start: offsets[0], total: Int64(file.count)))
        let ordinary = remux.header + file.subdata(in: Int(offsets[0])..<file.count)
        XCTAssertEqual(Int64(ordinary.count), remux.length)
        XCTAssertEqual(remux.original(Int64(remux.header.count)), offsets[0])

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("remux-\(UUID().uuidString).m4a")
        try ordinary.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        let track = try XCTUnwrap(tracks.first, "AVFoundation finds the audio track")
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var read = [Data]()
        while let buffer = output.copyNextSampleBuffer() {
            // Buffers that only mark trimming (the edit list's encoder delay) carry no data.
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            var data = Data(count: CMBlockBufferGetDataLength(block))
            data.withUnsafeMutableBytes { _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }
            // A buffer may carry several samples: split by their sizes.
            var start = 0
            for index in 0..<CMSampleBufferGetNumSamples(buffer) {
                let size = CMSampleBufferGetSampleSize(buffer, at: index)
                read.append(data.subdata(in: start..<start + size))
                start += size
            }
        }
        XCTAssertEqual(reader.status, .completed)
        // The header's edit list skips YouTube's encoder delay (1600 of 44100 per second): the frames
        // that start before it are left out, every later one comes whole and in order.
        let all = samples.flatMap { $0 }
        let afterDelay = all.indices.filter { $0 * 1024 >= 1600 }.map { all[$0] }
        XCTAssertEqual(read, afterDelay, "every sample from where the new header says it is")
    }

    func testAFragmentWithCompositionOffsetsIsLeftAlone() {
        // trun flags: data offset, sample size and composition offset; an offset of 5 after the size.
        let moof = moofWithTrun(flags: 0x0000_0A01, count: 1, entries: [3, 5])
        XCTAssertNil(FragmentedMP4.runs(moof: moof, at: 0, defaults: (1024, 0)))
    }

    func testPartsOfSeveralRangesAreReadByTheirLengths() throws {
        let boundary = "GoogXYZ"
        // The second part's bytes hold the boundary itself: lengths, not searching, end each part.
        let first = Data([0, 1, 2, 3])
        let second = Data("--GoogXYZ\r\n".utf8) + Data([255, 254])
        var body = Data()
        body += Data("--\(boundary)\r\nContent-Type: audio/mp4\r\nContent-Range: bytes 100-103/5000\r\n\r\n".utf8) + first
        body += Data("\r\n--\(boundary)\r\nContent-Type: audio/mp4\r\nContent-Range: bytes 2000-\(2000 + second.count - 1)/5000\r\n\r\n".utf8) + second
        body += Data("\r\n--\(boundary)--\r\n".utf8)
        XCTAssertEqual(ByteRanges.boundary(contentType: "multipart/byteranges; boundary=\(boundary)"), boundary)
        XCTAssertEqual(ByteRanges.boundary(contentType: "multipart/byteranges; boundary=\"\(boundary)\""), boundary)
        XCTAssertNil(ByteRanges.boundary(contentType: "audio/mp4"))
        let parts = try XCTUnwrap(ByteRanges.parts(body, boundary: boundary))
        XCTAssertEqual(parts.map(\.start), [100, 2000])
        XCTAssertEqual(parts.map(\.data), [first, second])
        XCTAssertNil(ByteRanges.parts(Data("--\(boundary)\r\nContent-Range: bytes 0-99/5000\r\n\r\nshort".utf8), boundary: boundary),
                     "a part shorter than its range is not taken")
        XCTAssertEqual(ByteRanges.start(contentRange: "bytes 7-9/100"), 7)
    }

    // MARK: Fragments as YouTube writes them

    /// A `moof` and its `mdat`, laid out like YouTube's: `tfhd` with a default duration of 1024 and
    /// the base at the `moof`, `trun` with a data offset and each sample's size.
    private func fragmentBytes(sequence: Int, decodeTime: UInt32, samples: [Data]) -> Data {
        let sizes = samples.map { UInt32($0.count) }
        let moof = moof(sequence: sequence, decodeTime: decodeTime, sizes: sizes)
        return moof + box("mdat", samples.reduce(Data(), +))
    }

    private func moof(sequence: Int, decodeTime: UInt32, sizes: [UInt32]) -> Data {
        // The data offset counts from the `moof`'s start to the samples, past the `mdat` header.
        let trunBody = { (offset: UInt32) in be(0x0000_0201) + be(UInt32(sizes.count)) + be(offset) + sizes.reduce(Data()) { $0 + be($1) } }
        let parts = { (offset: UInt32) -> Data in
            let tfhd = box("tfhd", be(0x0002_002A) + be(1) + be(1) + be(1024) + be(0))
            let tfdt = box("tfdt", be(0) + be(decodeTime))
            let traf = box("traf", tfhd + tfdt + box("trun", trunBody(offset)))
            return box("moof", box("mfhd", be(0) + be(UInt32(sequence))) + traf)
        }
        let size = UInt32(parts(0).count)
        return parts(size + 8)
    }

    private func moofWithTrun(flags: UInt32, count: UInt32, entries: [UInt32]) -> Data {
        let tfhd = box("tfhd", be(0x0002_002A) + be(1) + be(1) + be(1024) + be(0))
        let trun = box("trun", be(flags) + be(count) + be(0) + entries.reduce(Data()) { $0 + be($1) })
        return box("moof", box("mfhd", be(0) + be(1)) + box("traf", tfhd + trun))
    }

}

private func box(_ type: String, _ body: Data) -> Data { be(UInt32(8 + body.count)) + Data(type.utf8) + body }
private func be(_ value: UInt32) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }
