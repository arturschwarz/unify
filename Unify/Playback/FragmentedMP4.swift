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
