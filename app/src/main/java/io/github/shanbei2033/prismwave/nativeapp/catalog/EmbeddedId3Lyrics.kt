package io.github.shanbei2033.prismwave.nativeapp.catalog

import java.io.InputStream

private const val MaxTag = 14 * 1024 * 1024
private const val MaxLyricFrame = 512 * 1024

/** Read only the leading, unsplit ID3v2.3/v2.4 tag. Non-timed lyrics are not made up. */
internal fun embeddedId3Lyrics(input: InputStream): List<TimedLyric> = embeddedId3LyricText(input).lines

internal fun embeddedId3LyricText(input: InputStream): LocalLyricText {
    fun exact(length: Int): ByteArray? {
        val bytes = ByteArray(length)
        var i = 0
        while (i < length) {
            val n = input.read(bytes, i, length - i)
            if (n <= 0) return null
            i += n
        }
        return bytes
    }
    fun skipBytes(length: Int): Boolean {
        var remaining = length.toLong()
        while (remaining > 0) {
            val skipped = input.skip(remaining)
            if (skipped > 0) remaining -= skipped
            else if (input.read() < 0) return false
            else remaining--
        }
        return true
    }
    val header = exact(10) ?: return LocalLyricText()
    if (header.copyOfRange(0, 3).decodeToString() != "ID3") return LocalLyricText()
    val version = header[3].toInt()
    val flags = header[5].toInt() and 0xff
    val allowedFlags = if (version == 4) 0x10 else 0
    if (version !in 3..4 || (flags and allowedFlags.inv()) != 0) return LocalLyricText()
    val length = tagInt(header, 6, true).takeIf { it in 1..MaxTag } ?: return LocalLyricText()
    var remaining = length
    var lrc = LocalLyricText()
    while (remaining >= 10) {
        val frameHeader = exact(10) ?: break
        remaining -= 10
        if (frameHeader[0].toInt() == 0) break
        val name = frameHeader.copyOfRange(0, 4).decodeToString()
        val size = tagInt(frameHeader, 4, version == 4)
        if (size <= 0 || size > remaining) break
        remaining -= size
        if (frameHeader[9].toInt() == 0 && name in listOf("USLT", "SYLT") && size <= MaxLyricFrame) {
            val data = exact(size) ?: break
            val result = if (name == "SYLT") LocalLyricText(synchronizedWords(data)) else lrcFrame(data)
            if (result.lines.hasWordTiming) return result
            if (result.quality > lrc.quality || name == "SYLT" && result.quality == 2) lrc = result
        } else if (!skipBytes(size)) {
            break
        }
    }
    return lrc
}

private fun tagInt(bytes: ByteArray, start: Int, sync: Boolean): Int {
    var n = 0L
    repeat(4) {
        val b = bytes[start + it].toInt() and 255
        if (sync && b > 127) return -1
        n = (n shl if (sync) 7 else 8) or b.toLong()
    }
    return if (n <= Int.MAX_VALUE) n.toInt() else -1
}

private class Id3Text(private val bytes: ByteArray, private val encoding: Int) {
    private val step = if (encoding == 1 || encoding == 2) 2 else 1
    private var inferredUtf16: java.nio.charset.Charset? = null
    fun field(pos: Int): Pair<String, Int>? {
        var i = pos
        while (i + step <= bytes.size) {
            if (bytes[i] == 0.toByte() && (step == 1 || bytes[i + 1] == 0.toByte()))
                return decode(pos, i) to (i + step)
            i += step
        }
        return null
    }
    fun decode(from: Int, to: Int): String {
        val len = to - from
        val charset = when (encoding) {
            0 -> Charsets.ISO_8859_1
            1 -> {
                if (len >= 2) {
                    val b0 = bytes[from].toInt() and 0xff
                    val b1 = bytes[from + 1].toInt() and 0xff
                    when {
                        b0 == 0xff && b1 == 0xfe -> Charsets.UTF_16LE.also { inferredUtf16 = it }
                        b0 == 0xfe && b1 == 0xff -> Charsets.UTF_16BE.also { inferredUtf16 = it }
                        else -> inferredUtf16 ?: Charsets.UTF_16
                    }
                } else inferredUtf16 ?: Charsets.UTF_16
            }
            2 -> Charsets.UTF_16BE
            else -> Charsets.UTF_8
        }
        return String(bytes, from, len, charset).removePrefix("\uFEFF")
    }
}

private fun lrcFrame(data: ByteArray): LocalLyricText {
    if (data.size < 5 || data[0].toInt() !in 0..3) return LocalLyricText()
    val reader = Id3Text(data, data[0].toInt())
    val next = reader.field(4)?.second ?: return LocalLyricText()
    return parseLocalLyricText(reader.decode(next, data.size).trimEnd('\u0000'))
}

private fun synchronizedWords(data: ByteArray): List<TimedLyric> {
    // Format 2 uses milliseconds (format 1 uses MPEG frame counts); content type 1 is lyrics.
    if (data.size < 8 || data[0].toInt() !in 0..3 || data[4].toInt() != 2 || data[5].toInt() != 1) return emptyList()
    val reader = Id3Text(data, data[0].toInt())
    var i = reader.field(6)?.second ?: return emptyList()
    val events = ArrayList<TimedLyric>()
    while (i < data.size && events.size < 10_000) {
        val (text, next) = reader.field(i) ?: return emptyList()
        if (next + 4 > data.size) return emptyList()
        val time = tagInt(data, next, false)
        if (time < 0 || (events.lastOrNull()?.startMs ?: 0) > time) return emptyList()
        if (text.isNotBlank()) events.add(TimedLyric(time.toLong(), text.trim()))
        i = next + 4
    }
    return events
}
