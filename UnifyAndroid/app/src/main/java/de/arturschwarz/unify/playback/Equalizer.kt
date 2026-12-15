package de.arturschwarz.unify.playback

import androidx.annotation.OptIn
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.media3.common.C
import androidx.media3.common.audio.AudioProcessor
import androidx.media3.common.audio.BaseAudioProcessor
import androidx.media3.common.util.UnstableApi
import de.arturschwarz.unify.core.Prefs
import de.arturschwarz.unify.core.Preferences
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.pow
import kotlin.math.round
import kotlin.math.sin
import kotlin.math.sqrt

/** A preset of the equalizer: a gain in decibels for each of its bands. */
data class EqualizerPreset(val name: String, val gains: List<Double>) {
    companion object {
        val flat = EqualizerPreset("Flat", List(Equalizer.frequencies.size) { 0.0 })
        val all: List<EqualizerPreset> = listOf(
            flat,
            EqualizerPreset("Bass Boost", listOf(6.0, 5.0, 4.0, 2.5, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0)),
            EqualizerPreset("Bass Reducer", listOf(-6.0, -5.0, -4.0, -2.5, -1.0, 0.0, 0.0, 0.0, 0.0, 0.0)),
            EqualizerPreset("Treble Boost", listOf(0.0, 0.0, 0.0, 0.0, 0.0, 1.0, 2.5, 4.0, 5.0, 6.0)),
            EqualizerPreset("Treble Reducer", listOf(0.0, 0.0, 0.0, 0.0, 0.0, -1.0, -2.5, -4.0, -5.0, -6.0)),
            EqualizerPreset("Vocal Boost", listOf(-2.0, -1.5, -1.0, 1.0, 3.0, 3.5, 3.0, 1.5, 0.0, -1.0)),
            EqualizerPreset("Loudness", listOf(6.0, 4.0, 0.0, 0.0, -2.0, 0.0, -1.0, -4.0, 5.0, 1.0)),
            EqualizerPreset("Electronic", listOf(4.5, 4.0, 1.0, 0.0, -2.0, 2.0, 1.0, 1.5, 4.0, 5.0)),
            EqualizerPreset("Hip-Hop", listOf(5.0, 4.0, 1.5, 3.0, -1.0, -1.0, 1.5, -0.5, 2.0, 3.0)),
            EqualizerPreset("Rock", listOf(5.0, 4.0, 3.0, 1.5, -0.5, -1.0, 0.5, 2.5, 3.5, 4.5)),
            EqualizerPreset("Acoustic", listOf(4.5, 4.5, 3.5, 1.0, 2.0, 1.5, 3.5, 4.0, 3.5, 2.0)),
        )
    }
}

/** What the audio thread reads of the equalizer: whether it is on and its gains, with a version that changes whenever they do. */
data class EqualizerSettings(val enabled: Boolean = false, val gains: List<Double> = EqualizerPreset.flat.gains, val version: Int = 0)

/**
 * The equalizer as set in Settings, kept between launches. Every song the player plays runs through
 * it in the audio processors of its engine, whatever its source: files, YouTube Music and SoundCloud
 * streams alike.
 */
object Equalizer {
    /** The centre of each band, in hertz: one octave apart. */
    val frequencies = listOf(32.0, 64.0, 125.0, 250.0, 500.0, 1000.0, 2000.0, 4000.0, 8000.0, 16000.0)
    val range = -12.0..12.0

    var enabled: Boolean by mutableStateOf(false)
        private set
    var gains: List<Double> by mutableStateOf(EqualizerPreset.flat.gains)
        private set

    /** Read by the audio thread without waiting on the main thread. */
    @Volatile var live = EqualizerSettings()
        private set

    private var loaded = false

    fun load() {
        if (loaded) return
        loaded = true
        enabled = Prefs.bool(Preferences.EQUALIZER_ENABLED)
        gains = Prefs.string(Preferences.EQUALIZER_GAINS)?.split(",")?.mapNotNull { it.toDoubleOrNull() }
            ?.takeIf { it.size == frequencies.size }?.map(::clamped) ?: EqualizerPreset.flat.gains
        live = EqualizerSettings(enabled, gains, live.version + 1)
    }

    /** The preset the gains are set to, null when they were set by hand. */
    val preset: EqualizerPreset? get() = EqualizerPreset.all.firstOrNull { it.gains == gains }

    fun turn(on: Boolean) {
        enabled = on
        publish()
    }

    fun apply(preset: EqualizerPreset) {
        gains = preset.gains
        publish()
    }

    fun setGain(gain: Double, band: Int) {
        if (band !in gains.indices) return
        gains = gains.toMutableList().also { it[band] = clamped(round(gain * 2) / 2) }
        publish()
    }

    fun clamped(gain: Double): Double = gain.coerceIn(range)

    private fun publish() {
        Prefs.setBool(Preferences.EQUALIZER_ENABLED, enabled)
        Prefs.setString(Preferences.EQUALIZER_GAINS, gains.joinToString(","))
        live = EqualizerSettings(enabled, gains, live.version + 1)
    }
}

/**
 * The equalizer's filters for one stream of audio: a low shelf, peaking filters an octave wide, and a
 * high shelf, run in series on each channel, after enough attenuation that a boost cannot clip. Its
 * state belongs to one engine; it runs on the audio thread.
 */
@OptIn(UnstableApi::class)
class EqualizerProcessor : BaseAudioProcessor() {
    private class Coefficients(val b0: Double = 1.0, val b1: Double = 0.0, val b2: Double = 0.0, val a1: Double = 0.0, val a2: Double = 0.0)

    private var version = -1
    private var sampleRate = 0.0
    private var channels = 0
    private var bands = emptyList<Coefficients>()
    private var active = BooleanArray(0)
    /** Two delays per band per channel (transposed direct form II). */
    private var state = DoubleArray(0)
    private var preamp = 1.0
    private var enabled = false

    override fun onConfigure(inputAudioFormat: AudioProcessor.AudioFormat): AudioProcessor.AudioFormat {
        if (inputAudioFormat.encoding != C.ENCODING_PCM_16BIT && inputAudioFormat.encoding != C.ENCODING_PCM_FLOAT) {
            throw AudioProcessor.UnhandledAudioFormatException(inputAudioFormat)
        }
        sampleRate = inputAudioFormat.sampleRate.toDouble()
        channels = inputAudioFormat.channelCount
        version = -1
        state = DoubleArray(max(channels, 1) * Equalizer.frequencies.size * 2)
        return inputAudioFormat
    }

    override fun queueInput(inputBuffer: ByteBuffer) {
        val settings = Equalizer.live
        if (settings.version != version) configure(settings)
        val remaining = inputBuffer.remaining()
        if (remaining == 0) return
        val output = replaceOutputBuffer(remaining)
        if (!enabled || sampleRate <= 0) {
            output.put(inputBuffer)
            output.flip()
            return
        }
        val float = inputAudioFormat.encoding == C.ENCODING_PCM_FLOAT
        inputBuffer.order(ByteOrder.nativeOrder())
        var channel = 0
        if (float) {
            while (inputBuffer.remaining() >= 4) {
                val value = filter(inputBuffer.float.toDouble(), channel)
                output.putFloat(value.toFloat())
                channel = (channel + 1) % max(channels, 1)
            }
        } else {
            while (inputBuffer.remaining() >= 2) {
                val value = filter(inputBuffer.short / 32768.0, channel)
                output.putShort((value * 32767.0).coerceIn(-32768.0, 32767.0).toInt().toShort())
                channel = (channel + 1) % max(channels, 1)
            }
        }
        output.flip()
    }

    private fun filter(sample: Double, channel: Int): Double {
        val base = channel * bands.size * 2
        if (base + bands.size * 2 > state.size) return sample
        var value = sample * preamp
        for (band in bands.indices) {
            if (!active[band]) continue
            val c = bands[band]
            val z = base + band * 2
            val output = c.b0 * value + state[z]
            state[z] = c.b1 * value - c.a1 * output + state[z + 1]
            state[z + 1] = c.b2 * value - c.a2 * output
            value = output
        }
        return value
    }

    override fun onFlush() {
        state.fill(0.0)
    }

    override fun onReset() {
        version = -1
        state = DoubleArray(0)
    }

    private fun configure(settings: EqualizerSettings) {
        val wasEnabled = enabled
        version = settings.version
        enabled = settings.enabled && settings.gains.any { it != 0.0 }
        bands = settings.gains.mapIndexed { band, gain -> coefficients(band, gain, sampleRate) }
        val nyquist = sampleRate / 2
        active = BooleanArray(settings.gains.size) { settings.gains[it] != 0.0 && Equalizer.frequencies[it] < nyquist * 0.95 }
        // As much attenuation as the largest boost, so the loudest passage stays below full scale.
        preamp = 10.0.pow(-max(0.0, settings.gains.maxOrNull() ?: 0.0) / 20)
        if (enabled && !wasEnabled) state.fill(0.0)
    }

    /** The Audio EQ Cookbook's filters (R. Bristow-Johnson): shelves at the ends, peaks between. */
    private fun coefficients(band: Int, gain: Double, sampleRate: Double): Coefficients {
        if (sampleRate <= 0 || gain == 0.0) return Coefficients()
        val frequency = Equalizer.frequencies[band]
        val a = 10.0.pow(gain / 40)
        val w0 = 2 * Math.PI * frequency / sampleRate
        val cosine = cos(w0)
        val sine = sin(w0)
        val b0: Double
        val b1: Double
        val b2: Double
        val a0: Double
        val a1: Double
        val a2: Double
        if (band == 0 || band == Equalizer.frequencies.size - 1) {
            // Shelf slope 1.
            val alpha = sine / 2 * sqrt(2.0)
            val root = 2 * sqrt(a) * alpha
            if (band == 0) {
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
            val alpha = sine / (2 * 1.41)
            b0 = 1 + alpha * a
            b1 = -2 * cosine
            b2 = 1 - alpha * a
            a0 = 1 + alpha / a
            a1 = -2 * cosine
            a2 = 1 - alpha / a
        }
        return Coefficients(b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0)
    }
}

/**
 * Measures the decoded signal the player renders. A moving position or the playing state does not
 * prove there is sound; this does. It runs after the equalizer, so it measures what is heard.
 */
class SignalMeter {
    private val lock = Any()
    private var sum = 0.0
    private var samples = 0L

    data class Reading(val sumSquares: Double, val samples: Long) {
        fun since(previous: Reading): Pair<Double, Long> {
            val count = samples - previous.samples
            val rms = if (count > 0) sqrt((sumSquares - previous.sumSquares) / count) else 0.0
            return rms to count
        }
    }

    /** Each reader keeps its own starting point so diagnostic logging can run during audio tests. */
    fun snapshot(): Reading = synchronized(lock) { Reading(sum, samples) }

    fun accumulate(squares: Double, count: Int) = synchronized(lock) {
        sum += squares
        samples += count
    }
}

@OptIn(UnstableApi::class)
class MeterProcessor(private val meter: SignalMeter) : BaseAudioProcessor() {
    override fun onConfigure(inputAudioFormat: AudioProcessor.AudioFormat): AudioProcessor.AudioFormat {
        if (inputAudioFormat.encoding != C.ENCODING_PCM_16BIT && inputAudioFormat.encoding != C.ENCODING_PCM_FLOAT) {
            throw AudioProcessor.UnhandledAudioFormatException(inputAudioFormat)
        }
        return inputAudioFormat
    }

    override fun queueInput(inputBuffer: ByteBuffer) {
        val remaining = inputBuffer.remaining()
        if (remaining == 0) return
        val view = inputBuffer.duplicate().order(ByteOrder.nativeOrder())
        var squares = 0.0
        var count = 0
        if (inputAudioFormat.encoding == C.ENCODING_PCM_FLOAT) {
            while (view.remaining() >= 4) {
                val value = view.float.toDouble()
                squares += value * value
                count++
            }
        } else {
            while (view.remaining() >= 2) {
                val value = view.short / 32768.0
                squares += value * value
                count++
            }
        }
        meter.accumulate(squares, count)
        val output = replaceOutputBuffer(remaining)
        output.put(inputBuffer)
        output.flip()
    }
}
