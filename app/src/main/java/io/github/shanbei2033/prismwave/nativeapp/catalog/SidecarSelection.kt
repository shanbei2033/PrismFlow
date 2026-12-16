package io.github.shanbei2033.prismwave.nativeapp.catalog

internal data class SidecarChild(val id: String, val name: String, val directory: Boolean = false)

internal fun selectLrcChild(audioId: String, children: List<SidecarChild>): String? {
    val audio = children.singleOrNull { it.id == audioId && !it.directory } ?: return null
    val dot = audio.name.lastIndexOf('.')
    if (dot <= 0) return null
    val expected = audio.name.substring(0, dot) + ".lrc"
    val candidates = children.filter { !it.directory && it.id != audioId && it.name.equals(expected, ignoreCase = true) }
    return candidates.singleOrNull { it.name == expected }?.id ?: candidates.singleOrNull()?.id
}
