package io.github.shanbei2033.prismwave.nativeapp.playback

import androidx.media3.common.C
import androidx.media3.common.util.UnstableApi
import androidx.media3.decoder.DecoderException
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * Structured decode error surfaced cleanly to Media3 [androidx.media3.decoder.SimpleDecoder]
 * when an ALAC container configuration or packet bitstream is malformed or truncated.
 */
@UnstableApi
class AlacDecoderException : DecoderException {
    constructor(message: String) : super(message)
    constructor(message: String, cause: Throwable) : super(message, cause)
}

/**
 * Target linear PCM encoding produced by [AlacDecoder.decodeFrame].
 */
enum class AlacOutputPcmEncoding(
    val media3Encoding: Int,
    val bytesPerSample: Int,
) {
    PCM_16BIT(C.ENCODING_PCM_16BIT, 2),
    PCM_24BIT(C.ENCODING_PCM_24BIT, 3),
    PCM_FLOAT(C.ENCODING_PCM_FLOAT, 4),
}

/**
 * Parsed 24-byte Apple Lossless Audio Codec (`ALACSpecificConfig`) metadata.
 *
 * Accepts all three container `initializationData` layouts produced by MP4/Matroska/QuickTime
 * extractors:
 * - 24-byte raw `ALACSpecificConfig` (Media3 `BoxParser` for mono/stereo, plus 48-byte multichannel
 *   payloads that append a 24-byte `ALACChannelLayoutInfo` immediately after the config),
 * - 28-byte FullBox `version+flags (4B)` + `ALACSpecificConfig (24B)`,
 * - 36+ byte complete `'alac'` atom `size (4B) + "alac" (4B) + version+flags (4B) + config (24B)`.
 */
@UnstableApi
data class AlacConfig(
    val frameLength: Int,
    val compatibleVersion: Int,
    val bitDepth: Int,
    val pb: Int,
    val mb: Int,
    val kb: Int,
    val numChannels: Int,
    val maxRun: Int,
    val maxFrameBytes: Int,
    val avgBitRate: Int,
    val sampleRate: Int,
) {
    companion object {
        const val CONFIG_SIZE_BYTES = 24
        const val MAX_CHANNELS = 8
        const val MAX_FRAME_LENGTH = 65_536
        const val MIN_SAMPLE_RATE = 1_000
        const val MAX_SAMPLE_RATE = 768_000

        private const val ALAC_FOURCC = 0x616C6163 // "alac"

        fun parseOrNull(initializationData: List<ByteArray>): AlacConfig? {
            for (entry in initializationData) {
                val parsed = runCatching { parse(entry) }.getOrNull()
                if (parsed != null) return parsed
            }
            return null
        }

        @Throws(AlacDecoderException::class)
        fun parse(data: ByteArray): AlacConfig {
            if (data.size < CONFIG_SIZE_BYTES) {
                throw AlacDecoderException("ALACSpecificConfig too short: ${data.size} bytes")
            }

            // Layout 1: 36+ byte full 'alac' FullBox ([size:4]["alac":4][version+flags:4][config:24][...])
            if (data.size >= 36 && readIntBE(data, 4) == ALAC_FOURCC) {
                return parseAtOffset(data, 12)
            }

            // Layout 2: 28-byte FullBox payload ([version+flags == 0:4][config:24])
            if (data.size == 28 && readIntBE(data, 0) == 0) {
                return parseAtOffset(data, 4)
            }

            // Layout 3: 24-byte raw config (or 48-byte raw config + trailing channel layout from Media3 BoxParser)
            val rawCandidate = runCatching { parseAtOffset(data, 0) }.getOrNull()
            if (rawCandidate != null) return rawCandidate

            // Fallback: >=28 bytes with leading 4-byte zero version+flags prefix + trailing data
            if (data.size >= 28 && readIntBE(data, 0) == 0) {
                return parseAtOffset(data, 4)
            }

            // Re-run at offset 0 to surface the specific validation failure message
            return parseAtOffset(data, 0)
        }

        @Throws(AlacDecoderException::class)
        private fun parseAtOffset(data: ByteArray, offset: Int): AlacConfig {
            if (offset < 0 || offset + CONFIG_SIZE_BYTES > data.size) {
                throw AlacDecoderException("ALACSpecificConfig out of bounds at offset $offset")
            }
            val frameLength = readIntBE(data, offset)
            val compatibleVersion = data[offset + 4].toInt() and 0xFF
            val bitDepth = data[offset + 5].toInt() and 0xFF
            val pb = data[offset + 6].toInt() and 0xFF
            val mb = data[offset + 7].toInt() and 0xFF
            val kb = data[offset + 8].toInt() and 0xFF
            val numChannels = data[offset + 9].toInt() and 0xFF
            val maxRun = readUShortBE(data, offset + 10)
            val maxFrameBytes = readIntBE(data, offset + 12)
            val avgBitRate = readIntBE(data, offset + 16)
            val sampleRate = readIntBE(data, offset + 20)

            if (compatibleVersion != 0) {
                throw AlacDecoderException("Unsupported ALAC compatibleVersion: $compatibleVersion")
            }
            if (bitDepth != 16 && bitDepth != 20 && bitDepth != 24 && bitDepth != 32) {
                throw AlacDecoderException("Unsupported ALAC bitDepth: $bitDepth")
            }
            if (numChannels !in 1..MAX_CHANNELS) {
                throw AlacDecoderException("Unsupported ALAC channel count: $numChannels")
            }
            if (frameLength !in 1..MAX_FRAME_LENGTH) {
                throw AlacDecoderException("Unsupported ALAC frameLength: $frameLength")
            }
            if (sampleRate !in MIN_SAMPLE_RATE..MAX_SAMPLE_RATE) {
                throw AlacDecoderException("Invalid ALAC sampleRate: $sampleRate")
            }
            if (kb !in 1..31) {
                throw AlacDecoderException("Invalid ALAC kb parameter: $kb")
            }

            return AlacConfig(
                frameLength = frameLength,
                compatibleVersion = compatibleVersion,
                bitDepth = bitDepth,
                pb = pb,
                mb = mb,
                kb = kb,
                numChannels = numChannels,
                maxRun = maxRun,
                maxFrameBytes = maxFrameBytes,
                avgBitRate = avgBitRate,
                sampleRate = sampleRate,
            )
        }

        private fun readUShortBE(data: ByteArray, offset: Int): Int =
            ((data[offset].toInt() and 0xFF) shl 8) or
                (data[offset + 1].toInt() and 0xFF)

        private fun readIntBE(data: ByteArray, offset: Int): Int =
            ((data[offset].toInt() and 0xFF) shl 24) or
                ((data[offset + 1].toInt() and 0xFF) shl 16) or
                ((data[offset + 2].toInt() and 0xFF) shl 8) or
                (data[offset + 3].toInt() and 0xFF)
    }
}

/**
 * Bounds-checked MSB-first bitstream reader for ALAC frames. Never throws [IndexOutOfBoundsException]
 * on truncated or corrupt packets; raises [AlacDecoderException] instead.
 */
@UnstableApi
internal class AlacBitReader {
    private var data: ByteArray = EMPTY_BYTES
    private var baseOffset: Int = 0
    private var bitPos: Int = 0
    private var totalBits: Int = 0

    fun reset(bytes: ByteArray, offset: Int, length: Int) {
        if (offset < 0 ||
            length < 0 ||
            length > MAX_PACKET_BYTES ||
            offset > bytes.size ||
            length > bytes.size - offset
        ) {
            throw AlacDecoderException("Invalid ALAC packet slice: offset=$offset length=$length size=${bytes.size}")
        }
        data = bytes
        baseOffset = offset
        bitPos = 0
        totalBits = length * 8
    }

    fun readBits(count: Int): Int {
        if (count == 0) return 0
        if (count !in 1..32) {
            throw AlacDecoderException("Invalid bit read count: $count")
        }
        val remaining = totalBits - bitPos
        if (count > remaining) {
            throw AlacDecoderException("Unexpected end of ALAC bitstream (needed $count bits, remaining $remaining)")
        }
        var value = 0
        var needed = count
        var pos = bitPos
        val bytes = data
        val base = baseOffset
        while (needed > 0) {
            val byteIdx = base + (pos ushr 3)
            val bitOff = pos and 7
            val avail = 8 - bitOff
            val take = if (needed < avail) needed else avail
            val shift = avail - take
            val mask = (1 shl take) - 1
            val bits = (bytes[byteIdx].toInt() ushr shift) and mask
            value = (value shl take) or bits
            pos += take
            needed -= take
        }
        bitPos = pos
        return value
    }

    fun readSignedBits(count: Int): Int {
        val raw = readBits(count)
        return signExtend(raw, count)
    }

    /**
     * Reads up to 9 consecutive `1` bits. If a terminating `0` bit is encountered before 9 ones,
     * consumes that `0` bit and returns the count `0..8`; if 9 consecutive `1` bits are read,
     * stops immediately without consuming a 10th bit and returns `9` (Rice escape prefix).
     */
    fun readUnaryOnesMax9(): Int {
        var ones = 0
        var pos = bitPos
        val limit = totalBits
        val bytes = data
        val base = baseOffset
        while (ones < 9) {
            if (pos >= limit) {
                throw AlacDecoderException("Unexpected end of ALAC bitstream while reading unary prefix")
            }
            val byteVal = bytes[base + (pos ushr 3)].toInt()
            val bit = (byteVal ushr (7 - (pos and 7))) and 1
            pos++
            if (bit == 0) {
                bitPos = pos
                return ones
            }
            ones++
        }
        bitPos = pos
        return 9
    }

    fun alignToByte() {
        val mod = bitPos and 7
        if (mod != 0) {
            val skip = 8 - mod
            if (bitPos + skip > totalBits) {
                throw AlacDecoderException("Unexpected end of ALAC bitstream while byte-aligning")
            }
            bitPos += skip
        }
    }

    fun skipBytes(byteCount: Int) {
        if (byteCount < 0) {
            throw AlacDecoderException("Negative ALAC skip length: $byteCount")
        }
        val skipBits = byteCount.toLong() * 8L
        if (bitPos.toLong() + skipBits > totalBits.toLong()) {
            throw AlacDecoderException("Unexpected end of ALAC bitstream while skipping $byteCount bytes")
        }
        bitPos += skipBits.toInt()
    }

    private companion object {
        const val MAX_PACKET_BYTES = Int.MAX_VALUE / 8
        val EMPTY_BYTES = ByteArray(0)
    }
}

/**
 * Pure-Kotlin, zero-dependency, bit-exact Apple Lossless Audio Codec (ALAC) frame decoder.
 *
 * Implements the full Apple ALAC specification (Apache 2.0 algorithm):
 * - All syntax elements (`ID_SCE`, `ID_CPE`, `ID_LFE`, `ID_DSE`, `ID_FIL`, `ID_END`),
 * - Uncompressed verbatim frames (`escapeFlag == 1`) for 16/20/24/32-bit PCM,
 * - Compressed frames (`escapeFlag == 0`) with adaptive Rice/Golomb entropy coding (`dyn_decomp`),
 *   zero-run coding (`zmode`), linear predictive filtering (`unpc_block`, orders `0`, `1..30` with
 *   exact adaptive FIR coefficient updates, `31` first-order delta, and two-stage `mode == 15`),
 *   stereo mid-side decorrelation (`unmix`), and shifted LSB `extraBits` recombination.
 *
 * Scratch buffers are pre-allocated once per [AlacConfig] so steady-state playback performs zero
 * per-frame heap allocations.
 */
@UnstableApi
class AlacDecoder(val config: AlacConfig) {
    private val bitReader = AlacBitReader()
    private val channelBuffers = Array(config.numChannels) { IntArray(config.frameLength) }
    private val residualBuffers = Array(2) { IntArray(config.frameLength) }
    private val extraBitsBuffers = Array(2) { IntArray(config.frameLength) }
    private val predModes = IntArray(2)
    private val denShifts = IntArray(2)
    private val pbFactors = IntArray(2)
    private val predOrders = IntArray(2)
    private val predCoefs = Array(2) { IntArray(32) }
    private val workingCoefs = IntArray(32)

    /** ALAC frames are self-contained intra-coded packets; reset clears transient scratch state. */
    fun reset() {
        for (buf in channelBuffers) buf.fill(0)
    }

    /** Returns the internal decoded sample buffer for [channel] from the most recent decoded frame. */
    fun channelSamples(channel: Int): IntArray = channelBuffers[channel]

    /**
     * Decodes a single ALAC access unit into [channelBuffers] in ALAC bitstream channel order
     * and returns the number of decoded samples per channel.
     */
    @Throws(AlacDecoderException::class)
    fun decodeFrameToIntChannels(
        packet: ByteArray,
        offset: Int = 0,
        length: Int = packet.size - offset,
    ): Int {
        if (length <= 0) {
            throw AlacDecoderException("Empty ALAC packet")
        }
        bitReader.reset(packet, offset, length)

        var channelIndex = 0
        var frameSamples = -1

        while (true) {
            val tag = bitReader.readBits(3)
            if (tag == ID_END) break
            when (tag) {
                ID_SCE, ID_LFE -> {
                    if (channelIndex + 1 > config.numChannels) {
                        throw AlacDecoderException("ALAC frame exceeds configured channel count (${config.numChannels})")
                    }
                    val count = decodeElement(channelCount = 1, targetChannelOffset = channelIndex)
                    frameSamples = verifySampleCount(frameSamples, count)
                    channelIndex += 1
                }
                ID_CPE -> {
                    if (channelIndex + 2 > config.numChannels) {
                        throw AlacDecoderException("ALAC CPE exceeds configured channel count (${config.numChannels})")
                    }
                    val count = decodeElement(channelCount = 2, targetChannelOffset = channelIndex)
                    frameSamples = verifySampleCount(frameSamples, count)
                    channelIndex += 2
                }
                ID_DSE -> skipDataStreamElement()
                ID_FIL -> skipFillElement()
                else -> throw AlacDecoderException("Unsupported ALAC syntax element tag: $tag")
            }
        }

        if (channelIndex != config.numChannels || frameSamples <= 0) {
            throw AlacDecoderException(
                "Incomplete ALAC frame: decoded $channelIndex/${config.numChannels} channels, samples=$frameSamples"
            )
        }
        return frameSamples
    }

    /** Decodes one ALAC frame into newly allocated interleaved signed [Int] samples (ideal for tests). */
    @Throws(AlacDecoderException::class)
    fun decodeFrameToInterleavedInts(
        packet: ByteArray,
        offset: Int = 0,
        length: Int = packet.size - offset,
    ): IntArray {
        val numSamples = decodeFrameToIntChannels(packet, offset, length)
        val channels = config.numChannels
        val out = IntArray(numSamples * channels)
        var dst = 0
        for (i in 0 until numSamples) {
            for (ch in 0 until channels) {
                out[dst++] = channelBuffers[ch][i]
            }
        }
        return out
    }

    /**
     * Decodes one ALAC access unit and packs interleaved little-endian linear PCM samples into the
     * [ByteBuffer] supplied by [targetProvider]. Returns the number of decoded samples per channel.
     */
    @Throws(AlacDecoderException::class)
    fun decodeFrame(
        packet: ByteArray,
        offset: Int,
        length: Int,
        outputEncoding: AlacOutputPcmEncoding,
        targetProvider: (Int) -> ByteBuffer,
    ): Int {
        val numSamples = decodeFrameToIntChannels(packet, offset, length)
        val channels = config.numChannels
        val byteCount = numSamples * channels * outputEncoding.bytesPerSample
        val out = targetProvider(byteCount)
        out.order(ByteOrder.LITTLE_ENDIAN)
        packInterleavedPcm(numSamples, outputEncoding, out)
        return numSamples
    }

    private fun verifySampleCount(existing: Int, current: Int): Int {
        if (existing != -1 && existing != current) {
            throw AlacDecoderException("Mismatched ALAC element sample counts: $existing vs $current")
        }
        return current
    }

    private fun skipDataStreamElement() {
        bitReader.readBits(4) // element_instance_tag
        val alignFlag = bitReader.readBits(1)
        var count = bitReader.readBits(8)
        if (count == 255) {
            count += bitReader.readBits(8)
        }
        if (alignFlag != 0) {
            bitReader.alignToByte()
        }
        bitReader.skipBytes(count)
    }

    private fun skipFillElement() {
        var count = bitReader.readBits(4)
        if (count == 15) {
            count += bitReader.readBits(8) - 1
        }
        bitReader.skipBytes(count)
    }

    private fun decodeElement(channelCount: Int, targetChannelOffset: Int): Int {
        bitReader.readBits(4) // element_instance_tag
        val unusedHeader = bitReader.readBits(12)
        if (unusedHeader != 0) {
            throw AlacDecoderException("Invalid non-zero ALAC element header bits: $unusedHeader")
        }
        val hasSize = bitReader.readBits(1)
        val bytesShifted = bitReader.readBits(2)
        val escapeFlag = bitReader.readBits(1)
        if (bytesShifted == 3) {
            throw AlacDecoderException("Invalid ALAC bytesShifted value: 3")
        }

        val numSamples = if (hasSize != 0) bitReader.readBits(32) else config.frameLength
        if (numSamples <= 0 || numSamples > config.frameLength) {
            throw AlacDecoderException("Invalid ALAC frame sample count: $numSamples (max ${config.frameLength})")
        }

        val bitDepth = config.bitDepth
        if (escapeFlag != 0) {
            // Verbatim uncompressed PCM samples (interleaved per channel in bitstream)
            for (i in 0 until numSamples) {
                for (ch in 0 until channelCount) {
                    channelBuffers[targetChannelOffset + ch][i] = bitReader.readSignedBits(bitDepth)
                }
            }
            return numSamples
        }

        val extraBits = bytesShifted * 8
        val effectiveBitDepth = bitDepth - extraBits
        if (effectiveBitDepth <= 0) {
            throw AlacDecoderException("ALAC extraBits ($extraBits) exceeds bitDepth ($bitDepth)")
        }
        val chanBits = effectiveBitDepth + (if (channelCount == 2) 1 else 0)
        if (chanBits !in 1..32) {
            throw AlacDecoderException("Unsupported ALAC channel bit width: $chanBits")
        }

        // Compressed header: mixBits + signed mixRes (present for BOTH ID_SCE/ID_LFE and ID_CPE)
        val mixBits = bitReader.readBits(8)
        val mixRes = bitReader.readSignedBits(8)
        if (mixBits > 31) {
            throw AlacDecoderException("Invalid ALAC mixBits: $mixBits")
        }

        // Per-channel predictor headers
        for (ch in 0 until channelCount) {
            predModes[ch] = bitReader.readBits(4)
            denShifts[ch] = bitReader.readBits(4)
            pbFactors[ch] = bitReader.readBits(3)
            val order = bitReader.readBits(5)
            predOrders[ch] = order
            val coefs = predCoefs[ch]
            for (j in 0 until order) {
                coefs[j] = bitReader.readSignedBits(16)
            }
        }

        // Shifted lower-order bits precede the Rice-compressed residuals (interleaved across channels)
        if (extraBits > 0) {
            for (i in 0 until numSamples) {
                for (ch in 0 until channelCount) {
                    extraBitsBuffers[ch][i] = bitReader.readBits(extraBits)
                }
            }
        }

        // Entropy decode + linear prediction per channel
        for (ch in 0 until channelCount) {
            val effectivePb = (pbFactors[ch] * config.pb) ushr 2
            val residuals = residualBuffers[ch]
            val target = channelBuffers[targetChannelOffset + ch]
            decodeRiceChannel(
                out = residuals,
                numSamples = numSamples,
                mb0 = config.mb,
                pb = effectivePb,
                kb = config.kb,
                chanBits = chanBits,
            )
            if (predModes[ch] == PRED_MODE_TWO_STAGE) {
                reconstructLinearPrediction(
                    input = residuals,
                    output = residuals,
                    numSamples = numSamples,
                    coefs = predCoefs[ch],
                    predOrder = 31,
                    chanBits = chanBits,
                    denShift = 0,
                )
            }
            reconstructLinearPrediction(
                input = residuals,
                output = target,
                numSamples = numSamples,
                coefs = predCoefs[ch],
                predOrder = predOrders[ch],
                chanBits = chanBits,
                denShift = denShifts[ch],
            )
        }

        // Stereo mid-side decorrelation + sign-extension to effectiveBitDepth
        if (channelCount == 2 && mixRes != 0) {
            val uBuf = channelBuffers[targetChannelOffset]
            val vBuf = channelBuffers[targetChannelOffset + 1]
            val mixResLong = mixRes.toLong()
            for (i in 0 until numSamples) {
                val u = uBuf[i]
                val v = vBuf[i]
                val r = u - ((v.toLong() * mixResLong) shr mixBits).toInt()
                val l = r + v
                uBuf[i] = signExtend(l, effectiveBitDepth)
                vBuf[i] = signExtend(r, effectiveBitDepth)
            }
        } else {
            for (ch in 0 until channelCount) {
                val buf = channelBuffers[targetChannelOffset + ch]
                for (i in 0 until numSamples) {
                    buf[i] = signExtend(buf[i], effectiveBitDepth)
                }
            }
        }

        // Recombine shifted LSBs for 20/24/32-bit lossless samples
        if (extraBits > 0) {
            for (ch in 0 until channelCount) {
                val buf = channelBuffers[targetChannelOffset + ch]
                val extra = extraBitsBuffers[ch]
                for (i in 0 until numSamples) {
                    buf[i] = (buf[i] shl extraBits) or extra[i]
                }
            }
        }

        return numSamples
    }

    /**
     * Exact Apple ALAC adaptive Golomb-Rice entropy decoder (`dyn_decomp` from `ag_dec.c`).
     */
    private fun decodeRiceChannel(
        out: IntArray,
        numSamples: Int,
        mb0: Int,
        pb: Int,
        kb: Int,
        chanBits: Int,
    ) {
        var mb = mb0.toLong()
        val pbLong = pb.toLong()
        var zMode = 0L
        var sampleIndex = 0

        while (sampleIndex < numSamples) {
            val mShift = (mb ushr QB_SHIFT).toInt()
            var k = lg3a(mShift)
            if (k > kb) k = kb
            val m = (1 shl k) - 1

            val n = readRiceValue(m = m, k = k, escapeBits = chanBits)
            val nDecode = n + zMode

            // ALAC zigzag mapping: 0 -> 0, 1 -> -1, 2 -> +1, 3 -> -2, 4 -> +2, ...
            val mag = ((nDecode + 1L) ushr 1).toInt()
            out[sampleIndex++] = if ((nDecode and 1L) != 0L) -mag else mag

            // Update exponential moving average of unsigned residual magnitude
            mb = pbLong * nDecode + mb - ((pbLong * mb) ushr QB_SHIFT)
            if (n > N_MAX_MEAN_CLAMP) {
                mb = N_MEAN_CLAMP_VAL
            }
            zMode = 0L

            // Zero-run decoding when mean estimate drops below threshold (mb < 128)
            if (mb < ZERO_RUN_THRESHOLD && sampleIndex < numSamples) {
                val mbInt = mb.toInt()
                var kZero = (mbInt.countLeadingZeroBits() - 24) + ((mbInt + 16) ushr 6)
                if (kZero > kb) kZero = kb
                if (kZero < 1) kZero = 1
                val mZero = (1 shl kZero) - 1
                val run = readRiceValue(m = mZero, k = kZero, escapeBits = 16).toInt()
                if (run < 0 || sampleIndex + run > numSamples) {
                    throw AlacDecoderException("ALAC zero-run overflow: run=$run at $sampleIndex/$numSamples")
                }
                for (r in 0 until run) {
                    out[sampleIndex++] = 0
                }
                if (run < 65_535) {
                    zMode = 1L
                }
                mb = 0L
            }
        }
    }

    private fun readRiceValue(m: Int, k: Int, escapeBits: Int): Long {
        val q = bitReader.readUnaryOnesMax9()
        if (q >= 9) {
            return bitReader.readBits(escapeBits).toLong() and 0xFFFF_FFFFL
        }
        if (k <= 1) {
            return q.toLong()
        }
        var r = bitReader.readBits(k - 1)
        if (r > 0) {
            val extraBit = bitReader.readBits(1)
            r = (r shl 1) + extraBit - 1
        }
        return q.toLong() * m.toLong() + r.toLong()
    }

    /**
     * Exact Apple ALAC linear prediction reconstruction (`unpc_block` from `dp_dec.c`).
     */
    private fun reconstructLinearPrediction(
        input: IntArray,
        output: IntArray,
        numSamples: Int,
        coefs: IntArray,
        predOrder: Int,
        chanBits: Int,
        denShift: Int,
    ) {
        if (numSamples <= 0) return

        if (predOrder == 0) {
            for (i in 0 until numSamples) {
                output[i] = signExtend(input[i], chanBits)
            }
            return
        }

        if (predOrder == 31) {
            var prev = signExtend(input[0], chanBits)
            output[0] = prev
            for (i in 1 until numSamples) {
                prev = signExtend(prev + input[i], chanBits)
                output[i] = prev
            }
            return
        }

        // First sample verbatim; warm up next `predOrder` samples with first-order delta
        output[0] = signExtend(input[0], chanBits)
        val warmupEnd = minOf(predOrder + 1, numSamples)
        for (i in 1 until warmupEnd) {
            output[i] = signExtend(output[i - 1] + input[i], chanBits)
        }
        if (numSamples <= predOrder + 1) return

        // Copy predictor coefficients into mutable working array for per-sample LMS-style adaptation
        for (k in 0 until predOrder) {
            workingCoefs[k] = coefs[k]
        }
        val denHalf = if (denShift > 0) 1 shl (denShift - 1) else 0

        for (i in (predOrder + 1) until numSamples) {
            val top = output[i - predOrder - 1]
            var sum = denHalf
            for (k in 0 until predOrder) {
                sum += workingCoefs[k] * (output[i - 1 - k] - top)
            }
            var residual = input[i]
            output[i] = signExtend(top + residual + (sum shr denShift), chanBits)

            // Adaptive coefficient adjustment (matches exact signed arithmetic shift of Apple dp_dec.c)
            if (residual > 0) {
                for (k in (predOrder - 1) downTo 0) {
                    val dd = top - output[i - 1 - k]
                    val sgn = signOfInt(dd)
                    workingCoefs[k] = (workingCoefs[k] - sgn).toShort().toInt()
                    residual -= ((dd * sgn) shr denShift) * (predOrder - k)
                    if (residual <= 0) break
                }
            } else if (residual < 0) {
                for (k in (predOrder - 1) downTo 0) {
                    val dd = top - output[i - 1 - k]
                    val sgn = -signOfInt(dd)
                    workingCoefs[k] = (workingCoefs[k] - sgn).toShort().toInt()
                    residual -= ((dd * sgn) shr denShift) * (predOrder - k)
                    if (residual >= 0) break
                }
            }
        }
    }

    private fun packInterleavedPcm(
        numSamples: Int,
        outputEncoding: AlacOutputPcmEncoding,
        out: ByteBuffer,
    ) {
        val channels = config.numChannels
        val bitDepth = config.bitDepth
        when (outputEncoding) {
            AlacOutputPcmEncoding.PCM_16BIT -> {
                val downShift = bitDepth - 16
                for (i in 0 until numSamples) {
                    for (ch in 0 until channels) {
                        val sample = channelBuffers[ch][i]
                        val s16 = if (downShift == 0) sample else (sample shr downShift)
                        out.putShort(s16.coerceIn(-32_768, 32_767).toShort())
                    }
                }
            }
            AlacOutputPcmEncoding.PCM_24BIT -> {
                for (i in 0 until numSamples) {
                    for (ch in 0 until channels) {
                        val sample = channelBuffers[ch][i]
                        val s24 = when (bitDepth) {
                            16 -> sample shl 8
                            20 -> sample shl 4
                            24 -> sample
                            else -> sample shr 8
                        }
                        out.put((s24 and 0xFF).toByte())
                        out.put(((s24 ushr 8) and 0xFF).toByte())
                        out.put(((s24 ushr 16) and 0xFF).toByte())
                    }
                }
            }
            AlacOutputPcmEncoding.PCM_FLOAT -> {
                when (bitDepth) {
                    16 -> {
                        val scale = 1.0f / 32_768.0f
                        for (i in 0 until numSamples) {
                            for (ch in 0 until channels) {
                                out.putFloat(channelBuffers[ch][i] * scale)
                            }
                        }
                    }
                    20 -> {
                        val scale = 1.0f / 524_288.0f
                        for (i in 0 until numSamples) {
                            for (ch in 0 until channels) {
                                out.putFloat(channelBuffers[ch][i] * scale)
                            }
                        }
                    }
                    24 -> {
                        // IEEE 754 float has a 24-bit significand: power-of-2 scaling is 100% lossless!
                        val scale = 1.0f / 8_388_608.0f
                        for (i in 0 until numSamples) {
                            for (ch in 0 until channels) {
                                out.putFloat(channelBuffers[ch][i] * scale)
                            }
                        }
                    }
                    else -> {
                        val scale = 1.0 / 2_147_483_648.0
                        for (i in 0 until numSamples) {
                            for (ch in 0 until channels) {
                                out.putFloat((channelBuffers[ch][i].toDouble() * scale).toFloat())
                            }
                        }
                    }
                }
            }
        }
    }

    companion object {
        internal const val ID_SCE = 0
        internal const val ID_CPE = 1
        internal const val ID_CCE = 2
        internal const val ID_LFE = 3
        internal const val ID_DSE = 4
        internal const val ID_PCE = 5
        internal const val ID_FIL = 6
        internal const val ID_END = 7

        private const val PRED_MODE_TWO_STAGE = 15
        private const val QB_SHIFT = 9
        private const val N_MAX_MEAN_CLAMP = 0xFFFFL
        private const val N_MEAN_CLAMP_VAL = 0xFFFFL
        private const val ZERO_RUN_THRESHOLD = 128L

        /**
         * Maps ALAC bitstream channel layout (MPEG/AAC order) to Android AudioTrack output order.
         * Returns `null` for 1ch/2ch (already identical).
         */
        fun androidChannelMap(numChannels: Int): IntArray? = when (numChannels) {
            3 -> intArrayOf(1, 2, 0)
            4 -> intArrayOf(1, 2, 0, 3)
            5 -> intArrayOf(1, 2, 0, 3, 4)
            6 -> intArrayOf(1, 2, 0, 5, 3, 4)
            7 -> intArrayOf(1, 2, 0, 6, 3, 4, 5)
            8 -> intArrayOf(1, 2, 0, 7, 5, 6, 3, 4)
            else -> null
        }
    }
}

private fun lg3a(x: Int): Int = 31 - (x + 3).countLeadingZeroBits()

private fun signOfInt(v: Int): Int = if (v > 0) 1 else if (v < 0) -1 else 0

internal fun signExtend(value: Int, bits: Int): Int {
    if (bits >= 32) return value
    val shift = 32 - bits
    return (value shl shift) shr shift
}
