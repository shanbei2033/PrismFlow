package io.github.shanbei2033.prismwave.nativeapp.ui

internal data class PrismSwatch(val hue: Float, val saturation: Float, val lightness: Float)
internal data class PrismPalette(val left: PrismSwatch, val right: PrismSwatch, val lower: PrismSwatch) {
    val colors: List<PrismSwatch> get() = listOf(left, right, lower)
}

/** Three spatial samples inspired by the desktop color field. Neutral art stays neutral. */
internal fun extractPalette(width: Int, height: Int, argb: IntArray, seed: String): PrismPalette {
    if (width <= 0 || height <= 0 || width.toLong() * height > argb.size) return identityPalette(seed)
    val regions = arrayOf(floatArrayOf(0f,0f,.55f,.55f),floatArrayOf(.45f,0f,1f,.58f),floatArrayOf(.18f,.42f,.82f,1f))
    val result = regions.map { (left, top, right, bottom) ->
        val x0 = (left * width).toInt().coerceIn(0,width-1)
        val x1 = (right * width).toInt().coerceIn(x0+1,width)
        val y0 = (top * height).toInt().coerceIn(0,height-1)
        val y1 = (bottom * height).toInt().coerceIn(y0+1,height)
        var red=0L
        var green=0L
        var blue=0L
        var count=0
        var sawOpaque=false
        for (y in y0 until y1 step maxOf(1,(y1-y0)/12)) for (x in x0 until x1 step maxOf(1,(x1-x0)/12)) {
            val p = argb[y*width+x]
            if ((p ushr 24) < 24) continue
            sawOpaque=true
            val r=(p shr 16) and 255; val g=(p shr 8) and 255; val b=p and 255
            val brightness=(maxOf(r,g,b)+minOf(r,g,b))*.5f
            if (brightness < 13f || brightness > 244f) continue
            red += r; green += g; blue += b; count++
        }
        if (count == 0) {
            if(sawOpaque) PrismSwatch(0f,0f,.34f) else null
        } else toHsl(red.toFloat()/count/255f,green.toFloat()/count/255f,blue.toFloat()/count/255f).let {
            it.copy(
                saturation=if(it.saturation<.08f)0f else (it.saturation*1.4f).coerceIn(.20f,.86f),
                lightness=(it.lightness*1.12f).coerceIn(.32f,.60f)
            )
        }
    }
    val firstColor=result.firstNotNullOfOrNull { it } ?: return identityPalette(seed)
    val a=result[0]?:firstColor
    val b=diverge(result[1]?:firstColor,listOf(a),18f,.095f)
    val c=diverge(result[2]?:firstColor,listOf(a,b),-19f,-.105f)
    return PrismPalette(a,b,c)
}

internal fun identityPalette(seed: String): PrismPalette {
    val h = ((seed.hashCode().toUInt() % 360u).toInt()).toFloat()
    return PrismPalette(PrismSwatch(wrap(h-14f),.53f,.38f),PrismSwatch(wrap(h+26f),.59f,.56f),PrismSwatch(wrap(h-46f),.44f,.44f))
}

private fun diverge(color: PrismSwatch, from: List<PrismSwatch>, shift: Float, light: Float): PrismSwatch {
    val close=from.any { other ->
        val hueDifference=kotlin.math.abs(other.hue-color.hue).let { minOf(it,360f-it) }
        kotlin.math.abs(other.lightness-color.lightness)<.075f &&
        kotlin.math.abs(other.saturation-color.saturation)<.14f &&
        (color.saturation<.08f || hueDifference<19f)
    }
    if(!close) return color
    return color.copy(hue=if(color.saturation==0f)0f else wrap(color.hue+shift),
        lightness=(color.lightness+light).coerceIn(.23f,.70f))
}
private fun wrap(value: Float)=(value+360f)%360f
private fun toHsl(r: Float,g: Float,b: Float): PrismSwatch {
    val max=maxOf(r,g,b);val min=minOf(r,g,b);val delta=max-min
    val l=(max+min)*.5f
    if(delta<.0001f)return PrismSwatch(0f,0f,l)
    val h=when(max){r->(g-b)/delta;g->2f+(b-r)/delta;else->4f+(r-g)/delta}*60f
    return PrismSwatch(wrap(h),delta/(1f-kotlin.math.abs(2f*l-1f)).coerceAtLeast(.0001f),l)
}

