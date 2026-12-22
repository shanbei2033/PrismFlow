package io.github.shanbei2033.prismwave.nativeapp.playback

import androidx.annotation.OptIn
import androidx.media3.common.Tracks
import androidx.media3.common.util.UnstableApi
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.PI
import kotlin.math.roundToInt
import kotlin.math.sin
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

@OptIn(UnstableApi::class)
class AlacDecoderTest {

    @Test
    fun parsesAllThreeContainerAlacSpecificConfigLayoutsAndRejectsInvalidConfigs() {
        val raw24 = buildAlacConfigBytes(
            frameLength = 4096,
            bitDepth = 24,
            numChannels = 2,
            sampleRate = 96_000,
            maxRun = 255,
        )
        assertEquals(24, raw24.size)

        // 1) Raw 24-byte ALACSpecificConfig (Media3 BoxParser for mono/stereo)
        val parsed24 = AlacConfig.parse(raw24)
        assertEquals(4096, parsed24.frameLength)
        assertEquals(24, parsed24.bitDepth)
        assertEquals(2, parsed24.numChannels)
        assertEquals(96_000, parsed24.sampleRate)
        assertEquals(40, parsed24.pb)
        assertEquals(10, parsed24.mb)
        assertEquals(14, parsed24.kb)
        assertEquals(255, parsed24.maxRun)

        // 2) 28-byte version+flags(4B) + ALACSpecificConfig(24B)
        val prefixed28 = ByteArray(28).apply {
            raw24.copyInto(this, destinationOffset = 4)
        }
        assertEquals(parsed24, AlacConfig.parse(prefixed28))

        // 3) 36-byte full 'alac' FullBox (size + "alac" + version+flags + 24B config)
        val fullBox36 = ByteArray(36).apply {
            this[3] = 36
            this[4] = 'a'.code.toByte()
            this[5] = 'l'.code.toByte()
            this[6] = 'a'.code.toByte()
            this[7] = 'c'.code.toByte()
            raw24.copyInto(this, destinationOffset = 12)
        }
        assertEquals(parsed24, AlacConfig.parse(fullBox36))

        // 4) 48-byte multichannel payload (24B config + 24B trailing ALACChannelLayoutInfo)
        val multi48 = ByteArray(48).apply {
            raw24.copyInto(this, destinationOffset = 0)
            this[27] = 24
            this[28] = 'c'.code.toByte()
            this[29] = 'h'.code.toByte()
            this[30] = 'a'.code.toByte()
            this[31] = 'n'.code.toByte()
        }
        assertEquals(parsed24, AlacConfig.parse(multi48))

        // 5) FFmpeg writes maxRun = 0 in ALACSpecificConfig: must be accepted cleanly
        val ffmpegConfig = buildAlacConfigBytes(frameLength = 4096, bitDepth = 16, numChannels = 2, sampleRate = 44_100, maxRun = 0)
        assertEquals(0, AlacConfig.parse(ffmpegConfig).maxRun)

        // 6) parseOrNull skips bad leading entries and finds valid entry
        assertEquals(parsed24, AlacConfig.parseOrNull(listOf(ByteArray(4), fullBox36)))
        assertNull(AlacConfig.parseOrNull(listOf(ByteArray(10))))

        // 7) Invalid configs throw AlacDecoderException
        assertThrowsAlac { AlacConfig.parse(ByteArray(23)) }
        val badVersion = raw24.copyOf().apply { this[4] = 1 }
        assertThrowsAlac { AlacConfig.parse(badVersion) }
        val badDepth = raw24.copyOf().apply { this[5] = 12 }
        assertThrowsAlac { AlacConfig.parse(badDepth) }
        val badChannels = raw24.copyOf().apply { this[9] = 9 }
        assertThrowsAlac { AlacConfig.parse(badChannels) }
        val badRate = raw24.copyOf().apply {
            this[20] = 0; this[21] = 0; this[22] = 0; this[23] = 0
        }
        assertThrowsAlac { AlacConfig.parse(badRate) }

        // 8) Resource/OOM guards: frameLength capped at 65_536, sampleRate bounded in 1_000..768_000
        assertEquals(65_536, AlacConfig.parse(buildAlacConfigBytes(frameLength = 65_536, bitDepth = 16, numChannels = 2, sampleRate = 768_000)).frameLength)
        assertThrowsAlac { AlacConfig.parse(buildAlacConfigBytes(frameLength = 65_537, bitDepth = 16, numChannels = 8, sampleRate = 48_000)) }
        assertThrowsAlac { AlacConfig.parse(buildAlacConfigBytes(frameLength = 4096, bitDepth = 16, numChannels = 2, sampleRate = 999)) }
        assertThrowsAlac { AlacConfig.parse(buildAlacConfigBytes(frameLength = 4096, bitDepth = 16, numChannels = 2, sampleRate = 768_001)) }

        // 9) AlacBitReader length overflow guard (length > Int.MAX_VALUE / 8)
        assertThrowsAlac { AlacBitReader().reset(ByteArray(0), 0, Int.MAX_VALUE / 8 + 1) }
    }

    @Test
    fun decodesUncompressedVerbatim16BitMono16BitStereoAnd24BitStereoBitExactly() {
        // 16-bit mono verbatim including full int16 extremes
        val monoConfig = AlacConfig.parse(buildAlacConfigBytes(frameLength = 16, bitDepth = 16, numChannels = 1, sampleRate = 44_100))
        val monoSamples = intArrayOf(0, 1, -1, 32_767, -32_768, 12_345, -23_456, 42, -99, 1024, -1024, 30_000, -30_000, 7, -7, 0)
        val monoPacket = encodeUncompressedFrame(monoConfig, arrayOf(monoSamples), partial = false)
        val monoDecoder = AlacDecoder(monoConfig)
        assertArrayEquals(monoSamples, monoDecoder.decodeFrameToInterleavedInts(monoPacket))

        // 16-bit stereo verbatim
        val stereo16Config = AlacConfig.parse(buildAlacConfigBytes(frameLength = 8, bitDepth = 16, numChannels = 2, sampleRate = 48_000))
        val left16 = intArrayOf(-32_768, -100, 0, 100, 32_767, 12_345, -12_345, 512)
        val right16 = intArrayOf(32_767, 200, -1, -200, -32_768, -9_876, 9_876, -512)
        val stereo16Packet = encodeUncompressedFrame(stereo16Config, arrayOf(left16, right16), partial = false)
        val stereo16Decoder = AlacDecoder(stereo16Config)
        val expectedStereo16 = interleave(left16, right16)
        assertArrayEquals(expectedStereo16, stereo16Decoder.decodeFrameToInterleavedInts(stereo16Packet))

        // Verify PCM_16BIT little-endian packing
        var pcm16Buf = ByteBuffer.allocate(0)
        val decodedCount16 = stereo16Decoder.decodeFrame(
            packet = stereo16Packet,
            offset = 0,
            length = stereo16Packet.size,
            outputEncoding = AlacOutputPcmEncoding.PCM_16BIT,
        ) { size -> ByteBuffer.allocate(size).order(ByteOrder.LITTLE_ENDIAN).also { pcm16Buf = it } }
        assertEquals(8, decodedCount16)
        pcm16Buf.flip()
        assertEquals(8 * 2 * 2, pcm16Buf.remaining())
        for (sample in expectedStereo16) {
            assertEquals(sample, pcm16Buf.short.toInt())
        }

        // 24-bit stereo verbatim including full int24 extremes -> verify BOTH PCM_24BIT and lossless PCM_FLOAT
        val stereo24Config = AlacConfig.parse(buildAlacConfigBytes(frameLength = 6, bitDepth = 24, numChannels = 2, sampleRate = 96_000))
        val left24 = intArrayOf(-8_388_608, -1, 0, 1, 8_388_607, 4_194_303)
        val right24 = intArrayOf(8_388_607, 256, -256, 1_234_567, -7_654_321, -8_388_608)
        val stereo24Packet = encodeUncompressedFrame(stereo24Config, arrayOf(left24, right24), partial = false)
        val stereo24Decoder = AlacDecoder(stereo24Config)
        val expectedStereo24 = interleave(left24, right24)
        assertArrayEquals(expectedStereo24, stereo24Decoder.decodeFrameToInterleavedInts(stereo24Packet))

        var pcm24Buf = ByteBuffer.allocate(0)
        stereo24Decoder.decodeFrame(stereo24Packet, 0, stereo24Packet.size, AlacOutputPcmEncoding.PCM_24BIT) { size ->
            ByteBuffer.allocate(size).order(ByteOrder.LITTLE_ENDIAN).also { pcm24Buf = it }
        }
        pcm24Buf.flip()
        assertEquals(6 * 2 * 3, pcm24Buf.remaining())
        for (expected in expectedStereo24) {
            val b0 = pcm24Buf.get().toInt() and 0xFF
            val b1 = pcm24Buf.get().toInt() and 0xFF
            val b2 = pcm24Buf.get().toInt()
            val unpacked = (b2 shl 16) or (b1 shl 8) or b0
            assertEquals(expected, unpacked)
        }

        // IEEE 754 float has exact 24-bit significand: every 24-bit signed int round-trips with 0 LSB error!
        var floatBuf = ByteBuffer.allocate(0)
        stereo24Decoder.decodeFrame(stereo24Packet, 0, stereo24Packet.size, AlacOutputPcmEncoding.PCM_FLOAT) { size ->
            ByteBuffer.allocate(size).order(ByteOrder.LITTLE_ENDIAN).also { floatBuf = it }
        }
        floatBuf.flip()
        assertEquals(6 * 2 * 4, floatBuf.remaining())
        for (expected in expectedStereo24) {
            val f = floatBuf.float
            assertEquals(expected, (f * 8_388_608.0f).toInt())
        }
    }

    @Test
    fun decodesCompressedRiceAndLinearPredictorsOrders0And31AndAdaptiveFirAndStereoMidSideBitExactly() {
        val sampleCount = 256
        val left = IntArray(sampleCount) { i ->
            (18_000.0 * sin(2.0 * PI * 440.0 * i / 44_100.0) +
                6_000.0 * sin(2.0 * PI * 1_760.0 * i / 44_100.0)).roundToInt()
        }
        val right = IntArray(sampleCount) { i ->
            (14_000.0 * sin(2.0 * PI * 440.0 * i / 44_100.0 + 0.25) -
                5_000.0 * sin(2.0 * PI * 1_320.0 * i / 44_100.0)).roundToInt()
        }

        val monoConfig = AlacConfig.parse(buildAlacConfigBytes(frameLength = sampleCount, bitDepth = 16, numChannels = 1, sampleRate = 44_100))
        val monoDecoder = AlacDecoder(monoConfig)

        // 1) predOrder == 0 (direct residuals)
        val pktOrder0 = encodeCompressedFrame(
            config = monoConfig,
            channels = arrayOf(left),
            mixBits = 0,
            mixRes = 0,
            predModes = intArrayOf(0),
            denShifts = intArrayOf(0),
            pbFactors = intArrayOf(4),
            predOrders = intArrayOf(0),
            coefs = arrayOf(IntArray(0)),
            bytesShifted = 0,
        )
        assertArrayEquals(left, monoDecoder.decodeFrameToInterleavedInts(pktOrder0))

        // 2) predOrder == 31 (first-order delta)
        val pktOrder31 = encodeCompressedFrame(
            config = monoConfig,
            channels = arrayOf(left),
            mixBits = 0,
            mixRes = 0,
            predModes = intArrayOf(0),
            denShifts = intArrayOf(0),
            pbFactors = intArrayOf(4),
            predOrders = intArrayOf(31),
            coefs = arrayOf(IntArray(31)),
            bytesShifted = 0,
        )
        assertArrayEquals(left, monoDecoder.decodeFrameToInterleavedInts(pktOrder31))

        // 3) predOrder == 4 adaptive FIR (triggers positive & negative residual coefficient adaptation!)
        val firCoefs = intArrayOf(190, -80, 32, -14)
        val pktFir4 = encodeCompressedFrame(
            config = monoConfig,
            channels = arrayOf(left),
            mixBits = 0,
            mixRes = 0,
            predModes = intArrayOf(0),
            denShifts = intArrayOf(7),
            pbFactors = intArrayOf(4),
            predOrders = intArrayOf(4),
            coefs = arrayOf(firCoefs),
            bytesShifted = 0,
        )
        assertArrayEquals(left, monoDecoder.decodeFrameToInterleavedInts(pktFir4))

        // 4) Stereo mid-side decorrelation with mixBits = 2, mixRes = 1 and mixRes = 3, + adaptive FIR
        val stereoConfig = AlacConfig.parse(buildAlacConfigBytes(frameLength = sampleCount, bitDepth = 16, numChannels = 2, sampleRate = 44_100))
        val stereoDecoder = AlacDecoder(stereoConfig)
        val expectedInterleaved = interleave(left, right)
        for ((mixBits, mixRes) in listOf(0 to 0, 2 to 1, 2 to 3)) {
            val pktStereo = encodeCompressedFrame(
                config = stereoConfig,
                channels = arrayOf(left, right),
                mixBits = mixBits,
                mixRes = mixRes,
                predModes = intArrayOf(0, 0),
                denShifts = intArrayOf(7, 7),
                pbFactors = intArrayOf(4, 4),
                predOrders = intArrayOf(4, 4),
                coefs = arrayOf(firCoefs, intArrayOf(180, -64, 24, -12)),
                bytesShifted = 0,
            )
            assertArrayEquals(
                "Stereo round-trip failed for mixBits=$mixBits mixRes=$mixRes",
                expectedInterleaved,
                stereoDecoder.decodeFrameToInterleavedInts(pktStereo),
            )
        }

        // 5) Compressed 24-bit stereo with bytesShifted = 1 (8 extra LSB bits) + mid-side + zero-run silence stretch!
        val config24 = AlacConfig.parse(buildAlacConfigBytes(frameLength = sampleCount, bitDepth = 24, numChannels = 2, sampleRate = 48_000))
        val left24 = IntArray(sampleCount) { i ->
            if (i in 40..139) 0 else ((left[i] shl 8) or ((i * 37) and 0xFF))
        }
        val right24 = IntArray(sampleCount) { i ->
            if (i in 40..139) 0 else ((right[i] shl 8) or ((i * 53) and 0xFF))
        }
        val pkt24 = encodeCompressedFrame(
            config = config24,
            channels = arrayOf(left24, right24),
            mixBits = 2,
            mixRes = 2,
            predModes = intArrayOf(0, 0),
            denShifts = intArrayOf(7, 7),
            pbFactors = intArrayOf(4, 4),
            predOrders = intArrayOf(4, 4),
            coefs = arrayOf(firCoefs, firCoefs),
            bytesShifted = 1,
        )
        assertArrayEquals(interleave(left24, right24), AlacDecoder(config24).decodeFrameToInterleavedInts(pkt24))
    }

    @Test
    fun decodesRealFfmpegEncodedStereo16BitAlacFrameWithZeroLsbError() {
        // Real 16-bit 44.1 kHz stereo ALAC frame produced by FFmpeg (64 stereo frames = 128 samples,
        // partial frame, mixBits=0, mixRes=2, order-6 adaptive FIR on both channels).
        val configBytes = hexToBytes("000010000010280a0e02000000004004001588800000ac44")
        val packetBytes = hexToBytes(
            "200010000000803e020d0c016ffe580137ff3a005dffee0d0c017dfe340159ff22006dffe9ff12e93f8e92c0" +
                "520aac092e3c92a9f4793428080402c5841211da918ac1286098a05010d2630bd4483ca08b9c9d90b56a586" +
                "b6572e5932683b3af875c30e46e0b497727ff12e9ffc36f9fa55fbdef84abe44a780dc20011c310020a42a" +
                "85702c10e094010da3813e120860c0a24188209170087a052704c5c29048a1e99af810390050c920e1451c" +
                "56dbc28520d1c5fe3a54db4e0"
        )
        val expectedPcm = intArrayOf(
            0, 4842, 3264, 4588, 6397, 4354, 9273, 4178, 11785, 4096, 13846, 4138, 15396, 4330, 16406, 4691,
            16880, 5231, 16852, 5956, 16386, 6862, 15572, 7936, 14517, 9159, 13341, 10506, 12169, 11943, 11123, 13432,
            10312, 14934, 9828, 16405, 9737, 17799, 10080, 19074, 10862, 20188, 12060, 21104, 13619, 21788, 15457, 22214,
            17472, 22363, 19544, 22223, 21546, 21790, 23351, 21069, 24839, 20073, 25906, 18824, 26471, 17350, 26477, 15685,
            25901, 13868, 24750, 11943, 23063, 9955, 20910, 7951, 18384, 5976, 15601, 4073, 12686, 2284, 9771, 641,
            6984, -826, 4443, -2095, 2248, -3153, 473, -3994, -834, -4619, -1658, -5038, -2015, -5269, -1952, -5336,
            -1544, -5269, -887, -5101, -93, -4870, 714, -4616, 1413, -4378, 1887, -4194, 2036, -4100, 1779, -4126,
            1064, -4300, -134, -4641, -1805, -5160, -3911, -5865, -6381, -6750, -9122, -7806, -12018, -9014, -14945, -10347,
        )

        val config = AlacConfig.parse(configBytes)
        val decoded = AlacDecoder(config).decodeFrameToInterleavedInts(packetBytes)
        assertArrayEquals(expectedPcm, decoded)
    }

    @Test
    fun skipsDseAndFilElementsCleanlyAndHandlesMultichannelAndPartialFrames() {
        val config = AlacConfig.parse(buildAlacConfigBytes(frameLength = 64, bitDepth = 16, numChannels = 2, sampleRate = 48_000))
        val left = IntArray(12) { it * 500 - 2500 }
        val right = IntArray(12) { 2500 - it * 400 }

        val w = AlacTestBitWriter()
        // 1) DSE (unaligned, short count = 3 bytes)
        w.writeBits(AlacDecoder.ID_DSE, 3)
        w.writeBits(0, 4) // tag
        w.writeBits(0, 1) // alignFlag = 0
        w.writeBits(3, 8) // 3 payload bytes
        w.writeBits(0xAA, 8); w.writeBits(0xBB, 8); w.writeBits(0xCC, 8)

        // 2) DSE (byte-aligned, extended count = 255 + 2 = 257 bytes)
        w.writeBits(AlacDecoder.ID_DSE, 3)
        w.writeBits(1, 4) // tag
        w.writeBits(1, 1) // alignFlag = 1
        w.writeBits(255, 8) // triggers extra 8-bit count
        w.writeBits(2, 8) // total = 257 bytes
        w.alignToByte()
        repeat(257) { w.writeBits(0x55, 8) }

        // 3) FIL (short count = 4 bytes)
        w.writeBits(AlacDecoder.ID_FIL, 3)
        w.writeBits(4, 4)
        repeat(4) { w.writeBits(0x11, 8) }

        // 4) FIL (extended count = 15 + 5 - 1 = 19 bytes)
        w.writeBits(AlacDecoder.ID_FIL, 3)
        w.writeBits(15, 4)
        w.writeBits(5, 8)
        repeat(19) { w.writeBits(0x22, 8) }

        // 5) Actual partial CPE verbatim payload (12 samples < frameLength 64)
        writeUncompressedElement(w, AlacDecoder.ID_CPE, 16, arrayOf(left, right), partial = true)
        w.writeBits(AlacDecoder.ID_END, 3)

        val decoded = AlacDecoder(config).decodeFrameToInterleavedInts(w.toByteArray())
        assertArrayEquals(interleave(left, right), decoded)

        // Multichannel 5.1 (ID_SCE + ID_CPE + ID_CPE + ID_LFE) + Android AudioTrack channel map
        val config51 = AlacConfig.parse(buildAlacConfigBytes(frameLength = 8, bitDepth = 16, numChannels = 6, sampleRate = 48_000))
        val chs = Array(6) { ch -> IntArray(4) { i -> (ch + 1) * 1000 + i } }
        val w51 = AlacTestBitWriter()
        writeUncompressedElement(w51, AlacDecoder.ID_SCE, 16, arrayOf(chs[0]), partial = true)
        writeUncompressedElement(w51, AlacDecoder.ID_CPE, 16, arrayOf(chs[1], chs[2]), partial = true)
        writeUncompressedElement(w51, AlacDecoder.ID_CPE, 16, arrayOf(chs[3], chs[4]), partial = true)
        writeUncompressedElement(w51, AlacDecoder.ID_LFE, 16, arrayOf(chs[5]), partial = true)
        w51.writeBits(AlacDecoder.ID_END, 3)

        val dec51 = AlacDecoder(config51).decodeFrameToInterleavedInts(w51.toByteArray())
        assertEquals(4 * 6, dec51.size)
        for (i in 0 until 4) {
            for (ch in 0 until 6) {
                assertEquals(chs[ch][i], dec51[i * 6 + ch])
            }
        }
        assertArrayEquals(intArrayOf(1, 2, 0, 5, 3, 4), AlacDecoder.androidChannelMap(6))
        assertArrayEquals(intArrayOf(1, 2, 0, 6, 3, 4, 5), AlacDecoder.androidChannelMap(7))
        assertArrayEquals(intArrayOf(1, 2, 0, 7, 5, 6, 3, 4), AlacDecoder.androidChannelMap(8))
        assertNull(AlacDecoder.androidChannelMap(2))
    }

    @Test
    fun malformedAndTruncatedPacketsThrowAlacDecoderExceptionSafely() {
        val config = AlacConfig.parse(buildAlacConfigBytes(frameLength = 64, bitDepth = 16, numChannels = 2, sampleRate = 44_100))
        val decoder = AlacDecoder(config)

        // Empty packet
        assertThrowsAlac { decoder.decodeFrameToInterleavedInts(ByteArray(0)) }

        // Only ID_END (0 decoded channels != 2)
        assertThrowsAlac { decoder.decodeFrameToInterleavedInts(byteArrayOf(0xE0.toByte())) }

        // Unsupported element tag ID_CCE (2)
        assertThrowsAlac { decoder.decodeFrameToInterleavedInts(byteArrayOf(0x40, 0x00, 0x00)) }

        // Non-zero unused 12-bit header
        val badHeader = AlacTestBitWriter().apply {
            writeBits(AlacDecoder.ID_CPE, 3)
            writeBits(0, 4)
            writeBits(1, 12) // invalid non-zero!
            writeBits(0, 4)
        }.toByteArray()
        assertThrowsAlac { decoder.decodeFrameToInterleavedInts(badHeader) }

        // Invalid bytesShifted == 3
        val badShift = AlacTestBitWriter().apply {
            writeBits(AlacDecoder.ID_CPE, 3)
            writeBits(0, 4)
            writeBits(0, 12)
            writeBits(0, 1)
            writeBits(3, 2) // invalid!
            writeBits(0, 1)
        }.toByteArray()
        assertThrowsAlac { decoder.decodeFrameToInterleavedInts(badShift) }

        // Truncated valid compressed packet at EVERY byte boundary must throw AlacDecoderException (never OOB/NPE)
        val validSamples = Array(2) { ch -> IntArray(32) { i -> (i + 1) * (if (ch == 0) 123 else -97) } }
        val fullPacket = encodeCompressedFrame(
            config = config,
            channels = validSamples,
            mixBits = 0,
            mixRes = 0,
            predModes = intArrayOf(0, 0),
            denShifts = intArrayOf(7, 7),
            pbFactors = intArrayOf(4, 4),
            predOrders = intArrayOf(4, 4),
            coefs = arrayOf(intArrayOf(128, 0, 0, 0), intArrayOf(128, 0, 0, 0)),
            bytesShifted = 0,
            partial = true,
        )
        for (truncLen in 1 until fullPacket.size) {
            assertThrowsAlac("Expected AlacDecoderException for truncation length $truncLen") {
                decoder.decodeFrameToInterleavedInts(fullPacket.copyOf(truncLen))
            }
        }
    }

    @Test
    fun media3SimpleDecoderWrapperHandlesDecodeFlushAndErrorsCleanly() {
        val config = AlacConfig.parse(buildAlacConfigBytes(frameLength = 16, bitDepth = 16, numChannels = 2, sampleRate = 48_000))
        val left = IntArray(16) { it * 1000 - 8000 }
        val right = IntArray(16) { 8000 - it * 1000 }
        val packet = encodeUncompressedFrame(config, arrayOf(left, right), partial = false)

        val decoder = AlacMedia3Decoder(config, AlacOutputPcmEncoding.PCM_16BIT)
        try {
            assertEquals("PrismAlacDecoder", decoder.name)

            val input = decoder.dequeueInputBuffer()!!
            input.ensureSpaceForWrite(packet.size)
            input.data!!.put(packet)
            input.timeUs = 123_456L
            input.flip()
            decoder.queueInputBuffer(input)

            var output = decoder.dequeueOutputBuffer()
            val deadline = System.nanoTime() + 2_000_000_000L
            while (output == null && System.nanoTime() < deadline) {
                Thread.sleep(5)
                output = decoder.dequeueOutputBuffer()
            }
            assertNotNull("Expected decoded output buffer from AlacMedia3Decoder", output)
            val outBuf = output!!
            assertEquals(123_456L, outBuf.timeUs)
            val data = outBuf.data!!
            assertEquals(16 * 2 * 2, data.remaining())
            val expected = interleave(left, right)
            for (s in expected) {
                assertEquals(s, data.short.toInt())
            }
            outBuf.release()

            // Flush & decode again cleanly (simulates seeking)
            decoder.flush()
            val input2 = decoder.dequeueInputBuffer()!!
            input2.ensureSpaceForWrite(packet.size)
            input2.data!!.put(packet)
            input2.timeUs = 500_000L
            input2.flip()
            decoder.queueInputBuffer(input2)

            var output2 = decoder.dequeueOutputBuffer()
            val deadline2 = System.nanoTime() + 2_000_000_000L
            while (output2 == null && System.nanoTime() < deadline2) {
                Thread.sleep(5)
                output2 = decoder.dequeueOutputBuffer()
            }
            assertNotNull(output2)
            assertEquals(500_000L, output2!!.timeUs)
            assertEquals(16 * 2 * 2, output2.data!!.remaining())
            output2.release()
        } finally {
            decoder.release()
        }
    }

    @Test
    fun decodesTwoStagePredictionMode15And20Bit32BitVerbatimLosslessly() {
        val sampleCount = 64
        val monoConfig = AlacConfig.parse(buildAlacConfigBytes(frameLength = sampleCount, bitDepth = 16, numChannels = 1, sampleRate = 44_100))
        val signal = IntArray(sampleCount) { i ->
            (10_000.0 * sin(2.0 * PI * 300.0 * i / 44_100.0)).roundToInt()
        }
        val coefs = intArrayOf(128, -32)
        // Encode two-stage mode 15: first forward LPC with coefs, then forward delta (inverse of decoder's delta-first then LPC)
        val afterFir = pcBlock(signal, coefs, predOrder = 2, chanBits = 16, denShift = 7)
        val residuals = pcBlock(afterFir, IntArray(0), predOrder = 31, chanBits = 16, denShift = 0)
        val w = AlacTestBitWriter()
        w.writeBits(AlacDecoder.ID_SCE, 3)
        w.writeBits(0, 4)
        w.writeBits(0, 12)
        w.writeBits(0, 1)
        w.writeBits(0, 2)
        w.writeBits(0, 1)
        w.writeBits(0, 8) // mixBits
        w.writeBits(0, 8) // mixRes
        w.writeBits(15, 4) // mode == 15 (two-stage)
        w.writeBits(7, 4) // denShift
        w.writeBits(4, 3) // pbFactor
        w.writeBits(2, 5) // predOrder
        for (c in coefs) w.writeBits(c and 0xFFFF, 16)
        dynComp(w, residuals, monoConfig.mb, (4 * monoConfig.pb) ushr 2, monoConfig.kb, 16)
        w.writeBits(AlacDecoder.ID_END, 3)
        assertArrayEquals(signal, AlacDecoder(monoConfig).decodeFrameToInterleavedInts(w.toByteArray()))

        // 20-bit verbatim -> PCM_FLOAT exact lossless round-trip
        val cfg20 = AlacConfig.parse(buildAlacConfigBytes(frameLength = 4, bitDepth = 20, numChannels = 1, sampleRate = 48_000))
        val s20 = intArrayOf(-524_288, -1, 0, 524_287)
        val pkt20 = encodeUncompressedFrame(cfg20, arrayOf(s20), partial = false)
        var f20 = ByteBuffer.allocate(0)
        AlacDecoder(cfg20).decodeFrame(pkt20, 0, pkt20.size, AlacOutputPcmEncoding.PCM_FLOAT) { size ->
            ByteBuffer.allocate(size).order(ByteOrder.LITTLE_ENDIAN).also { f20 = it }
        }
        f20.flip()
        for (expected in s20) {
            assertEquals(expected, (f20.float * 524_288.0f).toInt())
        }

        // 32-bit verbatim -> exact IntArray decode
        val cfg32 = AlacConfig.parse(buildAlacConfigBytes(frameLength = 4, bitDepth = 32, numChannels = 1, sampleRate = 48_000))
        val s32 = intArrayOf(Int.MIN_VALUE, -123_456_789, 0, Int.MAX_VALUE)
        val pkt32 = encodeUncompressedFrame(cfg32, arrayOf(s32), partial = false)
        assertArrayEquals(s32, AlacDecoder(cfg32).decodeFrameToInterleavedInts(pkt32))
    }

    @Test
    fun hasOnlyUnsupportedAudioTracksDetectsSilentUnsupportedAudioCondition() {
        // Empty Tracks -> false (no audio groups)
        assertFalse(hasOnlyUnsupportedAudioTracks(Tracks.EMPTY))
        assertFalse(hasOnlyUnsupportedAudioTrackStates(emptyList()))

        // Only unsupported audio track(s) -> true (silent playback condition!)
        assertTrue(hasOnlyUnsupportedAudioTrackStates(listOf(false)))
        assertTrue(hasOnlyUnsupportedAudioTrackStates(listOf(false, false)))

        // At least one supported audio track -> false (playable track exists!)
        assertFalse(hasOnlyUnsupportedAudioTrackStates(listOf(true)))
        assertFalse(hasOnlyUnsupportedAudioTrackStates(listOf(false, true)))
        assertFalse(hasOnlyUnsupportedAudioTrackStates(listOf(true, false)))
    }

    // ---- Test ALAC Encoder & Bitstream Helpers ----

    private fun buildAlacConfigBytes(
        frameLength: Int,
        bitDepth: Int,
        numChannels: Int,
        sampleRate: Int,
        pb: Int = 40,
        mb: Int = 10,
        kb: Int = 14,
        maxRun: Int = 255,
    ): ByteArray = ByteBuffer.allocate(24).order(ByteOrder.BIG_ENDIAN).apply {
        putInt(frameLength)
        put(0) // compatibleVersion
        put(bitDepth.toByte())
        put(pb.toByte())
        put(mb.toByte())
        put(kb.toByte())
        put(numChannels.toByte())
        putShort(maxRun.toShort())
        putInt(0) // maxFrameBytes
        putInt(0) // avgBitRate
        putInt(sampleRate)
    }.array()

    private fun encodeUncompressedFrame(
        config: AlacConfig,
        channels: Array<IntArray>,
        partial: Boolean,
    ): ByteArray {
        val w = AlacTestBitWriter()
        val tag = if (channels.size == 2) AlacDecoder.ID_CPE else AlacDecoder.ID_SCE
        writeUncompressedElement(w, tag, config.bitDepth, channels, partial)
        w.writeBits(AlacDecoder.ID_END, 3)
        return w.toByteArray()
    }

    private fun writeUncompressedElement(
        w: AlacTestBitWriter,
        tag: Int,
        bitDepth: Int,
        channels: Array<IntArray>,
        partial: Boolean,
    ) {
        val numSamples = channels[0].size
        w.writeBits(tag, 3)
        w.writeBits(0, 4) // element_instance_tag
        w.writeBits(0, 12) // unused
        w.writeBits(if (partial) 1 else 0, 1)
        w.writeBits(0, 2) // bytesShifted
        w.writeBits(1, 1) // escapeFlag = 1 (uncompressed)
        if (partial) w.writeBits(numSamples, 32)
        for (i in 0 until numSamples) {
            for (ch in channels.indices) {
                w.writeBits(channels[ch][i], bitDepth)
            }
        }
    }

    private fun encodeCompressedFrame(
        config: AlacConfig,
        channels: Array<IntArray>,
        mixBits: Int,
        mixRes: Int,
        predModes: IntArray,
        denShifts: IntArray,
        pbFactors: IntArray,
        predOrders: IntArray,
        coefs: Array<IntArray>,
        bytesShifted: Int,
        partial: Boolean = channels[0].size != config.frameLength,
    ): ByteArray {
        val nch = channels.size
        val numSamples = channels[0].size
        val extraBits = bytesShifted * 8
        val effectiveBitDepth = config.bitDepth - extraBits
        val chanBits = effectiveBitDepth + (if (nch == 2) 1 else 0)

        // Split extra LSBs if bytesShifted > 0
        val mainSamples = Array(nch) { ch ->
            IntArray(numSamples) { i ->
                if (extraBits > 0) channels[ch][i] shr extraBits else channels[ch][i]
            }
        }
        val extraMask = if (extraBits > 0) (1 shl extraBits) - 1 else 0
        val extraSamples = Array(nch) { ch ->
            IntArray(numSamples) { i ->
                if (extraBits > 0) channels[ch][i] and extraMask else 0
            }
        }

        // Mid-side stereo mix (exact inverse of unmix)
        val predInput = if (nch == 2 && mixRes != 0) {
            val u = IntArray(numSamples)
            val v = IntArray(numSamples)
            for (i in 0 until numSamples) {
                val l = mainSamples[0][i]
                val r = mainSamples[1][i]
                val diff = l - r
                v[i] = signExtend(diff, chanBits)
                u[i] = signExtend(r + ((diff.toLong() * mixRes.toLong()) shr mixBits).toInt(), chanBits)
            }
            arrayOf(u, v)
        } else {
            mainSamples
        }

        val w = AlacTestBitWriter()
        w.writeBits(if (nch == 2) AlacDecoder.ID_CPE else AlacDecoder.ID_SCE, 3)
        w.writeBits(0, 4) // tag
        w.writeBits(0, 12) // unused
        w.writeBits(if (partial) 1 else 0, 1)
        w.writeBits(bytesShifted, 2)
        w.writeBits(0, 1) // compressed
        if (partial) w.writeBits(numSamples, 32)
        w.writeBits(mixBits, 8)
        w.writeBits(mixRes and 0xFF, 8)

        for (ch in 0 until nch) {
            w.writeBits(predModes[ch], 4)
            w.writeBits(denShifts[ch], 4)
            w.writeBits(pbFactors[ch], 3)
            w.writeBits(predOrders[ch], 5)
            for (j in 0 until predOrders[ch]) {
                w.writeBits(coefs[ch][j] and 0xFFFF, 16)
            }
        }

        if (extraBits > 0) {
            for (i in 0 until numSamples) {
                for (ch in 0 until nch) {
                    w.writeBits(extraSamples[ch][i], extraBits)
                }
            }
        }

        for (ch in 0 until nch) {
            val residuals = pcBlock(
                input = predInput[ch],
                coefs = coefs[ch],
                predOrder = predOrders[ch],
                chanBits = chanBits,
                denShift = denShifts[ch],
            )
            val effPb = (pbFactors[ch] * config.pb) ushr 2
            dynComp(w, residuals, config.mb, effPb, config.kb, chanBits)
        }

        w.writeBits(AlacDecoder.ID_END, 3)
        return w.toByteArray()
    }

    private fun pcBlock(
        input: IntArray,
        coefs: IntArray,
        predOrder: Int,
        chanBits: Int,
        denShift: Int,
    ): IntArray {
        val n = input.size
        val out = IntArray(n)
        if (n == 0) return out
        if (predOrder == 0) {
            for (i in 0 until n) out[i] = signExtend(input[i], chanBits)
            return out
        }
        if (predOrder == 31) {
            out[0] = signExtend(input[0], chanBits)
            for (i in 1 until n) out[i] = signExtend(input[i] - input[i - 1], chanBits)
            return out
        }
        out[0] = signExtend(input[0], chanBits)
        val warmupEnd = minOf(predOrder + 1, n)
        for (i in 1 until warmupEnd) out[i] = signExtend(input[i] - input[i - 1], chanBits)
        if (n <= predOrder + 1) return out

        val working = IntArray(predOrder) { coefs[it] }
        val denHalf = if (denShift > 0) 1 shl (denShift - 1) else 0
        for (i in (predOrder + 1) until n) {
            val top = input[i - predOrder - 1]
            var sum = denHalf
            for (k in 0 until predOrder) {
                sum += working[k] * (input[i - 1 - k] - top)
            }
            val err = signExtend(input[i] - (top + (sum shr denShift)), chanBits)
            out[i] = err
            var residual = err
            if (residual > 0) {
                for (k in (predOrder - 1) downTo 0) {
                    val dd = top - input[i - 1 - k]
                    val sgn = if (dd > 0) 1 else if (dd < 0) -1 else 0
                    working[k] = (working[k] - sgn).toShort().toInt()
                    residual -= ((dd * sgn) shr denShift) * (predOrder - k)
                    if (residual <= 0) break
                }
            } else if (residual < 0) {
                for (k in (predOrder - 1) downTo 0) {
                    val dd = top - input[i - 1 - k]
                    val sgn = if (dd > 0) -1 else if (dd < 0) 1 else 0
                    working[k] = (working[k] - sgn).toShort().toInt()
                    residual -= ((dd * sgn) shr denShift) * (predOrder - k)
                    if (residual >= 0) break
                }
            }
        }
        return out
    }

    private fun dynComp(
        w: AlacTestBitWriter,
        residuals: IntArray,
        mb0: Int,
        pb: Int,
        kb: Int,
        chanBits: Int,
    ) {
        var mb = mb0.toLong()
        val pbLong = pb.toLong()
        var zMode = 0L
        var i = 0
        val n = residuals.size
        while (i < n) {
            val mShift = (mb ushr 9).toInt()
            var k = 31 - (mShift + 3).countLeadingZeroBits()
            if (k > kb) k = kb
            val m = (1 shl k) - 1

            val v = residuals[i++]
            val nDecode = if (v >= 0) (v.toLong() shl 1) else (((-v).toLong() shl 1) - 1L)
            val nEnc = nDecode - zMode
            writeRiceValue(w, nEnc, m, k, chanBits)

            mb = pbLong * nDecode + mb - ((pbLong * mb) ushr 9)
            if (nEnc > 0xFFFFL) mb = 0xFFFFL
            zMode = 0L

            if (mb < 128L && i < n) {
                var run = 0
                while (i + run < n && residuals[i + run] == 0 && run < 65_535) run++
                val mbInt = mb.toInt()
                var kZero = (mbInt.countLeadingZeroBits() - 24) + ((mbInt + 16) ushr 6)
                if (kZero > kb) kZero = kb
                if (kZero < 1) kZero = 1
                writeRiceValue(w, run.toLong(), (1 shl kZero) - 1, kZero, 16)
                i += run
                if (run < 65_535) zMode = 1L
                mb = 0L
            }
        }
    }

    private fun writeRiceValue(w: AlacTestBitWriter, value: Long, m: Int, k: Int, escapeBits: Int) {
        val q = if (m > 0) value / m else value
        if (q >= 9L) {
            w.writeBits(0x1FF, 9) // 9 consecutive 1-bits
            w.writeBits(value.toInt(), escapeBits)
            return
        }
        val qInt = q.toInt()
        for (u in 0 until qInt) w.writeBits(1, 1)
        w.writeBits(0, 1)
        if (k <= 1) return
        val r = (value - q * m).toInt()
        if (r == 0) {
            w.writeBits(0, k - 1)
        } else {
            w.writeBits(r + 1, k)
        }
    }

    private fun interleave(left: IntArray, right: IntArray): IntArray {
        val out = IntArray(left.size * 2)
        for (i in left.indices) {
            out[i * 2] = left[i]
            out[i * 2 + 1] = right[i]
        }
        return out
    }

    private fun hexToBytes(hex: String): ByteArray {
        val out = ByteArray(hex.length / 2)
        for (i in out.indices) {
            out[i] = hex.substring(i * 2, i * 2 + 2).toInt(16).toByte()
        }
        return out
    }

    private fun assertThrowsAlac(message: String = "Expected AlacDecoderException", block: () -> Unit) {
        try {
            block()
            fail(message)
        } catch (_: AlacDecoderException) {
            // Expected structured decode error
        }
    }

    private class AlacTestBitWriter {
        private val bytes = ArrayList<Byte>(64)
        private var currentByte = 0
        private var bitsInCurrent = 0

        fun writeBits(value: Int, count: Int) {
            for (bit in (count - 1) downTo 0) {
                currentByte = (currentByte shl 1) or ((value ushr bit) and 1)
                bitsInCurrent++
                if (bitsInCurrent == 8) {
                    bytes.add(currentByte.toByte())
                    currentByte = 0
                    bitsInCurrent = 0
                }
            }
        }

        fun alignToByte() {
            if (bitsInCurrent > 0) {
                writeBits(0, 8 - bitsInCurrent)
            }
        }

        fun toByteArray(): ByteArray {
            val out = ByteArray(bytes.size + if (bitsInCurrent > 0) 1 else 0)
            for (i in bytes.indices) out[i] = bytes[i]
            if (bitsInCurrent > 0) {
                out[bytes.size] = (currentByte shl (8 - bitsInCurrent)).toByte()
            }
            return out
        }
    }
}
