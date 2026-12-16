package io.github.shanbei2033.prismwave.nativeapp.ui

import android.animation.ValueAnimator
import android.graphics.Bitmap
import android.net.Uri
import android.util.LruCache
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.platform.LocalContext
import androidx.core.graphics.drawable.toBitmap
import androidx.lifecycle.compose.LifecycleResumeEffect
import coil.imageLoader
import coil.request.ImageRequest
import coil.request.SuccessResult
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.sin

private val paletteCache = LruCache<String,PrismPalette>(64)

@Composable
internal fun rememberPrismPalette(uri: String?, identity: String, retainDuringLoad: Boolean = false): State<PrismPalette> {
    val context=LocalContext.current.applicationContext
    val fallback=remember(identity){identityPalette(identity)}
    return produceState(fallback,uri,identity,retainDuringLoad) {
        if(!retainDuringLoad || uri.isNullOrBlank()) value=fallback
        if(uri.isNullOrBlank())return@produceState
        val result=withTimeoutOrNull(1600L) { withContext(Dispatchers.IO) {
            val parsed=Uri.parse(uri)
            // Local import art names are stable; include an observable file revision when a file is replaced.
            val fileRevision=if(parsed.scheme=="file")parsed.path?.let{p->java.io.File(p).let{ f-> f.lastModified().toString()+":"+f.length() }} else null
            val key=uri+"|"+(fileRevision?: "")
            paletteCache.get(key)?:runCatching {
                val request=ImageRequest.Builder(context).data(uri).size(48,48).allowHardware(false).build()
                val result=context.imageLoader.execute(request) as? SuccessResult ?: return@runCatching null
                val bmp=result.drawable.toBitmap(48,48,Bitmap.Config.ARGB_8888)
                val pixels=IntArray(48*48);bmp.getPixels(pixels,0,48,0,0,48,48)
                // Use the source as fallback seed for all realizations of the same cached cover.
                extractPalette(48,48,pixels,key).also { paletteCache.put(key,it) }
            }.getOrElse { error -> if(error is kotlinx.coroutines.CancellationException)throw error else null }
        } }
        value=result?:fallback
    }
}

internal fun PrismSwatch.color()=Color.hsl(hue,saturation,lightness)

@Composable
internal fun PrismAmbientField(modifier: Modifier, palette: PrismPalette, dark: Boolean, playing: Boolean) {
    var resumed by remember { mutableStateOf(false) }
    LifecycleResumeEffect(Unit) { resumed=true; onPauseOrDispose { resumed=false } }
    val moving=resumed && playing && ValueAnimator.areAnimatorsEnabled()
    val left by animateColorAsState(palette.left.color(), tween(480), label="left cover color")
    val right by animateColorAsState(palette.right.color(), tween(480), label="right cover color")
    val lower by animateColorAsState(palette.lower.color(), tween(480), label="lower cover color")
    // Hold the last rendered phase on pause or background. Resume from the same phase without
    // globally invalidating the Compose layout or stepping back to phase zero.
    val phaseClock=remember { mutableFloatStateOf(0f) }
    LaunchedEffect(moving) {
        if (!moving) return@LaunchedEffect
        val baseTime = withFrameNanos { it }
        val original = phaseClock.floatValue
        while (true) withFrameNanos { tick ->
            phaseClock.floatValue = (original + (tick-baseTime) / 22_000_000_000f) % 1f
        }
    }
    Canvas(modifier) {
        val phase=phaseClock.floatValue
        val a=(phase*2f*PI).toFloat()
        val width=size.width;val height=size.height
        if(width<=0f||height<=0f)return@Canvas
        val floor=if(dark)Color(0xFF10121A)else Color(0xFFF4F4FC)
        val weight=if(dark).58f else .20f
        val c0=lerp(floor,left,weight)
        val c1=lerp(floor,right,weight*.88f)
        val c2=lerp(floor,lower,weight*.70f)
        drawRect(Brush.linearGradient(listOf(c0,c1,c2),start=Offset(0f,height*.12f),end=Offset(width,height*.83f)))
        val drift=Offset(width*(.31f+sin(a)*.22f),height*(.28f+cos(a)*.16f))
        drawRect(Brush.radialGradient(listOf(right.copy(alpha=if(dark).25f else .16f),Color.Transparent),
            center=drift,radius=maxOf(width,height)*.64f))
        val band=width*(.29f+sin(a)*.42f)
        drawRect(Brush.linearGradient(listOf(Color.Transparent,lower.copy(alpha=if(dark).14f else .10f),Color.Transparent),
            start=Offset(band-width*.65f,0f),end=Offset(band+width*.52f,height*.45f)))
        drawRect(Brush.verticalGradient(listOf(floor.copy(alpha=.12f),Color.Transparent,floor.copy(alpha=if(dark).72f else .53f))))
    }
}

@Composable
internal fun PrismGeneratedCover(modifier: Modifier, identity: String, source: String?, subdued: Boolean = false) {
    val palette by rememberPrismPalette(source,identity)
    val ink=palette.colors.map { it.color() }
    Canvas(modifier) {
        if(size.width<=0||size.height<=0)return@Canvas
        val weight=if(subdued).34f else .83f
        val base=Color(0xFF303847)
        val shade=ink.map { lerp(base,it,weight) }
        val dx=(identity.hashCode().toUInt()%79u).toFloat()/100f+.1f
        drawRect(Brush.linearGradient(listOf(shade[0],shade[1],shade[2]),start=Offset(dx*size.width,0f),end=Offset((1f-dx)*size.width,size.height)))
        drawRect(Brush.radialGradient(listOf(ink[2].copy(alpha=if(subdued).19f else .48f),Color.Transparent),
            center=Offset(size.width*.78f,size.height*.34f),radius=maxOf(size.width,size.height)*.65f))
        drawRect(Brush.linearGradient(listOf(Color.Transparent,Color(0x28080A12),Color.Transparent),
            start=Offset(0f,size.height*.10f),end=Offset(size.width*.82f,size.height*.89f)))
    }
}

