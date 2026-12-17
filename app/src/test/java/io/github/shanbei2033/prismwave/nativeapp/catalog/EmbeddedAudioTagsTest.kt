package io.github.shanbei2033.prismwave.nativeapp.catalog

import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.EOFException
import java.io.File

class EmbeddedAudioTagsTest {
    @Test fun readsWaveInfoAcrossOddSubchunkPaddingWithoutReadingAudioData() {
        val leadingJunk = waveChunk("JUNK", byteArrayOf(1, 2, 3))
        val firstInfo = waveChunk("LIST", "INFO".asciiBytes() + infoSubchunk("INAM", "Wave title"))
        val audioPayload = ByteArray(32) { it.toByte() }
        val audio = waveChunk("data", audioPayload)
        val trailingInfo = waveChunk("LIST", "INFO".asciiBytes() +
            infoSubchunk("IART", "Wave artist") + infoSubchunk("IPRD", "Wave album"))
        val bytes = wave(leadingJunk, firstInfo, audio, trailingInfo)
        val audioStart = 12 + leadingJunk.size + firstInfo.size + 8
        val input = ReadTrackingInputStream(bytes)

        val tags = input.use(::readEmbeddedAudioTags)

        assertEquals("Wave title", tags.title)
        assertEquals("Wave artist", tags.artist)
        assertEquals("Wave album", tags.album)
        assertFalse(input.readPositions.any { it in audioStart until audioStart + audioPayload.size })
    }

    @Test fun missingAndEmptyWaveInfoFieldsRemainNull() {
        val list = "INFO".asciiBytes() + infoSubchunk("INAM", byteArrayOf()) +
            infoSubchunk("IART", byteArrayOf(0))
        val tags = wave(waveChunk("LIST", list)).inputStream().use(::readEmbeddedAudioTags)

        assertNull(tags.title)
        assertNull(tags.artist)
        assertNull(tags.album)
    }

    @Test fun truncatedWaveInfoValueFailsWithTheExistingSafeEofError() {
        val truncatedList = "INFO".asciiBytes() + "INAM".asciiBytes() + littleEndian32(5)
        val listHeader = "LIST".asciiBytes() + littleEndian32(18)
        val bytes = "RIFF".asciiBytes() + littleEndian32(30) + "WAVE".asciiBytes() +
            listHeader + truncatedList

        assertThrows(EOFException::class.java) {
            bytes.inputStream().use(::readEmbeddedAudioTags)
        }
    }

    @Test fun rejectsWaveChunksOutsideRiffBoundsAndOverLimitLengths() {
        val overrun = "RIFF".asciiBytes() + littleEndian32(12) + "WAVE".asciiBytes() +
            "LIST".asciiBytes() + littleEndian32(100)
        assertNull(overrun.inputStream().use(::readEmbeddedAudioTags).title)

        val oversizedLength = 512 * 1024 + 1L
        val oversizedList = "RIFF".asciiBytes() + littleEndian32(4 + 8 + oversizedLength + 1) +
            "WAVE".asciiBytes() + "LIST".asciiBytes() + littleEndian32(oversizedLength)
        assertNull(oversizedList.inputStream().use(::readEmbeddedAudioTags).title)

        val unsignedOverflow = "RIFF".asciiBytes() + littleEndian32(0xffff_ffffL) +
            "WAVE".asciiBytes() + "LIST".asciiBytes() + littleEndian32(0xffff_ffffL)
        assertNull(unsignedOverflow.inputStream().use(::readEmbeddedAudioTags).title)
    }

    @Test fun nonWaveRiffFormHasNoWaveInfoTags() {
        val bytes = "RIFF".asciiBytes() + littleEndian32(4) + "AVI ".asciiBytes()

        assertNull(bytes.inputStream().use(::readEmbeddedAudioTags).title)
    }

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

private class ReadTrackingInputStream(bytes: ByteArray) : java.io.ByteArrayInputStream(bytes) {
    val readPositions = mutableListOf<Int>()

    override fun read(): Int {
        val position = pos
        return super.read().also { if (it >= 0) readPositions += position }
    }

    override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
        val position = pos
        return super.read(buffer, offset, length).also { count ->
            if (count > 0) readPositions.addAll(position until position + count)
        }
    }
}

private fun String.asciiBytes() = encodeToByteArray()

private fun littleEndian32(value: Long): ByteArray = byteArrayOf(
    value.toByte(), (value shr 8).toByte(), (value shr 16).toByte(), (value shr 24).toByte()
)

private fun infoSubchunk(id: String, value: ByteArray): ByteArray = id.asciiBytes() +
    littleEndian32(value.size.toLong()) + value + if (value.size % 2 == 1) byteArrayOf(0) else byteArrayOf()

private fun infoSubchunk(id: String, value: String) = infoSubchunk(id, value.encodeToByteArray())

private fun waveChunk(id: String, payload: ByteArray): ByteArray = id.asciiBytes() +
    littleEndian32(payload.size.toLong()) + payload + if (payload.size % 2 == 1) byteArrayOf(0) else byteArrayOf()

private fun wave(vararg chunks: ByteArray): ByteArray {
    val body = chunks.fold(ByteArray(0)) { combined, chunk -> combined + chunk }
    return "RIFF".asciiBytes() + littleEndian32(4L + body.size) + "WAVE".asciiBytes() + body
}
