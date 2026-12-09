import AudioToolbox
import XCTest

/// The equalizer's filters and settings, checked on sine waves made here.
@MainActor
final class EqualizerTests: XCTestCase {
    private let sampleRate = 44_100.0

    /// The RMS of one second of a sine at [frequency] after the filter, over its RMS before, from
    /// [channels] interleaved channels in one buffer (the second half, once the filters settled).
    private func gain(at frequency: Double, _ settings: EqualizerSettings, channels: Int = 1) -> Double {
        let frames = Int(sampleRate)
        var samples = [Float](repeating: 0, count: frames * channels)
        for frame in 0..<frames {
            let value = Float(0.5 * sin(2 * Double.pi * frequency * Double(frame) / sampleRate))
            for channel in 0..<channels { samples[frame * channels + channel] = value }
        }
        let before = rms(samples, from: frames / 2 * channels)
        let filter = EqualizerFilter()
        filter.prepare(sampleRate: sampleRate, channels: channels)
        samples.withUnsafeMutableBytes { bytes in
            let list = AudioBufferList.allocate(maximumBuffers: 1)
            defer { free(list.unsafeMutablePointer) }
            list[0] = AudioBuffer(mNumberChannels: UInt32(channels), mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress)
            filter.process(list, frames: frames, settings: settings)
        }
        return rms(samples, from: frames / 2 * channels) / before
    }

    private func rms(_ samples: [Float], from start: Int) -> Double {
        let tail = samples[start...]
        return (tail.reduce(0) { $0 + Double($1) * Double($1) } / Double(tail.count)).squareRoot()
    }

    private func decibels(_ ratio: Double) -> Double { 20 * log10(ratio) }

    private func settings(_ gains: [Double], enabled: Bool = true) -> EqualizerSettings {
        EqualizerSettings(enabled: enabled, gains: gains, version: 1)
    }

    func testFlatOrOffLeavesTheSoundAlone() {
        XCTAssertEqual(gain(at: 1000, settings(EqualizerPreset.flat.gains)), 1, accuracy: 1e-6)
        var boosted = EqualizerPreset.flat.gains
        boosted[5] = 12
        XCTAssertEqual(gain(at: 1000, settings(boosted, enabled: false)), 1, accuracy: 1e-6)
    }

    func testABoostRaisesItsBandAgainstTheOthersWithoutClipping() {
        var gains = EqualizerPreset.flat.gains
        gains[5] = 6 // 1 kHz
        // The whole signal is lowered by the largest boost, so the boosted band ends where it was.
        XCTAssertEqual(decibels(gain(at: 1000, settings(gains))), 0, accuracy: 0.5)
        XCTAssertEqual(decibels(gain(at: 125, settings(gains))), -6, accuracy: 0.5)
        XCTAssertEqual(decibels(gain(at: 8000, settings(gains))), -6, accuracy: 0.5)
    }

    func testACutLowersItsBandOnly() {
        var gains = EqualizerPreset.flat.gains
        gains[3] = -9 // 250 Hz
        XCTAssertEqual(decibels(gain(at: 250, settings(gains))), -9, accuracy: 0.5)
        XCTAssertEqual(decibels(gain(at: 4000, settings(gains))), 0, accuracy: 0.5)
    }

    func testTheShelvesReachTheEnds() {
        var gains = EqualizerPreset.flat.gains
        gains[0] = -10
        gains[9] = -10
        XCTAssertLessThan(decibels(gain(at: 20, settings(gains))), -7)
        XCTAssertLessThan(decibels(gain(at: 18000, settings(gains))), -7)
        XCTAssertEqual(decibels(gain(at: 1000, settings(gains))), 0, accuracy: 0.5)
    }

    func testEveryInterleavedChannelIsShaped() {
        var gains = EqualizerPreset.flat.gains
        gains[3] = -9
        XCTAssertEqual(decibels(gain(at: 250, settings(gains), channels: 2)), -9, accuracy: 0.5)
    }

    func testSettingsAreKeptAndPresetsRecognised() {
        let defaults = UserDefaults(suiteName: "unify-tests-\(UUID().uuidString)")!
        let equalizer = Equalizer(defaults: defaults)
        XCTAssertFalse(equalizer.enabled)
        XCTAssertEqual(equalizer.preset, .flat)
        let bass = EqualizerPreset.all[1]
        equalizer.apply(bass)
        equalizer.enabled = true
        XCTAssertEqual(equalizer.preset, bass)
        equalizer.setGain(30, band: 9)
        XCTAssertEqual(equalizer.gains[9], 12, "kept within range")
        XCTAssertNil(equalizer.preset, "set by hand")
        equalizer.setGain(-3.3, band: 0)
        XCTAssertEqual(equalizer.gains[0], -3.5, "in half decibels")

        let live = equalizer.live.withLock { $0 }
        XCTAssertTrue(live.enabled)
        XCTAssertEqual(live.gains, equalizer.gains, "what the audio thread reads follows")

        let again = Equalizer(defaults: defaults)
        XCTAssertTrue(again.enabled)
        XCTAssertEqual(again.gains, equalizer.gains)
    }
}
