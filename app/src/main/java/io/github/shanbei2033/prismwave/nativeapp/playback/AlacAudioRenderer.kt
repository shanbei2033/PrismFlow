package io.github.shanbei2033.prismwave.nativeapp.playback

import android.os.Handler
import androidx.media3.common.C
import androidx.media3.common.Format
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.UnstableApi
import androidx.media3.common.util.Util
import androidx.media3.decoder.CryptoConfig
import androidx.media3.decoder.DecoderInputBuffer
import androidx.media3.decoder.SimpleDecoder
import androidx.media3.decoder.SimpleDecoderOutputBuffer
import androidx.media3.exoplayer.audio.AudioRendererEventListener
import androidx.media3.exoplayer.audio.AudioSink
import androidx.media3.exoplayer.audio.DecoderAudioRenderer

/**
 * Media3 [SimpleDecoder] adapter wrapping our pure-Kotlin [AlacDecoder].
 *
 * Uses [DecoderInputBuffer.BUFFER_REPLACEMENT_MODE_NORMAL] so input packets live in heap arrays
 * (zero-copy into [AlacBitReader]), with a reusable scratch array fallback if a direct buffer is
 * ever supplied. Output PCM bytes are written into Media3's [SimpleDecoderOutputBuffer] and flipped
 * to `[0, byteCount)` before returning.
 */
@UnstableApi
internal class AlacMedia3Decoder(
    val config: AlacConfig,
    val outputEncoding: AlacOutputPcmEncoding,
) : SimpleDecoder<DecoderInputBuffer, SimpleDecoderOutputBuffer, AlacDecoderException>(
    Array(BUFFER_COUNT) { DecoderInputBuffer(DecoderInputBuffer.BUFFER_REPLACEMENT_MODE_NORMAL) },
    arrayOfNulls(BUFFER_COUNT),
) {
    private val alacDecoder = AlacDecoder(config)
    private var directScratch = ByteArray(0)

    override fun getName(): String = "PrismAlacDecoder"

    override fun createInputBuffer(): DecoderInputBuffer =
        DecoderInputBuffer(DecoderInputBuffer.BUFFER_REPLACEMENT_MODE_NORMAL)

    override fun createOutputBuffer(): SimpleDecoderOutputBuffer =
        SimpleDecoderOutputBuffer(::releaseOutputBuffer)

    override fun createUnexpectedDecodeException(error: Throwable): AlacDecoderException =
        AlacDecoderException("Unexpected ALAC decode error", error)

    override fun decode(
        inputBuffer: DecoderInputBuffer,
        outputBuffer: SimpleDecoderOutputBuffer,
        reset: Boolean,
    ): AlacDecoderException? {
        if (reset) {
            alacDecoder.reset()
        }
        val inputData = inputBuffer.data
        if (inputData == null || !inputData.hasRemaining()) {
            outputBuffer.init(inputBuffer.timeUs, 0)
            return null
        }

        val length = inputData.remaining()
        val packetBytes: ByteArray
        val packetOffset: Int
        if (inputData.hasArray()) {
            packetBytes = inputData.array()
            packetOffset = inputData.arrayOffset() + inputData.position()
        } else {
            if (directScratch.size < length) {
                directScratch = ByteArray(length)
            }
            val dup = inputData.duplicate()
            dup.get(directScratch, 0, length)
            packetBytes = directScratch
            packetOffset = 0
        }

        return try {
            alacDecoder.decodeFrame(
                packet = packetBytes,
                offset = packetOffset,
                length = length,
                outputEncoding = outputEncoding,
            ) { byteCount ->
                outputBuffer.init(inputBuffer.timeUs, byteCount)
            }
            outputBuffer.data?.flip()
            null
        } catch (e: AlacDecoderException) {
            e
        }
    }

    private companion object {
        const val BUFFER_COUNT = 8
    }
}

/**
 * Software Media3 [DecoderAudioRenderer] for Apple Lossless (`audio/alac`, `.m4a` ALAC).
 *
 * Android AOSP ships no `audio/alac` `MediaCodec`, causing `DefaultTrackSelector` to silently
 * leave ALAC audio tracks unselected and play with zero sound. Inserting this renderer ahead of
 * `MediaCodecAudioRenderer` decodes all 16/20/24/32-bit ALAC streams bit-exactly and routes them
 * through Media3's [AudioSink].
 */
@UnstableApi
internal class AlacAudioRenderer(
    eventHandler: Handler?,
    eventListener: AudioRendererEventListener?,
    audioSink: AudioSink,
) : DecoderAudioRenderer<AlacMedia3Decoder>(eventHandler, eventListener, audioSink) {

    override fun getName(): String = "AlacAudioRenderer"

    override fun supportsFormatInternal(format: Format): Int {
        if (format.sampleMimeType != MimeTypes.AUDIO_ALAC) {
            return C.FORMAT_UNSUPPORTED_TYPE
        }
        if (format.cryptoType != C.CRYPTO_TYPE_NONE) {
            return C.FORMAT_UNSUPPORTED_DRM
        }
        val config = AlacConfig.parseOrNull(format.initializationData)
            ?: return C.FORMAT_UNSUPPORTED_SUBTYPE
        selectOutputEncoding(config) ?: return C.FORMAT_UNSUPPORTED_SUBTYPE
        return C.FORMAT_HANDLED
    }

    @Throws(AlacDecoderException::class)
    override fun createDecoder(format: Format, cryptoConfig: CryptoConfig?): AlacMedia3Decoder {
        val config = AlacConfig.parseOrNull(format.initializationData)
            ?: throw AlacDecoderException("Missing or invalid ALACSpecificConfig in Format.initializationData")
        val outputEncoding = selectOutputEncoding(config) ?: AlacOutputPcmEncoding.PCM_16BIT
        return AlacMedia3Decoder(config, outputEncoding)
    }

    override fun getOutputFormat(decoder: AlacMedia3Decoder): Format =
        buildPcmFormat(decoder.config, decoder.outputEncoding)

    override fun getChannelMapping(decoder: AlacMedia3Decoder): IntArray? =
        AlacDecoder.androidChannelMap(decoder.config.numChannels)

    private fun selectOutputEncoding(config: AlacConfig): AlacOutputPcmEncoding? {
        val pcm16 = buildPcmFormat(config, AlacOutputPcmEncoding.PCM_16BIT)
        if (config.bitDepth == 16) {
            return if (sinkSupportsFormat(pcm16)) AlacOutputPcmEncoding.PCM_16BIT else null
        }

        // For 20/24/32-bit ALAC, prefer direct 32-bit IEEE float output (24-bit significand is exact
        // and natively supported on Android 10+ AudioTrack when enableFloatOutput is enabled);
        // gracefully fall back to 16-bit PCM if the active AudioSink does not directly accept float.
        val pcmFloat = buildPcmFormat(config, AlacOutputPcmEncoding.PCM_FLOAT)
        if (getSinkFormatSupport(pcmFloat) == AudioSink.SINK_FORMAT_SUPPORTED_DIRECTLY) {
            return AlacOutputPcmEncoding.PCM_FLOAT
        }
        if (sinkSupportsFormat(pcm16)) {
            return AlacOutputPcmEncoding.PCM_16BIT
        }
        if (sinkSupportsFormat(pcmFloat)) {
            return AlacOutputPcmEncoding.PCM_FLOAT
        }
        return null
    }

    private fun buildPcmFormat(config: AlacConfig, encoding: AlacOutputPcmEncoding): Format =
        Util.getPcmFormat(encoding.media3Encoding, config.numChannels, config.sampleRate)
}
