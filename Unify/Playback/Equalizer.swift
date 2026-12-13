import AudioToolbox
import AVFoundation
import Foundation
import Observation
import os

/// A preset of the equalizer: a gain in decibels for each of its bands.
struct EqualizerPreset: Identifiable, Equatable {
    let name: String
    let gains: [Double]
    var id: String { name }

    static let flat = EqualizerPreset(name: "Flat", gains: Array(repeating: 0, count: Equalizer.frequencies.count))
    static let all: [EqualizerPreset] = [
        flat,
        EqualizerPreset(name: "Bass Boost", gains: [6, 5, 4, 2.5, 1, 0, 0, 0, 0, 0]),
        EqualizerPreset(name: "Bass Reducer", gains: [-6, -5, -4, -2.5, -1, 0, 0, 0, 0, 0]),
        EqualizerPreset(name: "Treble Boost", gains: [0, 0, 0, 0, 0, 1, 2.5, 4, 5, 6]),
        EqualizerPreset(name: "Treble Reducer", gains: [0, 0, 0, 0, 0, -1, -2.5, -4, -5, -6]),
        EqualizerPreset(name: "Vocal Boost", gains: [-2, -1.5, -1, 1, 3, 3.5, 3, 1.5, 0, -1]),
        EqualizerPreset(name: "Loudness", gains: [6, 4, 0, 0, -2, 0, -1, -4, 5, 1]),
        EqualizerPreset(name: "Electronic", gains: [4.5, 4, 1, 0, -2, 2, 1, 1.5, 4, 5]),
        EqualizerPreset(name: "Hip-Hop", gains: [5, 4, 1.5, 3, -1, -1, 1.5, -0.5, 2, 3]),
        EqualizerPreset(name: "Rock", gains: [5, 4, 3, 1.5, -0.5, -1, 0.5, 2.5, 3.5, 4.5]),
        EqualizerPreset(name: "Acoustic", gains: [4.5, 4.5, 3.5, 1, 2, 1.5, 3.5, 4, 3.5, 2]),
    ]
}

/// What the audio thread reads of the equalizer: whether it is on and its gains, with a version
/// that changes whenever they do.
struct EqualizerSettings: Equatable, Sendable {
    var enabled = false
    var gains = EqualizerPreset.flat.gains
    var version = 0
}

/// The equalizer as set in Settings, kept between launches. Every item AVPlayer plays runs through
/// it in its audio tap (see `AudioTap`); AVFoundation runs no tap on HLS, so SoundCloud tracks
/// streamed that way are not shaped. Downloaded tracks play from files and always are.
@MainActor
@Observable
final class Equalizer {
    static let shared = Equalizer()
    /// The centre of each band, in hertz: one octave apart.
    nonisolated static let frequencies: [Double] = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    nonisolated static let range: ClosedRange<Double> = -12...12

    var enabled: Bool {
        didSet { publish() }
    }

    var gains: [Double] {
        didSet { publish() }
    }

    /// Read by the audio thread without waiting on the main thread.
    nonisolated let live: OSAllocatedUnfairLock<EqualizerSettings>
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = (defaults.array(forKey: Preferences.equalizerGains) as? [Double]).flatMap { $0.count == Self.frequencies.count ? $0 : nil }
        enabled = defaults.bool(forKey: Preferences.equalizerEnabled)
        gains = saved.map { $0.map(Self.clamped) } ?? EqualizerPreset.flat.gains
        live = OSAllocatedUnfairLock(initialState: EqualizerSettings())
        publish()
    }

    /// The preset the gains are set to, nil when they were set by hand.
    var preset: EqualizerPreset? { EqualizerPreset.all.first { $0.gains == gains } }

    func apply(_ preset: EqualizerPreset) { gains = preset.gains }

    func setGain(_ gain: Double, band: Int) {
        guard gains.indices.contains(band) else { return }
        gains[band] = Self.clamped((gain * 2).rounded() / 2)
    }

    nonisolated static func clamped(_ gain: Double) -> Double { min(max(gain, range.lowerBound), range.upperBound) }

    private func publish() {
        defaults.set(enabled, forKey: Preferences.equalizerEnabled)
        defaults.set(gains, forKey: Preferences.equalizerGains)
        let (enabled, gains) = (enabled, gains)
        live.withLock { $0 = EqualizerSettings(enabled: enabled, gains: gains, version: $0.version + 1) }
    }
}

/// The equalizer's filters for one stream of audio: a low shelf, peaking filters an octave wide,
/// and a high shelf, run in series on each channel, after enough attenuation that a boost cannot
/// clip. Its state belongs to one tap; it runs on the audio thread.
final class EqualizerFilter {
    private struct Coefficients {
        var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
    }

    private var version = -1
    private var sampleRate = 0.0
    private var bands: [Coefficients] = []
    private var active: [Bool] = []
    /// Two delays per band per channel (transposed direct form II).
    private var state: [Double] = []
    private var channels = 0
    private var preamp = 1.0
    private var enabled = false

    func prepare(sampleRate: Double, channels: Int) {
        self.sampleRate = sampleRate
        self.channels = channels
        version = -1
        state = Array(repeating: 0, count: max(channels, 1) * Equalizer.frequencies.count * 2)
    }

    /// Runs [frames] frames of 32-bit float audio through the filters, in place.
    func process(_ list: UnsafeMutableAudioBufferListPointer, frames: Int, settings: EqualizerSettings) {
        if settings.version != version { configure(settings) }
        guard enabled, frames > 0, sampleRate > 0 else { return }
        var channel = 0
        for buffer in list {
            guard let data = buffer.mData else { continue }
            let interleaved = max(Int(buffer.mNumberChannels), 1)
            let samples = data.assumingMemoryBound(to: Float.self)
            let available = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size / interleaved
            for lane in 0..<interleaved {
                filter(samples + lane, count: min(frames, available), stride: interleaved, channel: channel)
                channel += 1
            }
        }
    }

    private func filter(_ samples: UnsafeMutablePointer<Float>, count: Int, stride: Int, channel: Int) {
        let base = (channel % max(channels, 1)) * bands.count * 2
        guard base + bands.count * 2 <= state.count else { return }
        for index in 0..<count {
            var value = Double(samples[index * stride]) * preamp
            for (band, c) in bands.enumerated() where active[band] {
                let z = base + band * 2
                let output = c.b0 * value + state[z]
                state[z] = c.b1 * value - c.a1 * output + state[z + 1]
                state[z + 1] = c.b2 * value - c.a2 * output
                value = output
            }
            samples[index * stride] = Float(value)
        }
    }

    private func configure(_ settings: EqualizerSettings) {
        let wasEnabled = enabled
        version = settings.version
        enabled = settings.enabled && settings.gains.contains { $0 != 0 }
        bands = settings.gains.enumerated().map { band, gain in
            Self.coefficients(band: band, gain: gain, sampleRate: sampleRate)
        }
        let nyquist = sampleRate / 2
        active = settings.gains.enumerated().map { band, gain in gain != 0 && Equalizer.frequencies[band] < nyquist * 0.95 }
        // As much attenuation as the largest boost, so the loudest passage stays below full scale.
        preamp = pow(10, -max(0, settings.gains.max() ?? 0) / 20)
        if enabled && !wasEnabled { for index in state.indices { state[index] = 0 } }
    }

    /// The Audio EQ Cookbook's filters (R. Bristow-Johnson): shelves at the ends, peaks between.
    private static func coefficients(band: Int, gain: Double, sampleRate: Double) -> Coefficients {
        guard sampleRate > 0, gain != 0 else { return Coefficients() }
        let frequency = Equalizer.frequencies[band]
        let a = pow(10, gain / 40)
        let w0 = 2 * Double.pi * frequency / sampleRate
        let cosine = cos(w0), sine = sin(w0)
        let b0, b1, b2, a0, a1, a2: Double
        if band == 0 || band == Equalizer.frequencies.count - 1 {
            // Shelf slope 1.
            let alpha = sine / 2 * 2.0.squareRoot()
            let root = 2 * a.squareRoot() * alpha
            if band == 0 {
                b0 = a * ((a + 1) - (a - 1) * cosine + root)
                b1 = 2 * a * ((a - 1) - (a + 1) * cosine)
                b2 = a * ((a + 1) - (a - 1) * cosine - root)
                a0 = (a + 1) + (a - 1) * cosine + root
                a1 = -2 * ((a - 1) + (a + 1) * cosine)
                a2 = (a + 1) + (a - 1) * cosine - root
            } else {
                b0 = a * ((a + 1) + (a - 1) * cosine + root)
                b1 = -2 * a * ((a - 1) + (a + 1) * cosine)
                b2 = a * ((a + 1) + (a - 1) * cosine - root)
                a0 = (a + 1) - (a - 1) * cosine + root
                a1 = 2 * ((a - 1) - (a + 1) * cosine)
                a2 = (a + 1) - (a - 1) * cosine - root
            }
        } else {
            // An octave wide.
            let alpha = sine / (2 * 1.41)
            b0 = 1 + alpha * a
            b1 = -2 * cosine
            b2 = 1 - alpha * a
            a0 = 1 + alpha / a
            a1 = -2 * cosine
            a2 = 1 - alpha / a
        }
        return Coefficients(b0: b0 / a0, b1: b1 / a0, b2: b2 / a0, a1: a1 / a0, a2: a2 / a0)
    }
}
