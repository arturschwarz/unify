import Foundation

/// Minimal Protobuf wire-format writer: enough for the Spotify request messages.
struct ProtoWriter {
    private(set) var data = Data()

    mutating func varint(_ value: UInt64) {
        var rest = value
        while rest >= 0x80 {
            data.append(UInt8(rest & 0x7f) | 0x80)
            rest >>= 7
        }
        data.append(UInt8(rest))
    }

    private mutating func tag(_ field: Int, _ wire: Int) { varint(UInt64(field << 3 | wire)) }

    /// `int32`, `int64`, `uint32` and `enum` fields. Negative values take ten bytes, as Protobuf requires.
    mutating func int(_ field: Int, _ value: Int64) {
        tag(field, 0)
        varint(UInt64(bitPattern: value))
    }

    mutating func int(_ field: Int, _ value: Int) { int(field, Int64(value)) }
    mutating func bool(_ field: Int, _ value: Bool) { int(field, value ? 1 : 0) }

    mutating func bytes(_ field: Int, _ value: Data) {
        tag(field, 2)
        varint(UInt64(value.count))
        data.append(value)
    }

    mutating func string(_ field: Int, _ value: String) { bytes(field, Data(value.utf8)) }

    mutating func message(_ field: Int, _ build: (inout ProtoWriter) -> Void) {
        bytes(field, proto(build))
    }
}

func proto(_ build: (inout ProtoWriter) -> Void) -> Data {
    var writer = ProtoWriter()
    build(&writer)
    return writer.data
}

struct ProtoError: Error {}

/// A decoded message: fields by number, without a schema. Repeated fields keep their order.
struct Proto {
    private var lengthDelimited: [Int: [Data]] = [:]
    private var varints: [Int: UInt64] = [:]
    private var fixed32: [Int: UInt32] = [:]

    init(_ data: Data) throws {
        let bytes = [UInt8](data)
        var index = 0
        func readVarint() throws -> UInt64 {
            var result: UInt64 = 0
            var shift: UInt64 = 0
            while true {
                guard index < bytes.count, shift < 64 else { throw ProtoError() }
                let byte = bytes[index]
                index += 1
                result |= UInt64(byte & 0x7f) << shift
                if byte & 0x80 == 0 { return result }
                shift += 7
            }
        }
        while index < bytes.count {
            let tag = try readVarint()
            let field = Int(tag >> 3)
            switch tag & 7 {
            case 0:
                varints[field] = try readVarint()
            case 1:
                guard index + 8 <= bytes.count else { throw ProtoError() }
                index += 8
            case 2:
                let length = Int(try readVarint())
                guard length >= 0, index + length <= bytes.count else { throw ProtoError() }
                lengthDelimited[field, default: []].append(Data(bytes[index..<index + length]))
                index += length
            case 5:
                guard index + 4 <= bytes.count else { throw ProtoError() }
                var value: UInt32 = 0
                for offset in 0..<4 { value |= UInt32(bytes[index + offset]) << (8 * UInt32(offset)) }
                fixed32[field] = value
                index += 4
            default:
                throw ProtoError()
            }
        }
    }

    func bytes(_ field: Int) -> Data? { lengthDelimited[field]?.last }
    func text(_ field: Int) -> String? { bytes(field).flatMap { String(data: $0, encoding: .utf8) } }
    func texts(_ field: Int) -> [String] { (lengthDelimited[field] ?? []).compactMap { String(data: $0, encoding: .utf8) } }
    /// A varint read as a signed 64-bit number (`int32`/`int64`/`enum`).
    func number(_ field: Int) -> Int? { varints[field].map { Int(Int64(bitPattern: $0)) } }
    /// A `sint32`/`sint64` (ZigZag) field.
    func signed(_ field: Int) -> Int? { varints[field].map(unZigZag) }
    func message(_ field: Int) -> Proto? { bytes(field).flatMap { try? Proto($0) } }
    func messages(_ field: Int) -> [Proto] { (lengthDelimited[field] ?? []).compactMap { try? Proto($0) } }
}

func unZigZag(_ value: UInt64) -> Int { Int(Int64(bitPattern: value >> 1) ^ -Int64(bitPattern: value & 1)) }

extension Data {
    var hex: String { map { String(format: "%02x", $0) }.joined() }

    init?(hex: String) {
        guard hex.count % 2 == 0 else { return nil }
        var bytes = [UInt8]()
        bytes.reserveCapacity(hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        self.init(bytes)
    }
}
