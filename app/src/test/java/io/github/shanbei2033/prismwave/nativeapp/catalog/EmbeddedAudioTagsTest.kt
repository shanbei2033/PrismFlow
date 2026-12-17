package io.github.shanbei2033.prismwave.nativeapp.catalog

import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.EOFException
import java.io.File

class EmbeddedAudioTagsTest {
    @Test fun ordinaryMediaWithoutRecognizedTagsHasNoInventedAttributes() {
        val bytes = ByteArray(20).apply { this[0] = 0x7f }
        val tags = bytes.inputStream().use(::readEmbeddedAudioTags)
        assertNull(tags.artist)
        assertNull(tags.title)
        assertNull(tags.album)
        assertNull(tags.artwork)
    }

    @Test fun declaredButTruncatedTagIsAnErrorNotAnEmptyResult() {
        val broken = "ID3".encodeToByteArray() + byteArrayOf(4,0,0,0,0,1,1) + byteArrayOf(84,73,84)
        assertThrows(EOFException::class.java) { broken.inputStream().use(::readEmbeddedAudioTags) }
    }

    @Test fun rejectsUnboundedTagLength() {
        val pointer = "ID3".encodeToByteArray() + byteArrayOf(4,0,0,127,127,127,127)
        assertNull(pointer.inputStream().use(::readEmbeddedAudioTags).title)
    }

    @Test fun decodesId3UnicodeAndRespectsPrimaryArtist() {
        fun frame(name: String, text: String): ByteArray {
            val value = byteArrayOf(3) + text.encodeToByteArray()
            return name.encodeToByteArray() + byteArrayOf(0,0,0,value.size.toByte(),0,0) + value
        }
        val payload = frame("TIT2","一首歌") + frame("TPE2","Album Artist") +
            frame("TPE1","曲目艺人") + frame("TALB","测试")
        val bytes = "ID3".encodeToByteArray() + byteArrayOf(4,0,0,0,0,0,payload.size.toByte()) + payload
        val parsed = bytes.inputStream().use(::readEmbeddedAudioTags)
        assertEquals("一首歌", parsed.title)
        assertEquals("曲目艺人", parsed.artist)
        assertEquals("测试", parsed.album)
    }

    @Test fun parsesTheLargeSelectionOfRealTaggedFilesWhenGenerated() {
        val root = System.getenv("PRISMFLOW_METADATA_FIXTURES")?.let(::File)
        assumeTrue("Run tools/make-metadata-fixtures.py and set PRISMFLOW_METADATA_FIXTURES.", root != null)
        requireNotNull(root)
        val originalCover = File(root,"fixture-portrait.png").readBytes()
        for (number in 1..135) {
            val suffix = if (number in 55..90) "flac" else "mp3"
            val name = "fixture-%03d.%s".format(java.util.Locale.ROOT, number, suffix)
            val tags = File(root,name).inputStream().buffered().use(::readEmbeddedAudioTags)
            assertEquals(name,"探针曲目 %03d".format(java.util.Locale.ROOT, number),tags.title)
            assertEquals(name,"Synthetic Artist ${number % 9}",tags.artist)
            assertEquals(name,"QA Album %02d".format(java.util.Locale.ROOT, number / 10),tags.album)
            assertArrayEquals(name, originalCover, tags.artwork)
            if (suffix == "flac") assertEquals(320L, tags.durationMs)
        }
        for (suffix in listOf("ogg","opus")) {
            val tags = File(root,"fixture-comment.$suffix").inputStream().buffered().use(::readEmbeddedAudioTags)
            assertEquals("测试 Ogg",tags.title)
            assertEquals("Comment Artist",tags.artist)
            assertEquals("Comment Album",tags.album)
        }
    }
}
