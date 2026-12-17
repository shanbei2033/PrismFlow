package io.github.shanbei2033.prismwave.nativeapp.ui

import java.text.Normalizer
import java.util.Locale

private val artistFeatured=Regex("""[\[(]\s*(?:feat(?:uring)?|ft)\.?\s+([^\])]+)[\])]""",RegexOption.IGNORE_CASE)
private val artistSeparators=Regex("""\s*(?:[,、;|~〜～](?!\s*(?:the (?:creator|producer)|jr\.?|sr\.?)(?:$|[,;、|/]|\s+(?:[&×x]|feat(?:uring)?\.?|ft\.?|vs\.?)\s+))|\s+[&×x]\s+|\s+(?:feat(?:uring)?|ft|vs)\.?\s+|(?<!\bAC)/|/(?!DC\b))\s*""",RegexOption.IGNORE_CASE)
internal fun prismArtistNames(credit:String): List<String> {
    val normalized=Normalizer.normalize(credit,Normalizer.Form.NFKC).trim().replace(Regex("""\s+""")," ")
    if(normalized.isBlank()||normalized.equals("unknown artist",ignoreCase=true)||normalized in listOf("未知艺人","未知艺术家"))return emptyList()
    val split=artistSeparators.split(artistFeatured.replace(normalized){", "+it.groupValues[1]}).map{it.trim()}.filter(String::isNotEmpty)
    return split.distinctBy{it.lowercase(Locale.ROOT)}.ifEmpty{listOf(normalized)}
}
