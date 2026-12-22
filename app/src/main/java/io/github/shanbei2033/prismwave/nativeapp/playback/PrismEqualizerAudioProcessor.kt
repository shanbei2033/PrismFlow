package io.github.shanbei2033.prismwave.nativeapp.playback

import androidx.media3.common.C
import androidx.media3.common.audio.AudioProcessor
import androidx.media3.common.audio.BaseAudioProcessor
import androidx.media3.common.util.UnstableApi
import java.nio.ByteBuffer
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.roundToLong
import kotlin.math.sin

/**
 * Pure-Kotlin 10-band Audio EQ Cookbook peaking biquad cascade with `-max(0, maxGain) dB` headroom
 * protection matching Windows PrismWave (`equalizer=f=...:t=o:w=1:g=...` + `volume=-maxGain dB`).
 *
 * Designed for real-time audio rendering: zero allocations and zero locks inside [processFloatSamples]
 * and [PrismEqualizerAudioProcessor.queueInput].
 */
internal class EqualizerBiquadBank(
    private val sampleRateHz: Int,
    private val channelCount: Int,
) {
    private val bandCount = EqualizerPreset.Frequencies.size
    private val b0 = DoubleArray(bandCount) { 1.0 }
    private val b1 = DoubleArray(bandCount)
    private val b2 = DoubleArray(bandCount)
    private val a1 = DoubleArray(bandCount)
    private val a2 = DoubleArray(bandCount)
    private val active = BooleanArray(bandCount)

    // Direct Form II Transposed delay state per [channel * bandCount + band]
    private val z1 = DoubleArray(channelCount.coerceAtLeast(1) * bandCount)
    private val z2 = DoubleArray(channelCount.coerceAtLeast(1) * bandCount)

    var enabled: Boolean = false
        private set
    var headroomLinear: Double = 1.0
        private set
    var hasActiveBands: Boolean = false
        private set

    fun updateParameters(enabled: Boolean, gainsDb: IntArray) {
        this.enabled = enabled
        var maxGain = 0
        var anyActive = false
        val sr = sampleRateHz.toDouble().coerceAtLeast(8_000.0)
        val nyquistLimit = sr * 0.49

        for (i in 0 until bandCount) {
            val wasActive = active[i]
            val g = (if (i < gainsDb.size) gainsDb[i] else 0)
                .coerceIn(-EqualizerPreset.GAIN_LIMIT, EqualizerPreset.GAIN_LIMIT)
            val fc = EqualizerPreset.Frequencies[i].toDouble()
            if (!enabled || g == 0 || fc >= nyquistLimit) {
                b0[i] = 1.0
                b1[i] = 0.0
                b2[i] = 0.0
                a1[i] = 0.0
                a2[i] = 0.0
                active[i] = false
            } else {
                if (g > maxGain) maxGain = g
                if (!wasActive) {
                    val chCount = channelCount.coerceAtLeast(1)
                    for (ch in 0 until chCount) {
                        val idx = ch * bandCount + i
                        z1[idx] = 0.0
                        z2[idx] = 0.0
                    }
                }
                // Audio EQ Cookbook peaking EQ (Q = sqrt(2) ~= 1-octave bandwidth)
                val a = 10.0.pow(g / 40.0)
                val w0 = 2.0 * PI * fc / sr
                val cosW0 = cos(w0)
                val alpha = sin(w0) / (2.0 * ONE_OCTAVE_Q)
                val a0 = 1.0 + alpha / a
                b0[i] = (1.0 + alpha * a) / a0
                b1[i] = (-2.0 * cosW0) / a0
                b2[i] = (1.0 - alpha * a) / a0
                a1[i] = (-2.0 * cosW0) / a0
                a2[i] = (1.0 - alpha / a) / a0
                active[i] = true
                anyActive = true
            }
        }
        hasActiveBands = enabled && anyActive
        headroomLinear = if (hasActiveBands && maxGain > 0) 10.0.pow(-maxGain / 20.0) else 1.0
    }

    fun resetState() {
        z1.fill(0.0)
        z2.fill(0.0)
    }

    fun processSample(channel: Int, inputSample: Double): Double {
        val clean = if (inputSample.isFinite()) inputSample else 0.0
        if (!hasActiveBands) return clean
        var x = clean * headroomLinear
        val base = channel * bandCount
        for (band in 0 until bandCount) {
            if (!active[band]) continue
            val idx = base + band
            val y = b0[band] * x + z1[idx]
            if (!y.isFinite()) {
                z1[idx] = 0.0
                z2[idx] = 0.0
                return 0.0
            }
            val nextZ1 = b1[band] * x - a1[band] * y + z2[idx]
            val nextZ2 = b2[band] * x - a2[band] * y
            if (!nextZ1.isFinite() || !nextZ2.isFinite()) {
                z1[idx] = 0.0
                z2[idx] = 0.0
                return 0.0
            }
            z1[idx] = nextZ1
            z2[idx] = nextZ2
            x = y
        }
        return if (x.isFinite()) x else 0.0
    }

    fun processInterleavedFloats(samples: FloatArray, frameCount: Int) {
        if (!hasActiveBands) return
        val chCount = channelCount.coerceAtLeast(1)
        var offset = 0
        for (frame in 0 until frameCount) {
            for (ch in 0 until chCount) {
                val out = processSample(ch, samples[offset].toDouble())
                samples[offset] = out.coerceIn(-1.0, 1.0).toFloat()
                offset++
            }
        }
    }

    private companion object {
        // 1-octave bandwidth Q = 1 / (2 * sinh(ln(2)/2)) ~= 1.4142135623730951
        const val ONE_OCTAVE_Q = 1.4142135623730951
    }
}

/**
 * Real-time Media3 [BaseAudioProcessor] running our 10-band EQ across local files,
 * online streams, and HITS Radio inside [PrismPlaybackService].
 */
@UnstableApi
internal class PrismEqualizerAudioProcessor(
    private val snapshotProvider: () -> PrismEqualizerBridge.Snapshot = { PrismEqualizerBridge.snapshot() },
) : BaseAudioProcessor() {

    private var bank: EqualizerBiquadBank? = null
    private var pendingBank: EqualizerBiquadBank? = null
    private var appliedGeneration: Long = -1L

    override fun onConfigure(inputAudioFormat: AudioProcessor.AudioFormat): AudioProcessor.AudioFormat {
        val encoding = inputAudioFormat.encoding
        if (!isSupportedPcmEncoding(encoding)) {
            throw AudioProcessor.UnhandledAudioFormatException(inputAudioFormat)
        }
        if (inputAudioFormat.channelCount <= 0 || inputAudioFormat.sampleRate <= 0) {
            pendingBank = null
            return AudioProcessor.AudioFormat.NOT_SET
        }
        pendingBank = EqualizerBiquadBank(inputAudioFormat.sampleRate, inputAudioFormat.channelCount)
        return inputAudioFormat
    }

    override fun queueInput(inputBuffer: ByteBuffer) {
        val remaining = inputBuffer.remaining()
        if (remaining == 0) return

        val currentBank = bank
        val snapshot = snapshotProvider()
        if (currentBank != null && snapshot.generation != appliedGeneration) {
            currentBank.updateParameters(snapshot.enabled, snapshot.gains)
            appliedGeneration = snapshot.generation
        }

        val out = replaceOutputBuffer(remaining)
        if (currentBank == null || !currentBank.hasActiveBands) {
            out.put(inputBuffer)
            out.flip()
            return
        }

        val channels = inputAudioFormat.channelCount.coerceAtLeast(1)
        when (inputAudioFormat.encoding) {
            C.ENCODING_PCM_8BIT -> {
                val frameCount = remaining / channels
                for (frame in 0 until frameCount) {
                    for (ch in 0 until channels) {
                        val s = ((inputBuffer.get().toInt() and 0xFF) - 128) / 128.0
                        val safe = sanitizeSample(currentBank.processSample(ch, s))
                        val quantized = ((safe * 127.0).roundToInt() + 128).coerceIn(0, 255)
                        out.put(quantized.toByte())
                    }
                }
                while (inputBuffer.hasRemaining()) out.put(inputBuffer.get())
            }
            C.ENCODING_PCM_16BIT -> {
                val frameCount = (remaining / 2) / channels
                for (frame in 0 until frameCount) {
                    for (ch in 0 until channels) {
                        val s = inputBuffer.short.toDouble() / 32_768.0
                        val safe = sanitizeSample(currentBank.processSample(ch, s))
                        val quantized = (safe * 32_767.0).roundToInt().coerceIn(-32_768, 32_767)
                        out.putShort(quantized.toShort())
                    }
                }
                while (inputBuffer.hasRemaining()) out.put(inputBuffer.get())
            }
            C.ENCODING_PCM_16BIT_BIG_ENDIAN -> {
                val frameCount = (remaining / 2) / channels
                for (frame in 0 until frameCount) {
                    for (ch in 0 until channels) {
                        val hi = inputBuffer.get().toInt()
                        val lo = inputBuffer.get().toInt() and 0xFF
                        val sample = (hi shl 8) or lo
                        val s = sample.toDouble() / 32_768.0
                        val safe = sanitizeSample(currentBank.processSample(ch, s))
                        val quantized = (safe * 32_767.0).roundToInt().coerceIn(-32_768, 32_767)
                        out.put((quantized ushr 8).toByte())
                        out.put((quantized and 0xFF).toByte())
                    }
                }
                while (inputBuffer.hasRemaining()) out.put(inputBuffer.get())
            }
            C.ENCODING_PCM_24BIT -> {
                val frameCount = (remaining / 3) / channels
                for (frame in 0 until frameCount) {
                    for (ch in 0 until channels) {
                        val b0 = inputBuffer.get().toInt() and 0xFF
                        val b1 = inputBuffer.get().toInt() and 0xFF
                        val b2 = inputBuffer.get().toInt()
                        val sample = (b2 shl 16) or (b1 shl 8) or b0
                        val s = sample.toDouble() / PCM_24_SCALE
                        val safe = sanitizeSample(currentBank.processSample(ch, s))
                        val quantized = (safe * PCM_24_MAX).roundToInt().coerceIn(PCM_24_MIN_INT, PCM_24_MAX_INT)
                        out.put((quantized and 0xFF).toByte())
                        out.put(((quantized ushr 8) and 0xFF).toByte())
                        out.put(((quantized ushr 16) and 0xFF).toByte())
                    }
                }
                while (inputBuffer.hasRemaining()) out.put(inputBuffer.get())
            }
            C.ENCODING_PCM_24BIT_BIG_ENDIAN -> {
                val frameCount = (remaining / 3) / channels
                for (frame in 0 until frameCount) {
                    for (ch in 0 until channels) {
                        val b2 = inputBuffer.get().toInt()
                        val b1 = inputBuffer.get().toInt() and 0xFF
                        val b0 = inputBuffer.get().toInt() and 0xFF
                        val sample = (b2 shl 16) or (b1 shl 8) or b0
                        val s = sample.toDouble() / PCM_24_SCALE
                        val safe = sanitizeSample(currentBank.processSample(ch, s))
                        val quantized = (safe * PCM_24_MAX).roundToInt().coerceIn(PCM_24_MIN_INT, PCM_24_MAX_INT)
                        out.put(((quantized ushr 16) and 0xFF).toByte())
                        out.put(((quantized ushr 8) and 0xFF).toByte())
                        out.put((quantized and 0xFF).toByte())
                    }
                }
                while (inputBuffer.hasRemaining()) out.put(inputBuffer.get())
            }
            C.ENCODING_PCM_32BIT -> {
                val frameCount = (remaining / 4) / channels
                for (frame in 0 until frameCount) {
                    for (ch in 0 until channels) {
                        val b0 = inputBuffer.get().toInt() and 0xFF
                        val b1 = inputBuffer.get().toInt() and 0xFF
                        val b2 = inputBuffer.get().toInt() and 0xFF
                        val b3 = inputBuffer.get().toInt()
                        val sample = (b3 shl 24) or (b2 shl 16) or (b1 shl 8) or b0
                        val s = sample.toDouble() / PCM_32_SCALE
                        val safe = sanitizeSample(currentBank.processSample(ch, s))
                        val quantized = (safe * PCM_32_MAX).roundToLong()
                            .coerceIn(Int.MIN_VALUE.toLong(), Int.MAX_VALUE.toLong())
                            .toInt()
                        out.put((quantized and 0xFF).toByte())
                        out.put(((quantized ushr 8) and 0xFF).toByte())
                        out.put(((quantized ushr 16) and 0xFF).toByte())
                        out.put(((quantized ushr 24) and 0xFF).toByte())
                    }
                }
                while (inputBuffer.hasRemaining()) out.put(inputBuffer.get())
            }
            C.ENCODING_PCM_32BIT_BIG_ENDIAN -> {
                val frameCount = (remaining / 4) / channels
                for (frame in 0 until frameCount) {
                    for (ch in 0 until channels) {
                        val b3 = inputBuffer.get().toInt()
                        val b2 = inputBuffer.get().toInt() and 0xFF
                        val b1 = inputBuffer.get().toInt() and 0xFF
                        val b0 = inputBuffer.get().toInt() and 0xFF
                        val sample = (b3 shl 24) or (b2 shl 16) or (b1 shl 8) or b0
                        val s = sample.toDouble() / PCM_32_SCALE
                        val safe = sanitizeSample(currentBank.processSample(ch, s))
                        val quantized = (safe * PCM_32_MAX).roundToLong()
                            .coerceIn(Int.MIN_VALUE.toLong(), Int.MAX_VALUE.toLong())
                            .toInt()
                        out.put(((quantized ushr 24) and 0xFF).toByte())
                        out.put(((quantized ushr 16) and 0xFF).toByte())
                        out.put(((quantized ushr 8) and 0xFF).toByte())
                        out.put((quantized and 0xFF).toByte())
                    }
                }
                while (inputBuffer.hasRemaining()) out.put(inputBuffer.get())
            }
            C.ENCODING_PCM_FLOAT -> {
                val frameCount = (remaining / 4) / channels
                for (frame in 0 until frameCount) {
                    for (ch in 0 until channels) {
                        val s = inputBuffer.float.toDouble()
                        val safe = sanitizeSample(currentBank.processSample(ch, s))
                        out.putFloat(safe.toFloat())
                    }
                }
                while (inputBuffer.hasRemaining()) out.put(inputBuffer.get())
            }
            else -> out.put(inputBuffer)
        }
        out.flip()
    }

    override fun onFlush() {
        val next = pendingBank
        if (next != null) {
            bank = next
            appliedGeneration = -1L
        }
        bank?.resetState()
    }

    override fun onReset() {
        bank = null
        pendingBank = null
        appliedGeneration = -1L
    }

    private companion object {
        const val PCM_24_SCALE = 8_388_608.0
        const val PCM_24_MAX = 8_388_607.0
        const val PCM_24_MIN_INT = -8_388_608
        const val PCM_24_MAX_INT = 8_388_607
        const val PCM_32_SCALE = 2_147_483_648.0
        const val PCM_32_MAX = 2_147_483_647.0

        fun sanitizeSample(value: Double): Double =
            if (value.isFinite()) value.coerceIn(-1.0, 1.0) else 0.0

        fun isSupportedPcmEncoding(encoding: Int): Boolean = when (encoding) {
            C.ENCODING_PCM_8BIT,
            C.ENCODING_PCM_16BIT,
            C.ENCODING_PCM_16BIT_BIG_ENDIAN,
            C.ENCODING_PCM_24BIT,
            C.ENCODING_PCM_24BIT_BIG_ENDIAN,
            C.ENCODING_PCM_32BIT,
            C.ENCODING_PCM_32BIT_BIG_ENDIAN,
            C.ENCODING_PCM_FLOAT -> true
            else -> false
        }
    }
}
