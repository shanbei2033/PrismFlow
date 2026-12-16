package io.github.shanbei2033.prismwave.nativeapp.catalog

data class TimedLyric(val startMs: Long, val text: String)

/** Parses timestamps only from a user-provided LRC, not from song name or service data. */
fun parseLrc(contents: String): List<TimedLyric> {
    if (contents.length > 512 * 1024) return emptyList()
    val timestamp = Regex("\\[(\\d{1,4}):([0-5]\\d)(?:[.:](\\d{1,3}))?]")
    val offset = Regex("(?im)^\\[offset:([+-]?\\d{1,8})]\\s*$")
        .find(contents)?.groupValues?.get(1)?.toLongOrNull() ?: 0L
    return contents.lineSequence().flatMap { line ->
        val matches = timestamp.findAll(line).toList()
        if (matches.isEmpty()) emptySequence()
        else {
            val text = line.substring(matches.last().range.last + 1).trim()
            matches.asSequence().map {
                val fraction = it.groupValues[3].padEnd(3, '0').toLong()
                val position = (it.groupValues[1].toLong() * 60 + it.groupValues[2].toLong()) * 1000L + fraction
                TimedLyric((position + offset).coerceAtLeast(0), text)
            }
        }
    }.take(10_000).sortedBy(TimedLyric::startMs).toList()
}
