import AVFoundation
import MediaToolbox
import os

/// Measures the decoded signal AVPlayer renders for an item, through an audio processing tap.
/// A moving position or the playing state does not prove there is sound; this does.
final class SignalMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var sumOfSquares: Double = 0
    private var samples = 0
    fileprivate(set) var isFloat = false

    /// The RMS level (0…1) of what was rendered since the last call, and how many samples it covers.
    func take() -> (rms: Double, samples: Int) {
        lock.locked {
            defer {
                sumOfSquares = 0
                samples = 0
            }
            return (samples > 0 ? (sumOfSquares / Double(samples)).squareRoot() : 0, samples)
        }
    }

    fileprivate func accumulate(_ buffers: UnsafeMutablePointer<AudioBufferList>, frames: Int) {
        guard isFloat, frames > 0 else { return }
        var sum: Double = 0
        var count = 0
        for buffer in UnsafeMutableAudioBufferListPointer(buffers) {
            guard let data = buffer.mData else { continue }
            let values = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
            let floats = data.assumingMemoryBound(to: Float.self)
            for index in 0..<values {
                let value = Double(floats[index])
                sum += value * value
            }
            count += values
        }
        lock.locked {
            sumOfSquares += sum
            samples += count
        }
    }
}

/// The processing AVPlayer's decoded audio goes through for one item: the equalizer, then the signal
/// meter, so the meter measures what is heard. AVFoundation runs no tap on HLS items.
enum AudioTap {
    /// What one tap keeps: its own filter state, and the meter and settings it shares.
    private final class Context {
        let meter: SignalMeter
        let equalizer: OSAllocatedUnfairLock<EqualizerSettings>
        let filter = EqualizerFilter()
        var isFloat = false

        init(meter: SignalMeter, equalizer: OSAllocatedUnfairLock<EqualizerSettings>) {
            self.meter = meter
            self.equalizer = equalizer
        }
    }

    /// An audio mix that runs the tap on [track]; nil when the tap cannot be made.
    static func audioMix(for track: AVAssetTrack, meter: SignalMeter, equalizer: OSAllocatedUnfairLock<EqualizerSettings>) -> AVAudioMix? {
        let context = Context(meter: meter, equalizer: equalizer)
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            // Released in `finalize`, when the tap goes with its item.
            clientInfo: Unmanaged.passRetained(context).toOpaque(),
            init: { _, clientInfo, storage in storage.pointee = clientInfo },
            finalize: { tap in
                Unmanaged<Context>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
            },
            prepare: { tap, _, format in
                let context = Unmanaged<Context>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                let description = format.pointee
                context.isFloat = description.mFormatID == kAudioFormatLinearPCM &&
                    description.mFormatFlags & kAudioFormatFlagIsFloat != 0 && description.mBitsPerChannel == 32
                context.meter.isFloat = context.isFloat
                context.filter.prepare(sampleRate: description.mSampleRate, channels: Int(description.mChannelsPerFrame))
            },
            unprepare: nil,
            process: { tap, frames, _, buffers, framesOut, flagsOut in
                guard MTAudioProcessingTapGetSourceAudio(tap, frames, buffers, flagsOut, nil, framesOut) == noErr else { return }
                let context = Unmanaged<Context>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                let count = Int(framesOut.pointee)
                if context.isFloat {
                    let settings = context.equalizer.withLock { $0 }
                    context.filter.process(UnsafeMutableAudioBufferListPointer(buffers), frames: count, settings: settings)
                }
                context.meter.accumulate(buffers, frames: count)
            }
        )
        var tap: MTAudioProcessingTap?
        guard MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap) == noErr,
              let tap else {
            Unmanaged.passUnretained(context).release()
            return nil
        }
        let parameters = AVMutableAudioMixInputParameters(track: track)
        parameters.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        return mix
    }
}
