package io.github.shanbei2033.prismwave.nativeapp.catalog

import android.content.ContentResolver
import android.content.Context
import android.net.Uri
import java.io.IOException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext

class EmbeddedLyricsReader(context: Context) {
    private val resolver = context.applicationContext.contentResolver

    suspend fun load(uri: String, isCurrent: () -> Boolean): SidecarLyricsResult = withContext(Dispatchers.IO) {
        fun missing(reason: SidecarFailure) = SidecarLyricsResult.Unavailable(reason)
        if (!isCurrent()) return@withContext missing(SidecarFailure.STALE)
        val document = Uri.parse(uri)
        if (document.scheme != ContentResolver.SCHEME_CONTENT || document.authority.isNullOrBlank())
            return@withContext missing(SidecarFailure.UNSUPPORTED)
        try {
            val text = resolver.openInputStream(document)?.use(::embeddedId3LyricText)
                ?: return@withContext missing(SidecarFailure.IO)
            currentCoroutineContext().ensureActive()
            if (!isCurrent()) missing(SidecarFailure.STALE)
            else if (text.isEmpty()) missing(SidecarFailure.NOT_FOUND)
            else SidecarLyricsResult.Found(text.lines, text.plainLines)
        } catch (_: SecurityException) { missing(SidecarFailure.PERMISSION_LOST) }
          catch (_: IOException) { missing(SidecarFailure.IO) }
          catch (_: IllegalArgumentException) { missing(SidecarFailure.UNSUPPORTED) }
    }
}
