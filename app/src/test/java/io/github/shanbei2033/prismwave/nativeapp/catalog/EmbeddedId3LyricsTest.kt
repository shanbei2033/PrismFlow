package io.github.shanbei2033.prismwave.nativeapp.catalog

import org.junit.Assert.*
import org.junit.Test

class EmbeddedId3LyricsTest {
    private fun bytes(vararg n: Int) = n.map(Int::toByte).toByteArray()
    private fun tag(frame: String, payload: ByteArray): ByteArray {
        val size = payload.size
        val f = frame.encodeToByteArray() + bytes(0, 0, 0, size, 0, 0) + payload
        return "ID3".encodeToByteArray() + bytes(3, 0, 0, 0, 0, f.size / 128, f.size % 128) + f
    }

    @Test fun extractsTimedLrcFromUsltWithoutInventingTimingForPlainText() {
        val layout = bytes(3) + "eng".encodeToByteArray() + bytes(0)
        val timed = tag("USLT", layout + "[00:02.25]Synthetic".encodeToByteArray())
        val plain = tag("USLT", layout + "Synthetic".encodeToByteArray())
        assertEquals(listOf(TimedLyric(2250L, "Synthetic")), embeddedId3Lyrics(timed.inputStream()))
        assertTrue(embeddedId3Lyrics(plain.inputStream()).isEmpty())
        assertTrue(embeddedId3Lyrics(timed.copyOf(22).inputStream()).isEmpty())
    }

    @Test fun extractsMillisecondSyltAndRejectsUnconvertedMpegFrames() {
        fun payload(format: Int) = bytes(3) + "eng".encodeToByteArray() + bytes(format, 1, 0) +
            "One".encodeToByteArray() + bytes(0, 0, 0, 0, 9) +
            "Two".encodeToByteArray() + bytes(0, 0, 0, 1, 0)
        assertEquals(listOf(TimedLyric(9, "One"), TimedLyric(256, "Two")),
            embeddedId3Lyrics(tag("SYLT", payload(2)).inputStream()))
        assertTrue(embeddedId3Lyrics(tag("SYLT", payload(1)).inputStream()).isEmpty())
    }
}
