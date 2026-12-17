package io.github.shanbei2033.prismwave.nativeapp.catalog

internal data class SidecarChild(val id: String, val name: String, val directory: Boolean = false)

internal fun selectLrcChild(audioId: String, children: List<SidecarChild>): String? =
    selectLyricChildren(audioId, children, listOf("lrc")).singleOrNull()?.id

/** Only unambiguous same-name documents in the granted directory, never path guesses. */
internal fun selectLyricChildren(
    audioId: String, children: List<SidecarChild>,
    extensions: List<String> = listOf("yrc", "qrc", "lrc", "txt")
): List<SidecarChild> {
    val audio = children.singleOrNull { it.id == audioId && !it.directory } ?: return emptyList()
    val dot = audio.name.lastIndexOf('.')
    if (dot <= 0) return emptyList()
    return extensions.mapNotNull { extension ->
        val expected = audio.name.substring(0, dot) + "." + extension
        val candidates = children.filter { !it.directory && it.id != audioId && it.name.equals(expected, ignoreCase = true) }
        candidates.singleOrNull { it.name == expected } ?: candidates.singleOrNull()
    }.distinctBy { it.id }
}
