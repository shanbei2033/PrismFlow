package io.github.shanbei2033.prismwave.nativeapp.ui

internal data class PrismSwatch(val hue: Float, val saturation: Float, val lightness: Float)
internal data class PrismPalette(val left: PrismSwatch, val right: PrismSwatch, val lower: PrismSwatch) {
    val colors: List<PrismSwatch> get() = listOf(left, right, lower)
}

/** Retain both photographic neutrals and smaller, genuine cover accents. A single
 * uniform hue is varied only in lightness; no unrelated hue is invented. */
internal fun extractPalette(width: Int, height: Int, argb: IntArray, seed: String): PrismPalette {
    if (width <= 0 || height <= 0 || width.toLong() * height > argb.size) return identityPalette(seed)
    class Bucket {
        var count = 0
        var r = 0
        var g = 0
        var b = 0
        fun average() = toHsl(r / (255f * count), g / (255f * count), b / (255f * count))
    }
    val buckets = mutableMapOf<Int, Bucket>()
    var weight = 0
    for (y in 0 until height step maxOf(1, height / 48)) {
        for (x in 0 until width step maxOf(1, width / 48)) {
            val p = argb[y * width + x]
            if (p ushr 24 < 160) continue
            val r = (p shr 16) and 255
            val g = (p shr 8) and 255
            val b = p and 255
            val tone = toHsl(r / 255f, g / 255f, b / 255f)
            val lightBin = (tone.lightness * 6).toInt().coerceIn(0, 5)
            // A slight color cast should not crowd genuine cover accent bins.
            val hasChroma = maxOf(r, g, b) - minOf(r, g, b) >= 23 && tone.saturation >= .16f
            val colorBin = if (hasChroma) 1 + (wrap(tone.hue + 12f) / 30f).toInt() else 0
            val bucket = buckets.getOrPut(colorBin * 6 + lightBin) { Bucket() }
            bucket.r += r; bucket.g += g; bucket.b += b; bucket.count++
            weight++
        }
    }
    val ranked = buckets.entries.sortedWith(compareByDescending<Map.Entry<Int, Bucket>> { it.value.count }
        .thenBy { it.key })
    val largest = ranked.firstOrNull() ?: return identityPalette(seed)
    val candidates = ranked.filter { it.value.count >= (weight / 30).coerceAtLeast(1) }
        .map { it.key to it.value.average() }
    val base = largest.value.average()
    val accent = candidates.firstOrNull { (key, color) -> key >= 6 && differs(color, base) }?.second
    val secondary = candidates.firstOrNull { (_, color) ->
        differs(color, base) && (accent == null || differs(color, accent))
    }?.second
    fun soften(color: PrismSwatch) = color.copy(
        hue = if (color.saturation < .09f) 0f else color.hue,
        saturation = if (color.saturation < .09f) 0f else color.saturation.coerceAtMost(.83f),
        lightness = color.lightness.coerceIn(.11f, .89f),
    )
    val a = soften(base)
    val lighter = base.lightness < .57f
    val second = accent ?: secondary
    val b = second?.let(::soften) ?: a.copy(lightness = (a.lightness + if (lighter) .15f else -.15f).coerceIn(.11f, .89f))
    val c = if (accent != null && secondary != null) soften(secondary)
        else if (accent != null) a.copy(lightness = (a.lightness + if (lighter) .15f else -.15f).coerceIn(.11f, .89f))
        else if (secondary != null) a.copy(lightness = (a.lightness + if (lighter) .13f else -.13f).coerceIn(.11f, .89f))
        else a.copy(lightness = (a.lightness + if (lighter) .29f else -.29f).coerceIn(.11f, .89f))
    return PrismPalette(a, b, c)
}

internal fun identityPalette(seed: String): PrismPalette {
    val h = ((seed.hashCode().toUInt() % 360u).toInt()).toFloat()
    return PrismPalette(PrismSwatch(wrap(h-14f),.53f,.38f),PrismSwatch(wrap(h+26f),.59f,.56f),PrismSwatch(wrap(h-46f),.44f,.44f))
}

private fun differs(color: PrismSwatch, other: PrismSwatch): Boolean {
    val hue = kotlin.math.abs(other.hue - color.hue).let { minOf(it, 360f - it) }
    return kotlin.math.abs(other.lightness - color.lightness) >= .16f ||
        kotlin.math.abs(other.saturation - color.saturation) >= .15f ||
        (minOf(other.saturation, color.saturation) >= .16f && hue >= 24f)
}
private fun wrap(value: Float)=(value+360f)%360f
private fun toHsl(r: Float,g: Float,b: Float): PrismSwatch {
    val max=maxOf(r,g,b);val min=minOf(r,g,b);val delta=max-min
    val l=(max+min)*.5f
    if(delta<.0001f)return PrismSwatch(0f,0f,l)
    val h=when(max){r->(g-b)/delta;g->2f+(b-r)/delta;else->4f+(r-g)/delta}*60f
    return PrismSwatch(wrap(h),delta/(1f-kotlin.math.abs(2f*l-1f)).coerceAtLeast(.0001f),l)
}

