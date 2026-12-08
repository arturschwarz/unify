import CryptoKit
import Foundation

/// The proof-of-work ClientToken and Login5 ask for (protocol/02-client-token.md#hashcash in the Android app).
///
/// The suffix is 16 bytes: `seed + counter` then `counter`, both big-endian, where the seed is the
/// last 8 bytes of SHA-1(context). A suffix is valid when SHA-1(prefix ‖ suffix) has at least
/// `bits` trailing zero bits in its last 8 bytes.
enum Hashcash {
    static func seed(context: Data) -> UInt64 {
        let digest = Array(Insecure.SHA1.hash(data: context))
        return digest[12..<20].reduce(0) { $0 << 8 | UInt64($1) }
    }

    static func isSolution(prefix: Data, suffix: Data, bits: Int) -> Bool {
        let digest = Array(Insecure.SHA1.hash(data: prefix + suffix))
        let last = digest[12..<20].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        return last.trailingZeroBitCount >= bits
    }

    /// Searches disjoint counter ranges on several cores; gives up after 30 s (a local bound only).
    static func solve(context: Data, prefix: Data, bits: Int) async throws -> Data {
        guard (0...64).contains(bits), (1...256).contains(prefix.count) else {
            throw HTTPFailure("Invalid Hashcash challenge.")
        }
        let seed = seed(context: context)
        let workers = min(max(ProcessInfo.processInfo.activeProcessorCount, 1), 4)
        let deadline = Date().addingTimeInterval(30)
        let found = await withTaskGroup(of: Data?.self) { group -> Data? in
            for worker in 0..<workers {
                group.addTask {
                    search(seed: seed, prefix: [UInt8](prefix), bits: bits, start: UInt64(worker), step: UInt64(workers), deadline: deadline)
                }
            }
            for await result in group {
                if let result {
                    group.cancelAll()
                    return result
                }
            }
            return nil
        }
        try Task.checkCancellation()
        guard let found else { throw HTTPFailure("Solving the Spotify challenge is taking too long. Try signing in again.") }
        return found
    }

    private static func search(seed: UInt64, prefix: [UInt8], bits: Int, start: UInt64, step: UInt64, deadline: Date) -> Data? {
        var input = prefix + [UInt8](repeating: 0, count: 16)
        let offset = prefix.count
        var counter = start
        var iterations = 0
        while true {
            if iterations & 1023 == 0 {
                if Task.isCancelled || Date() > deadline { return nil }
            }
            iterations += 1
            let first = seed &+ counter
            for index in 0..<8 {
                input[offset + index] = UInt8(truncatingIfNeeded: first >> (56 - 8 * UInt64(index)))
                input[offset + 8 + index] = UInt8(truncatingIfNeeded: counter >> (56 - 8 * UInt64(index)))
            }
            let digest = Insecure.SHA1.hash(data: input)
            let last = digest.withUnsafeBytes { raw -> UInt64 in
                var value: UInt64 = 0
                for index in 12..<20 { value = value << 8 | UInt64(raw[index]) }
                return value
            }
            if last.trailingZeroBitCount >= bits { return Data(input[offset...]) }
            counter &+= step
        }
    }
}
