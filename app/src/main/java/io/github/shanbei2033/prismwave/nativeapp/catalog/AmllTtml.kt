package io.github.shanbei2033.prismwave.nativeapp.catalog

import java.io.StringReader
import javax.xml.parsers.SAXParserFactory
import org.xml.sax.Attributes
import org.xml.sax.InputSource
import org.xml.sax.SAXException
import org.xml.sax.helpers.DefaultHandler

private const val TT = "http://www.w3.org/ns/ttml"
private const val META = "http://www.w3.org/ns/ttml#metadata"
private const val ITUNES = "http://music.apple.com/lyric-ttml-internal"
private const val XML_NS = "http://www.w3.org/XML/1998/namespace"
private val forbiddenXml = Regex("""<\s*!\s*(DOCTYPE|ENTITY)""", RegexOption.IGNORE_CASE)
private val decimalClock = Regex("""(?:(?:(\d{1,2}):)?(\d{1,3}):)?(\d{1,4})(?:\.(\d{1,9}))?""")
private val xmlSpaces = Regex("""[ \r\n\t]+""")

// AMLL also uses bare decimal seconds ("0.115") and m:ss.sss, not only W3C clock time.
internal fun amllMillis(raw: String?): Long? {
    val time = raw?.trim()?.takeIf { it.length in 1..24 } ?: return null
    if (time.endsWith("ms")) return time.dropLast(2).toLongOrNull()?.takeIf { it in 0..3_602_000L }
    val parts = decimalClock.matchEntire(time.removeSuffix("s"))?.groupValues ?: return null
    val hours = parts[1].toLongOrNull() ?: 0L
    val mins = parts[2].toLongOrNull() ?: 0L
    val secs = parts[3].toLong()
    if ((parts[1].isNotEmpty() && mins >= 60) || (parts[2].isNotEmpty() && secs >= 60)) return null
    return ((hours * 3600 + mins * 60 + secs) * 1000 + parts[4].take(3).padEnd(3, '0').toLong())
        .takeIf { it <= 3_602_000L }
}

internal data class AmllText(val lines: List<TimedLyric>, val durationMs: Long?)

private fun translationLangPriority(lang: String?): Int {
    val norm = lang?.trim()?.lowercase()?.replace('_', '-').orEmpty()
    return when {
        norm.startsWith("zh-hans") || norm == "zh-cn" || norm == "zh-sg" -> 4
        norm.startsWith("zh") -> 3
        norm.isEmpty() -> 2
        else -> 1
    }
}

/**
 * Parses main vocal lines plus bilingual translations (both inline `<span ttm:role="x-translation">`
 * and Apple `<head><metadata><itunes:translations><itunes:translation><itunes:text for="L1">`)
 * strictly into [TimedLyric.translation] without polluting main vocal [TimedLyric.text] or [TimedLyric.words].
 */
internal fun parseAmllTtml(xml: String): AmllText? {
    if (xml.length !in 1..384 * 1024 || forbiddenXml.containsMatchIn(xml)) return null
    val rawLines = ArrayList<Pair<String?, TimedLyric>>()
    val headTranslations = HashMap<String, Pair<Int, String>>()
    var duration: Long? = null
    var depth = 0
    var body = -1
    var paragraph = -1
    var skip = -1
    var token = -1
    var inlineTransDepth = -1
    var inlineTransPriority = 0
    var bestInlineTransPriority = 0
    var bestInlineTrans: String? = null
    var itunesTranslationDepth = -1
    var itunesTranslationPriority = 0
    var itunesTextDepth = -1
    var itunesTextForKey: String? = null
    val itunesTextBuf = StringBuilder()
    var begin: Long? = null
    var paragraphKey: String? = null
    var start = 0L
    var end = 0L
    var pos = 0
    val text = StringBuilder()
    val inlineTransBuf = StringBuilder()
    val words = ArrayList<TimedLyricWord>()
    var plain = false
    val parser = object : DefaultHandler() {
        override fun resolveEntity(publicId: String?, systemId: String?): InputSource =
            throw SAXException("External content refused")
        override fun startElement(uri: String?, localName: String?, qName: String?, attrs: Attributes) {
            if (++depth > 32) throw SAXException("TTML too deep")
            if (depth == 1 && (uri != TT || localName != "tt")) throw SAXException("Not TTML")
            if (skip != -1) return
            // Capture Apple <itunes:translations><itunes:translation><itunes:text for="L1">
            if (uri == ITUNES) {
                when (localName) {
                    "iTunesMetadata", "translations" -> return
                    "translation" -> {
                        val type = attrs.getValue("type")?.trim()?.lowercase()
                        if (type.isNullOrEmpty() || type == "subtitle" || type == "translation") {
                            itunesTranslationDepth = depth
                            val lang = attrs.getValue(XML_NS, "lang") ?: attrs.getValue("xml:lang") ?: attrs.getValue("lang")
                            itunesTranslationPriority = translationLangPriority(lang)
                        } else {
                            skip = depth
                        }
                        return
                    }
                    "text" -> if (itunesTranslationDepth > 0 && itunesTextDepth == -1) {
                        val forKey = attrs.getValue("for")?.trim()?.takeIf(String::isNotEmpty)
                        if (forKey != null) {
                            itunesTextDepth = depth
                            itunesTextForKey = forKey
                            itunesTextBuf.clear()
                        }
                        return
                    }
                }
                skip = depth
                return
            }
            val role = attrs.getValue(META, "role") ?: attrs.getValue("role")
            if (uri == TT && paragraph > 0 && inlineTransDepth == -1 &&
                (role == "x-translation" || role == "translation")
            ) {
                inlineTransDepth = depth
                val lang = attrs.getValue(XML_NS, "lang") ?: attrs.getValue("xml:lang") ?: attrs.getValue("lang")
                inlineTransPriority = translationLangPriority(lang)
                inlineTransBuf.clear()
                return
            }
            if (uri != TT || role?.startsWith("x-") == true ||
                role in setOf("translation", "background", "romanization")) {
                skip = depth
                return
            }
            when (localName) {
                "body" -> {
                    body = depth
                    duration = amllMillis(attrs.getValue("dur"))
                }
                "p" -> if (body > 0 && paragraph == -1) {
                    paragraph = depth
                    begin = amllMillis(attrs.getValue("begin"))
                    paragraphKey = (attrs.getValue(ITUNES, "key") ?: attrs.getValue("itunes:key"))
                        ?.trim()?.takeIf(String::isNotEmpty)
                    text.clear()
                    inlineTransBuf.clear()
                    bestInlineTrans = null
                    bestInlineTransPriority = 0
                    words.clear()
                    plain = false
                }
                "br" -> if (paragraph > 0 && inlineTransDepth == -1) characters(charArrayOf(' '), 0, 1)
                "span" -> if (paragraph > 0 && token == -1 && inlineTransDepth == -1) {
                    val first = amllMillis(attrs.getValue("begin"))
                    val last = amllMillis(attrs.getValue("end"))
                    if (first != null && last != null && last >= first) {
                        token = depth
                        start = first
                        end = maxOf(last, first + 10L)
                        pos = text.length
                    }
                }
            }
        }
        override fun characters(chars: CharArray, offset: Int, length: Int) {
            if (skip != -1 || length == 0) return
            if (itunesTextDepth > 0) {
                if (itunesTextBuf.length + length > 2048) throw SAXException("Translation too long")
                itunesTextBuf.append(xmlSpaces.replace(String(chars, offset, length), " "))
                return
            }
            if (inlineTransDepth > 0) {
                if (inlineTransBuf.length + length > 2048) throw SAXException("Translation too long")
                inlineTransBuf.append(xmlSpaces.replace(String(chars, offset, length), " "))
                return
            }
            if (paragraph == -1) return
            if (text.length + length > 8192) throw SAXException("Line too long")
            val piece = xmlSpaces.replace(String(chars, offset, length), " ")
            val value = if (text.isEmpty() || text.last() == ' ') piece.removePrefix(" ") else piece
            if (value.isEmpty()) return
            if (token == -1) {
                if (value.isNotBlank()) plain = true
                else if (words.isNotEmpty()) {
                    val last = words.last()
                    words[words.lastIndex] = last.copy(text = last.text + value)
                }
            }
            text.append(value)
        }
        override fun endElement(uri: String?, localName: String?, qName: String?) {
            if (depth == skip) skip = -1
            if (depth == itunesTextDepth) {
                val key = itunesTextForKey
                val translated = itunesTextBuf.toString().trim()
                if (key != null && translated.isNotEmpty()) {
                    val existing = headTranslations[key]
                    if (existing == null || itunesTranslationPriority > existing.first) {
                        headTranslations[key] = itunesTranslationPriority to translated
                    }
                }
                itunesTextDepth = -1
                itunesTextForKey = null
                itunesTextBuf.clear()
            }
            if (depth == itunesTranslationDepth) {
                itunesTranslationDepth = -1
                itunesTranslationPriority = 0
            }
            if (depth == inlineTransDepth) {
                val candidate = inlineTransBuf.toString().trim()
                if (candidate.isNotEmpty() && (bestInlineTrans == null || inlineTransPriority > bestInlineTransPriority)) {
                    bestInlineTrans = candidate
                    bestInlineTransPriority = inlineTransPriority
                }
                inlineTransBuf.clear()
                inlineTransDepth = -1
                inlineTransPriority = 0
            }
            if (depth == token) {
                val part = text.substring(pos)
                if (part.isNotEmpty()) words += TimedLyricWord(start, end, part)
                token = -1
            }
            if (depth == paragraph) {
                val first = begin ?: words.firstOrNull()?.startMs
                if (first != null && text.isNotBlank()) {
                    if (rawLines.size >= 2000) throw SAXException("Too many lyric lines")
                    while (words.isNotEmpty()) {
                        val trimmed = words.last().text.trimEnd()
                        if (trimmed.isEmpty()) words.removeAt(words.lastIndex)
                        else {
                            words[words.lastIndex] = words.last().copy(text = trimmed)
                            break
                        }
                    }
                    val inlineTranslation = bestInlineTrans?.takeIf(String::isNotEmpty)
                    val row = TimedLyric(first, text.toString().trim(), words.toList(), inlineTranslation)
                    rawLines += paragraphKey to (if (plain || !row.hasWordTiming) row.copy(words = emptyList()) else row)
                }
                paragraph = -1
                paragraphKey = null
            }
            if (depth == body) body = -1
            depth--
        }
    }
    return try {
        val reader = SAXParserFactory.newInstance().apply { isNamespaceAware = true }.newSAXParser().xmlReader
        reader.setFeature("http://xml.org/sax/features/external-general-entities", false)
        reader.setFeature("http://xml.org/sax/features/external-parameter-entities", false)
        reader.entityResolver = parser
        reader.contentHandler = parser
        reader.errorHandler = parser
        reader.parse(InputSource(StringReader(xml)))
        val lines = rawLines.map { (key, row) ->
            if (!row.translation.isNullOrBlank() || key == null) row
            else headTranslations[key]?.second?.let { row.copy(translation = it) } ?: row
        }.sortedBy { it.startMs }
        if (lines.isEmpty()) null else AmllText(lines, duration)
    } catch (_: Exception) { null }
}

