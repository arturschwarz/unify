import Foundation

/// YouTube's audio is fragmented MP4: `moov` holds no samples, every sample is in the `moof`
/// fragments after it. Yet its `mvhd` and `mdhd` give the whole song as their duration, and
/// AVFoundation adds the fragments to that duration: a song reports twice its length and plays
/// silence for the second half. The two durations are zeroed, which is what they mean for a
/// fragmented file whose `moov` holds no samples; the edit list (the encoder delay) is left alone.
enum FragmentedMP4 {
    /// Bytes to put at an absolute offset of the file.
    struct Patch: Equatable {
        let offset: Int64
        let bytes: [UInt8]
    }

    /// The patches for a file that starts with [head], or none when [head] does not hold a whole
    /// `moov`, the file is not fragmented, or `moov` holds samples of its own.
    static func durationPatches(head: Data) -> [Patch] {
        let bytes = [UInt8](head)
        guard let moov = boxes(bytes, 0..<bytes.count).first(where: { $0.type == "moov" }) else { return [] }
        let children = boxes(bytes, moov.body)
        guard children.contains(where: { $0.type == "mvex" }),
              let mvhd = children.first(where: { $0.type == "mvhd" }),
              let movieDuration = durationField(bytes, mvhd) else { return [] }
        var patches = [movieDuration]
        for trak in children where trak.type == "trak" {
            guard let mdia = child(bytes, trak, "mdia"),
                  let mdhd = child(bytes, mdia, "mdhd"),
                  let stbl = child(bytes, mdia, "minf").flatMap({ child(bytes, $0, "stbl") }),
                  let stts = child(bytes, stbl, "stts"),
                  let entries = integer(bytes, stts.body.lowerBound + 4, size: 4), entries == 0,
                  let mediaDuration = durationField(bytes, mdhd) else { return [] }
            patches.append(mediaDuration)
        }
        return patches
    }

    /// [chunk], read from [offset] of the file, with the parts of [patches] it covers applied.
    static func apply(_ patches: [Patch], to chunk: Data, at offset: Int64) -> Data {
        let end = offset + Int64(chunk.count)
        let covered = patches.filter { $0.offset < end && $0.offset + Int64($0.bytes.count) > offset }
        guard !covered.isEmpty else { return chunk }
        var patched = [UInt8](chunk)
        for patch in covered {
            for (index, byte) in patch.bytes.enumerated() {
                let position = patch.offset + Int64(index) - offset
                if position >= 0, position < Int64(patched.count) { patched[Int(position)] = byte }
            }
        }
        return Data(patched)
    }

    // MARK: Segments

    /// A run of the file that plays on its own: a `moof` with its samples.
    struct Segment: Equatable {
        let offset: Int64
        let length: Int64
        let duration: Double
    }

    struct SegmentIndex: Equatable {
        /// The bytes from the start of the file that describe the track (`ftyp` and `moov`).
        let initLength: Int64
        let segments: [Segment]
    }

    /// What the `sidx` box lists, or nil when [head] does not hold a whole `moov` and `sidx`.
    static func segmentIndex(head: Data) -> SegmentIndex? {
        let bytes = [UInt8](head)
        let top = boxes(bytes, 0..<bytes.count)
        guard let moov = top.first(where: { $0.type == "moov" }), let sidx = top.first(where: { $0.type == "sidx" }),
              sidx.body.count >= 4 else { return nil }
        // Version and flags, the track's id, the timescale, then two times 32 bits wide (version 0) or 64.
        let width = bytes[sidx.body.lowerBound] == 0 ? 4 : 8
        let fields = sidx.body.lowerBound + 12
        guard let timescale = integer(bytes, sidx.body.lowerBound + 8, size: 4), timescale > 0,
              let first = integer(bytes, fields + width, size: width),
              let count = integer(bytes, fields + 2 * width + 2, size: 2), count > 0 else { return nil }
        var offset = Int64(sidx.body.upperBound) + Int64(first)
        var entry = fields + 2 * width + 4
        var segments = [Segment]()
        for _ in 0..<count {
            // The top bit marks a reference to another index, which these files do not have.
            guard let size = integer(bytes, entry, size: 4), size & 0x8000_0000 == 0,
                  let duration = integer(bytes, entry + 4, size: 4), entry + 12 <= sidx.body.upperBound else { return nil }
            segments.append(Segment(offset: offset, length: Int64(size), duration: Double(duration) / Double(timescale)))
            offset += Int64(size)
            entry += 12
        }
        return SegmentIndex(initLength: Int64(moov.body.upperBound), segments: segments)
    }

    // MARK: An ordinary file from the fragments

    /// The audio as an ordinary MP4: a header whose `moov` lists every sample's duration, size and
    /// place, then one `mdat` holding the original file from its first fragment on, unchanged (the
    /// fragments' own `moof` headers sit in it unused). AVPlayer reads such a file from its header
    /// alone and fetches only what it plays, where the fragmented file makes it read every byte first.
    struct Remux: Equatable {
        /// `ftyp`, the new `moov` and the head of the `mdat`, served before the original bytes.
        let header: Data
        /// Where the `mdat`'s contents start in the original file: its first fragment.
        let start: Int64
        let originalLength: Int64

        var length: Int64 { Int64(header.count) + originalLength - start }

        /// The original byte that [offset] of this file serves, past the header.
        func original(_ offset: Int64) -> Int64 { start + offset - Int64(header.count) }
    }

    /// The samples of one `trun`: where their data starts in the original file and each one's
    /// duration and size.
    struct Run: Equatable {
        let dataStart: Int64
        let durations: [UInt32]
        let sizes: [UInt32]
    }

    /// The defaults `trex` gives the fragments, from the file's head.
    static func trackDefaults(head: Data) -> (duration: UInt32, size: UInt32)? {
        let bytes = [UInt8](head)
        guard let moov = boxes(bytes, 0..<bytes.count).first(where: { $0.type == "moov" }),
              let mvex = child(bytes, moov, "mvex"), let trex = child(bytes, mvex, "trex"),
              let duration = integer(bytes, trex.body.lowerBound + 12, size: 4),
              let size = integer(bytes, trex.body.lowerBound + 16, size: 4) else { return nil }
        return (UInt32(duration), UInt32(size))
    }

    /// The runs of samples the fragment at [offset] describes; [moof] starts with its `moof` box.
    /// Nil for anything but one track whose samples play in decoding order.
    static func runs(moof data: Data, at offset: Int64, defaults: (duration: UInt32, size: UInt32)) -> [Run]? {
        let bytes = [UInt8](data)
        guard let moof = boxes(bytes, 0..<bytes.count).first, moof.type == "moof" else { return nil }
        let trafs = boxes(bytes, moof.body).filter { $0.type == "traf" }
        guard trafs.count == 1, let traf = trafs.first, let tfhd = child(bytes, traf, "tfhd"),
              let tfhdFlags = integer(bytes, tfhd.body.lowerBound, size: 4) else { return nil }
        // Fragments marked as having no samples are not expected in these files.
        guard tfhdFlags & 0x01_0000 == 0 else { return nil }
        var field = tfhd.body.lowerBound + 8
        var base = offset
        var duration = defaults.duration, size = defaults.size
        if tfhdFlags & 0x01 != 0 {
            guard let value = integer(bytes, field, size: 8) else { return nil }
            base = Int64(value)
            field += 8
        }
        if tfhdFlags & 0x02 != 0 { field += 4 }
        if tfhdFlags & 0x08 != 0 {
            guard let value = integer(bytes, field, size: 4) else { return nil }
            duration = UInt32(value)
            field += 4
        }
        if tfhdFlags & 0x10 != 0 {
            guard let value = integer(bytes, field, size: 4) else { return nil }
            size = UInt32(value)
        }
        var runs = [Run]()
        var next = base
        for trun in boxes(bytes, traf.body) where trun.type == "trun" {
            guard let flags = integer(bytes, trun.body.lowerBound, size: 4),
                  let count = integer(bytes, trun.body.lowerBound + 4, size: 4) else { return nil }
            var position = trun.body.lowerBound + 8
            var start = next
            if flags & 0x01 != 0 {
                guard let value = integer(bytes, position, size: 4) else { return nil }
                start = base + Int64(Int32(bitPattern: UInt32(value)))
                position += 4
            }
            if flags & 0x04 != 0 { position += 4 }
            var durations = [UInt32](), sizes = [UInt32]()
            durations.reserveCapacity(Int(count))
            sizes.reserveCapacity(Int(count))
            for _ in 0..<count {
                var sampleDuration = duration, sampleSize = size
                if flags & 0x100 != 0 {
                    guard let value = integer(bytes, position, size: 4) else { return nil }
                    sampleDuration = UInt32(value)
                    position += 4
                }
                if flags & 0x200 != 0 {
                    guard let value = integer(bytes, position, size: 4) else { return nil }
                    sampleSize = UInt32(value)
                    position += 4
                }
                if flags & 0x400 != 0 { position += 4 }
                if flags & 0x800 != 0 {
                    // A composition offset would need a `ctts`; audio has none to give.
                    guard let value = integer(bytes, position, size: 4), value == 0 else { return nil }
                    position += 4
                }
                guard sampleSize > 0 else { return nil }
                durations.append(sampleDuration)
                sizes.append(sampleSize)
            }
            runs.append(Run(dataStart: start, durations: durations, sizes: sizes))
            next = start + sizes.reduce(0) { $0 + Int64($1) }
        }
        return runs.isEmpty ? nil : runs
    }

    /// The ordinary file made of [head] (`ftyp`, `moov` and `sidx`) and the runs of every fragment,
    /// for an original file of [total] bytes whose first fragment starts at [start]. Nil when the
    /// head has not one track, or a run lies outside the file.
    static func remux(head data: Data, runs: [Run], start: Int64, total: Int64) -> Remux? {
        let bytes = [UInt8](data)
        guard !runs.isEmpty, runs.allSatisfy({ $0.dataStart >= start && $0.dataStart + $0.sizes.reduce(0) { $0 + Int64($1) } <= total }),
              let moov = boxes(bytes, 0..<bytes.count).first(where: { $0.type == "moov" }),
              boxes(bytes, moov.body).filter({ $0.type == "trak" }).count == 1,
              let mvhd = child(bytes, moov, "mvhd"), let movieScale = timescale(bytes, mvhd),
              let trak = child(bytes, moov, "trak"),
              let mdhd = child(bytes, trak, "mdia").flatMap({ child(bytes, $0, "mdhd") }),
              let mediaScale = timescale(bytes, mdhd), mediaScale > 0 else { return nil }
        let mediaDuration = runs.reduce(UInt64(0)) { $0 + $1.durations.reduce(UInt64(0)) { $0 + UInt64($1) } }
        let movieDuration = mediaDuration * movieScale / mediaScale
        let ftyp = box("ftyp", Array("M4A ".utf8) + be(UInt32(0x200)) + Array("M4A isomiso2mp41".utf8))
        let tables = SampleTables(runs: runs)
        func build(offsetBy shift: Int64) -> [UInt8]? {
            rebuild(bytes, moov, tables: tables, chunkOffsets: runs.map { UInt64($0.dataStart - start + shift) },
                    durations: (movie: movieDuration, media: mediaDuration))
        }
        // The `moov`'s size does not depend on the offsets it lists: built once to learn it.
        guard let sized = build(offsetBy: 0) else { return nil }
        let payloadStart = Int64(ftyp.count + sized.count + 16)
        guard let moovBytes = build(offsetBy: payloadStart) else { return nil }
        let mdat = be(UInt32(1)) + Array("mdat".utf8) + be(UInt64(16 + total - start))
        return Remux(header: Data(ftyp + moovBytes + mdat), start: start, originalLength: total)
    }

    private struct SampleTables {
        let stts: [UInt8]
        let stsc: [UInt8]
        let stsz: [UInt8]

        init(runs: [Run]) {
            var timing = [(count: UInt32, duration: UInt32)]()
            for duration in runs.lazy.flatMap(\.durations) {
                if let last = timing.last, last.duration == duration {
                    timing[timing.count - 1].count += 1
                } else {
                    timing.append((1, duration))
                }
            }
            stts = FragmentedMP4.box("stts", be(UInt32(0)) + be(UInt32(timing.count)) + timing.flatMap { be($0.count) + be($0.duration) })
            // One chunk per run; an entry wherever the number of samples per chunk changes.
            var chunks = [(first: UInt32, samples: UInt32)]()
            for (index, run) in runs.enumerated() where chunks.last?.samples != UInt32(run.sizes.count) {
                chunks.append((UInt32(index + 1), UInt32(run.sizes.count)))
            }
            stsc = FragmentedMP4.box("stsc", be(UInt32(0)) + be(UInt32(chunks.count)) + chunks.flatMap { be($0.first) + be($0.samples) + be(UInt32(1)) })
            let sizes = runs.flatMap(\.sizes)
            var body = be(UInt32(0)) + be(UInt32(0)) + be(UInt32(sizes.count))
            body.reserveCapacity(body.count + sizes.count * 4)
            for size in sizes { body += be(size) }
            stsz = FragmentedMP4.box("stsz", body)
        }
    }

    /// [box] again: without `mvex`, with the durations set, and with the sample tables in `stbl`.
    private static func rebuild(_ bytes: [UInt8], _ box: Box, tables: SampleTables, chunkOffsets: [UInt64],
                                durations: (movie: UInt64, media: UInt64)) -> [UInt8]? {
        switch box.type {
        case "moov", "trak", "mdia", "minf", "stbl":
            var body = [UInt8]()
            for inner in boxes(bytes, box.body) {
                switch inner.type {
                case "mvex", "stts", "stsc", "stsz", "stz2", "stco", "co64", "stss", "ctts", "sbgp", "sgpd": continue
                default:
                    guard let rebuilt = rebuild(bytes, inner, tables: tables, chunkOffsets: chunkOffsets, durations: durations) else { return nil }
                    body += rebuilt
                }
            }
            if box.type == "stbl" {
                body += tables.stts + tables.stsc + tables.stsz
                body += FragmentedMP4.box("co64", be(UInt32(0)) + be(UInt32(chunkOffsets.count)) + chunkOffsets.flatMap { be($0) })
            }
            return FragmentedMP4.box(box.type, body)
        case "mvhd", "tkhd", "mdhd":
            var copy = Array(bytes[box.start..<box.body.upperBound])
            let value = box.type == "mdhd" ? durations.media : durations.movie
            guard let field = box.type == "tkhd" ? trackDurationField(bytes, box) : durationField(bytes, box) else { return nil }
            let width = field.bytes.count
            guard width == 8 || value <= UInt64(UInt32.max) else { return nil }
            let encoded = width == 8 ? be(value) : be(UInt32(value))
            let at = Int(field.offset) - box.start
            copy.replaceSubrange(at..<at + width, with: encoded)
            return copy
        default:
            return Array(bytes[box.start..<box.body.upperBound])
        }
    }

    /// The timescale of an `mvhd` or `mdhd`, after version and flags and the two times.
    private static func timescale(_ bytes: [UInt8], _ box: Box) -> UInt64? {
        guard box.body.count >= 4 else { return nil }
        let offset = bytes[box.body.lowerBound] == 1 ? 4 + 8 + 8 : 4 + 4 + 4
        return integer(bytes, box.body.lowerBound + offset, size: 4)
    }

    /// The duration of a `tkhd`: after version and flags, the two times, the track's id and a
    /// reserved word.
    private static func trackDurationField(_ bytes: [UInt8], _ box: Box) -> Patch? {
        guard box.body.count >= 4 else { return nil }
        let (offset, width) = bytes[box.body.lowerBound] == 1 ? (4 + 8 + 8 + 4 + 4, 8) : (4 + 4 + 4 + 4 + 4, 4)
        let start = box.body.lowerBound + offset
        guard start + width <= box.body.upperBound else { return nil }
        return Patch(offset: Int64(start), bytes: [UInt8](repeating: 0, count: width))
    }

    static func box(_ type: String, _ body: [UInt8]) -> [UInt8] {
        be(UInt32(8 + body.count)) + Array(type.utf8) + body
    }

    // MARK: Boxes

    private struct Box {
        let type: String
        let start: Int
        let body: Range<Int>
    }

    private static func boxes(_ bytes: [UInt8], _ range: Range<Int>) -> [Box] {
        var found = [Box]()
        var position = range.lowerBound
        while position + 8 <= range.upperBound, let size32 = integer(bytes, position, size: 4) {
            let type = String(decoding: bytes[position + 4..<position + 8], as: UTF8.self)
            var header = 8
            var size = Int(size32)
            if size == 1 {
                guard let size64 = integer(bytes, position + 8, size: 8) else { break }
                size = Int(size64)
                header = 16
            } else if size == 0 {
                size = range.upperBound - position
            }
            guard size >= header, position + size <= range.upperBound else { break }
            found.append(Box(type: type, start: position, body: position + header..<position + size))
            position += size
        }
        return found
    }

    private static func child(_ bytes: [UInt8], _ box: Box, _ type: String) -> Box? {
        boxes(bytes, box.body).first { $0.type == type }
    }

    /// The duration of an `mvhd` or `mdhd`: after version and flags, creation and modification
    /// times and the timescale, 32 bits wide in version 0 and 64 in version 1.
    private static func durationField(_ bytes: [UInt8], _ box: Box) -> Patch? {
        guard box.body.count >= 4 else { return nil }
        let version = bytes[box.body.lowerBound]
        let (offset, width) = version == 1 ? (4 + 8 + 8 + 4, 8) : (4 + 4 + 4 + 4, 4)
        let start = box.body.lowerBound + offset
        guard start + width <= box.body.upperBound else { return nil }
        return Patch(offset: Int64(start), bytes: [UInt8](repeating: 0, count: width))
    }

    private static func integer(_ bytes: [UInt8], _ position: Int, size: Int) -> UInt64? {
        guard position >= 0, position + size <= bytes.count else { return nil }
        return bytes[position..<position + size].reduce(0) { $0 << 8 | UInt64($1) }
    }
}

/// [value] as big-endian bytes, as MP4 boxes store numbers.
private func be(_ value: UInt32) -> [UInt8] { withUnsafeBytes(of: value.bigEndian, Array.init) }
private func be(_ value: UInt64) -> [UInt8] { withUnsafeBytes(of: value.bigEndian, Array.init) }
