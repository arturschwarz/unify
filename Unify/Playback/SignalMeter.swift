import AVFoundation
import MediaToolbox

/// Measures the decoded signal AVPlayer renders for an item, through an audio processing tap.
/// A moving position or the playing state does not prove there is sound; this does.
final class SignalMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var sumOfSquares: Double = 0
    private var samples = 0
    fileprivate var isFloat = false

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

    /// An audio mix that runs the tap on [track]; nil when the tap cannot be made.
    func audioMix(for track: AVAssetTrack) -> AVAudioMix? {
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passUnretained(self).toOpaque(),
            init: { _, clientInfo, storage in storage.pointee = clientInfo },
            finalize: nil,
            prepare: { tap, _, format in
                let meter = Unmanaged<SignalMeter>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                let description = format.pointee
                meter.isFloat = description.mFormatID == kAudioFormatLinearPCM &&
                    description.mFormatFlags & kAudioFormatFlagIsFloat != 0 && description.mBitsPerChannel == 32
            },
            unprepare: nil,
            process: { tap, frames, _, buffers, framesOut, flagsOut in
                guard MTAudioProcessingTapGetSourceAudio(tap, frames, buffers, flagsOut, nil, framesOut) == noErr else { return }
                let meter = Unmanaged<SignalMeter>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                meter.accumulate(buffers, frames: Int(framesOut.pointee))
            }
        )
        var tap: MTAudioProcessingTap?
        guard MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap) == noErr,
              let tap else { return nil }
        let parameters = AVMutableAudioMixInputParameters(track: track)
        parameters.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        return mix
    }
}
