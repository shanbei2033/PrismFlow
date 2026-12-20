package io.github.shanbei2033.prismwave.nativeapp.catalog

import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.EOFException
import java.io.IOException
import java.io.InputStream
import java.util.Base64
import java.util.Locale

internal const val MaxTagArtworkBytes = 12 * 1024 * 1024

internal data class EmbeddedAudioTags(
    val title: String? = null,
    val artist: String? = null,
    val album: String? = null,
    val durationMs: Long = 0,
    val artwork: ByteArray? = null
) {
    fun then(fallback: EmbeddedAudioTags) = EmbeddedAudioTags(
        title ?: fallback.title, artist ?: fallback.artist, album ?: fallback.album,
        durationMs.takeIf { it > 0 } ?: fallback.durationMs, artwork ?: fallback.artwork
    )
}

/**
 * Small, read-only fallback when the framework retriever cannot see a tag. Input is already
 * authorized by the picker. Never downloads media, seeks blindly past an unbounded payload
 * or infers an artist from a filename. Supported: ID3v2, RIFF/WAVE INFO, native FLAC and
 * Vorbis/Opus comments.
 */
internal fun readEmbeddedAudioTags(input: InputStream): EmbeddedAudioTags {
    val header = input.readExactOrNull(4) ?: return EmbeddedAudioTags()
    return when {
        header.ascii(0, 3) == "ID3" -> readId3(input, header + input.required(6))
        header.ascii(0, 4) == "fLaC" -> readFlac(input)
        header.ascii(0, 4) == "OggS" -> readOgg(input, header)
        header.ascii(0, 4) == "RIFF" -> readWave(input)
        else -> EmbeddedAudioTags()
    }
}

private const val MAX_TAG = 14 * 1024 * 1024
private const val MAX_HEADERS = 32 * 1024 * 1024
private const val MAX_COMMENT = 512 * 1024
private const val MAX_FIELD = 2048
private const val MAX_WAVE_INFO = MAX_COMMENT
private val id3MetadataFrames = setOf("TIT2","TT2","TPE1","TP1","TPE2","TP2","TALB","TAL","APIC","PIC")

private class TagBuilder {
    var title: String? = null
    var artist: String? = null
    var album: String? = null
    var albumArtist: String? = null
    var durationMs: Long = 0
    var cover: ByteArray? = null
    var coverRank = 0

    fun text(field: String, value: String) {
        val clean = value.replace('\u0000', ' ').trim().take(MAX_FIELD)
        if (clean.isBlank() || clean.any { it == '\uFFFD' }) return
        when (field.uppercase(Locale.ROOT)) {
            "TITLE", "TIT2", "TT2" -> if (title == null) title = clean
            "ARTIST", "TPE1", "TP1" -> if (artist == null) artist = clean
            "ALBUMARTIST", "ALBUM ARTIST", "TPE2", "TP2" -> if (albumArtist == null) albumArtist = clean
            "ALBUM", "TALB", "TAL" -> if (album == null) album = clean
        }
    }

    fun image(type: Int, bytes: ByteArray, start: Int, length: Int) {
        val rank = if (type == 3) 2 else if (type == 0) 1 else 0
        if (rank <= coverRank || length !in 1..MaxTagArtworkBytes || start < 0 || length > bytes.size - start) return
        cover = bytes.copyOfRange(start, start + length)
        coverRank = rank
    }

    fun tags() = EmbeddedAudioTags(title, artist ?: albumArtist, album, durationMs, cover)
}

private fun readId3(input: InputStream, header: ByteArray): EmbeddedAudioTags {
    val version = header.u(3)
    if (version !in 2..4) return EmbeddedAudioTags()
    val flags = header.u(5)
    if (version == 2 && flags and 0x40 != 0) return EmbeddedAudioTags() // compressed whole tag
    val size = header.integer(6, 4, 7)
    if (size !in 1..MAX_TAG) return EmbeddedAudioTags()
    val raw = input.required(size)
    val body = if (version < 4 && flags and 0x80 != 0) unsynchronise(raw) else raw
    val tags = TagBuilder()
    var offset = if (version >= 3 && flags and 0x40 != 0) {
        if (body.size < 4) return tags.tags()
        val extended = body.integer(0, 4, if (version == 4) 7 else 8)
        if (extended !in 4..body.size) return tags.tags()
        extended + if (version == 3) 4 else 0
    } else 0
    val frameHeader = if (version == 2) 6 else 10
    while (offset <= body.size - frameHeader) {
        val key = body.ascii(offset, if (version == 2) 3 else 4)
        if (!key.all { it in 'A'..'Z' || it in '0'..'9' }) break
        val length = if (version == 2) body.integer(offset + 3, 3) else
            body.integer(offset + 4, 4, if (version == 4) 7 else 8)
        val payload = offset + frameHeader
        if (length <= 0 || length > body.size - payload) break
        val frameFlags = if (version == 2) 0 else body.u(offset + 9)
        val supported = when (version) {
            3 -> frameFlags and 0xe0 == 0 // compression / encryption / grouping
            4 -> frameFlags and 0x4c == 0
            else -> true
        }
        if (supported && key in id3MetadataFrames) {
            val start = payload + if (version == 4 && frameFlags and 0x01 != 0) 4 else 0
            if (start < payload + length) {
                var data = body.copyOfRange(start, payload + length)
                if (version == 4 && (frameFlags and 0x02 != 0 || flags and 0x80 != 0)) data = unsynchronise(data)
                if (key == "APIC" || key == "PIC") id3Picture(data, version, tags)
                else if (data.size in 2..(MAX_FIELD * 4) && data.u(0) in 0..3) {
                    val charset = when (data.u(0)) { 0 -> Charsets.ISO_8859_1; 1 -> Charsets.UTF_16
                        2 -> Charsets.UTF_16BE; else -> Charsets.UTF_8 }
                    tags.text(key, String(data, 1, data.size - 1, charset).removePrefix("\uFEFF"))
                }
            }
        }
        offset = payload + length
    }
    return tags.tags()
}

private fun id3Picture(bytes: ByteArray, version: Int, tags: TagBuilder) {
    if (bytes.size < 5 || bytes.u(0) !in 0..3) return
    var typePos = 4
    if (version != 2) {
        typePos = 1
        while (typePos < bytes.size && bytes.u(typePos) != 0) typePos++
        if (typePos == bytes.size || bytes.ascii(1, typePos - 1) == "-->") return // linked image (not embedded)
        typePos++
    } else if (bytes.ascii(1, 3) == "-->") return
    if (typePos >= bytes.size) return
    val width = if (bytes.u(0) in 1..2) 2 else 1
    var pos = typePos + 1
    while (pos <= bytes.size - width) {
        if (bytes.u(pos) == 0 && (width == 1 || bytes.u(pos + 1) == 0)) {
            val start = pos + width
            tags.image(bytes.u(typePos), bytes, start, bytes.size - start)
            return
        }
        pos += width
    }
}

private fun unsynchronise(bytes: ByteArray): ByteArray {
    val out = ByteArray(bytes.size)
    var from = 0
    var to = 0
    while (from < bytes.size) {
        val current = bytes[from++]
        out[to++] = current
        if (current == 0xff.toByte() && from < bytes.size && bytes[from] == 0.toByte()) from++
    }
    return if (to == bytes.size) out else out.copyOf(to)
}

private fun readFlac(input: InputStream): EmbeddedAudioTags {
    val tags = TagBuilder()
    var traversed = 0
    repeat(256) {
        val block = input.required(4)
        val length = block.integer(1, 3)
        traversed += 4 + length
        if (traversed > MAX_HEADERS) return tags.tags()
        when (block.u(0) and 0x7f) {
            0 -> if (length == 34) {
                val info = input.required(length)
                val rate = info.u(10) * 4096 + info.u(11) * 16 + (info.u(12) shr 4)
                var samples = (info.u(13) and 0xf).toLong()
                for (i in 14..17) samples = samples * 256 + info.u(i)
                if (rate > 0 && samples > 0) tags.durationMs = samples * 1_000L / rate
            } else input.skipExact(length)
            4 -> if (length <= MAX_COMMENT) vorbisComments(input.required(length), 0, tags) else input.skipExact(length)
            6 -> if (length <= MAX_TAG) flacPicture(input.required(length), tags) else input.skipExact(length)
            else -> input.skipExact(length)
        }
        if (block.u(0) and 0x80 != 0) return tags.tags()
    }
    return tags.tags()
}

private fun readWave(input: InputStream): EmbeddedAudioTags {
    val header = input.required(8)
    if (header.ascii(4, 4) != "WAVE") return EmbeddedAudioTags()
    val riffSize = header.unsignedIntLittleEndian(0)
    if (riffSize < 4) return EmbeddedAudioTags()

    val tags = TagBuilder()
    var remaining = riffSize - 4
    var traversed = 0L
    while (remaining >= 8 && traversed <= MAX_HEADERS) {
        if (MAX_HEADERS - traversed < 8) return tags.tags()
        val chunk = input.required(8)
        traversed += 8
        remaining -= 8

        val length = chunk.unsignedIntLittleEndian(4)
        val paddedLength = length + (length and 1L)
        if (paddedLength > remaining || paddedLength > MAX_HEADERS - traversed) return tags.tags()

        when (chunk.ascii(0, 4)) {
            "LIST" -> {
                if (length in 4..MAX_WAVE_INFO.toLong()) {
                    if (!readWaveListInfo(input, length.toInt(), tags)) return tags.tags()
                    if (length and 1L != 0L && !input.skipWaveBytes(1)) return tags.tags()
                } else if (!input.skipWaveBytes(paddedLength)) {
                    return tags.tags()
                }
            }
            "id3 ", "ID3 " -> {
                if (length in 10L..MAX_TAG.toLong()) {
                    val payload = input.required(length.toInt())
                    if (length and 1L != 0L && !input.skipWaveBytes(1)) return tags.tags()
                    if (payload.ascii(0, 3) == "ID3") {
                        val embedded = runCatching {
                            ByteArrayInputStream(payload, 10, payload.size - 10).use { id3Body ->
                                readId3(id3Body, payload.copyOfRange(0, 10))
                            }
                        }.getOrNull()
                        if (embedded != null) {
                            embedded.title?.let { tags.text("TITLE", it) }
                            embedded.artist?.let { tags.text("ARTIST", it) }
                            embedded.album?.let { tags.text("ALBUM", it) }
                            embedded.artwork?.let { art -> tags.image(3, art, 0, art.size) }
                        }
                    }
                } else if (!input.skipWaveBytes(paddedLength)) {
                    return tags.tags()
                }
            }
            else -> if (!input.skipWaveBytes(paddedLength)) return tags.tags()
        }
        traversed += paddedLength
        remaining -= paddedLength
    }
    return tags.tags()
}

private fun readWaveListInfo(input: InputStream, length: Int, tags: TagBuilder): Boolean {
    if (length < 4) return input.skipWaveBytes(length.toLong())
    val listType = input.required(4)
    var remaining = length - 4
    if (listType.ascii(0, 4) != "INFO") return input.skipWaveBytes(remaining.toLong())

    while (remaining > 0) {
        if (remaining < 8) return false
        val subchunk = input.required(8)
        remaining -= 8
        val size = subchunk.unsignedIntLittleEndian(4)
        val paddedSize = size + (size and 1L)
        if (paddedSize > remaining) return false

        val field = when (subchunk.ascii(0, 4)) {
            "INAM" -> "TITLE"
            "IART" -> "ARTIST"
            "IPRD" -> "ALBUM"
            else -> null
        }
        if (field != null && size <= MAX_FIELD * 4L) {
            val value = input.required(size.toInt())
            tags.text(field, String(value, Charsets.UTF_8))
        } else if (!input.skipWaveBytes(size)) {
            return false
        }
        if (size and 1L != 0L && !input.skipWaveBytes(1)) return false
        remaining -= paddedSize.toInt()
    }
    return true
}

private fun InputStream.skipWaveBytes(length: Long): Boolean {
    var remaining = length
    while (remaining > 0) {
        val skipped = skip(remaining)
        if (skipped <= 0 || skipped > remaining) return false
        remaining -= skipped
    }
    return true
}

private fun flacPicture(bytes: ByteArray, tags: TagBuilder) {
    var at = 0
    fun size(): Int {
        if (at > bytes.size - 4) return -1
        return bytes.integer(at, 4).also { at += 4 }
    }
    fun skipBlob(len: Int): Boolean {
        if (len !in 0..(bytes.size - at)) return false
        at += len
        return true
    }
    val type = size()
    val mimeLength = size()
    if (mimeLength !in 1..128 || mimeLength > bytes.size - at || bytes.ascii(at,mimeLength) == "-->") return
    if (!skipBlob(mimeLength) || !skipBlob(size()) || !skipBlob(16)) return
    val length = size()
    tags.image(type, bytes, at, length)
}

private fun vorbisComments(bytes: ByteArray, start: Int, tags: TagBuilder) {
    var at = start
    fun number(): Int {
        if (at > bytes.size - 4) return -1
        var result = 0L
        for (i in 0..3) result = result or (bytes.u(at + i).toLong() shl (8 * i))
        at += 4
        return result.takeIf { it <= Int.MAX_VALUE }?.toInt() ?: -1
    }
    val vendor = number()
    if (vendor !in 0..(bytes.size - at)) return
    at += vendor
    val count = number()
    if (count !in 0..10_000) return
    repeat(count) {
        val length = number()
        if (length !in 1..(bytes.size - at)) return
        val maxKeyEnd = minOf(at + length, at + 40)
        var keyEnd = at
        while (keyEnd < maxKeyEnd && bytes.u(keyEnd) != '='.code) keyEnd++
        if (keyEnd < maxKeyEnd) {
            val key = bytes.ascii(at, keyEnd - at)
            val valueLength = at + length - keyEnd - 1
            if (key.equals("METADATA_BLOCK_PICTURE", ignoreCase = true) && valueLength <= MAX_TAG) {
                try { flacPicture(Base64.getDecoder().decode(bytes.ascii(keyEnd + 1, valueLength)), tags) }
                catch (_: IllegalArgumentException) { /* malformed optional cover */ }
            } else if (valueLength <= MAX_FIELD * 4) {
                tags.text(key, String(bytes, keyEnd + 1, valueLength, Charsets.UTF_8))
            }
        }
        at += length
    }
}

private fun readOgg(input: InputStream, first: ByteArray): EmbeddedAudioTags {
    var capture: ByteArray? = first
    var trackedSerial: Int? = null
    var packets = 0
    var pages = 0
    var traversed = 0
    val packet = ByteArrayOutputStream()
    val tags = TagBuilder()
    while (capture != null && capture.ascii(0,4) == "OggS" && pages++ < 300 && traversed <= MAX_HEADERS) {
        val header = input.required(23)
        if (header.u(0) != 0) break
        val serial = (10..13).fold(0) { result, byte -> (result shl 8) or header.u(byte) }
        val segments = input.required(header.u(22))
        if (trackedSerial == null) trackedSerial = serial
        for (length in segments.map { it.toInt() and 255 }) {
            traversed += length
            if (serial != trackedSerial) {
                input.skipExact(length)
                continue
            }
            if (packet.size() + length > MAX_TAG || packets > 2) return tags.tags()
            packet.write(input.required(length))
            if (length < 255) {
                val bytes = packet.toByteArray()
                packet.reset()
                when {
                    packets == 0 && !(bytes.startsWithAscii("OpusHead") || bytes.startsWithAscii("\u0001vorbis")) -> return tags.tags()
                    packets == 1 -> {
                        if (bytes.startsWithAscii("OpusTags")) vorbisComments(bytes, 8, tags)
                        else if (bytes.startsWithAscii("\u0003vorbis")) vorbisComments(bytes, 7, tags)
                        return tags.tags()
                    }
                }
                packets++
            }
        }
        capture = input.readExactOrNull(4)
    }
    return tags.tags()
}

private fun ByteArray.startsWithAscii(prefix: String) = size >= prefix.length && ascii(0,prefix.length) == prefix
private fun ByteArray.ascii(offset: Int, length: Int) = String(this, offset, length, Charsets.ISO_8859_1)
private fun ByteArray.u(at: Int) = this[at].toInt() and 255
private fun ByteArray.unsignedIntLittleEndian(offset: Int): Long =
    u(offset).toLong() or (u(offset + 1).toLong() shl 8) or
        (u(offset + 2).toLong() shl 16) or (u(offset + 3).toLong() shl 24)

private fun ByteArray.integer(offset: Int, length: Int, bits: Int = 8): Int {
    var result = 0L
    for (i in 0 until length) {
        val part = u(offset + i)
        if (bits == 7 && part > 127) return -1
        result = (result shl bits) or part.toLong()
    }
    return result.takeIf { it <= Int.MAX_VALUE }?.toInt() ?: -1
}

private fun InputStream.required(length: Int): ByteArray =
    readExactOrNull(length) ?: throw EOFException("Incomplete audio tag header or payload")

private fun InputStream.readExactOrNull(length: Int): ByteArray? {
    val data = ByteArray(length)
    var pos = 0
    while (pos < length) {
        val n = read(data, pos, length - pos)
        if (n < 0) return null
        if (n == 0) throw IOException("Audio tag stream did not advance")
        pos += n
    }
    return data
}

private fun InputStream.skipExact(length: Int) {
    var left = length.toLong()
    while (left > 0) {
        val skipped = skip(left)
        if (skipped > 0) left -= skipped
        else if (read() < 0) throw EOFException("Incomplete audio tag payload")
        else left--
    }
}
