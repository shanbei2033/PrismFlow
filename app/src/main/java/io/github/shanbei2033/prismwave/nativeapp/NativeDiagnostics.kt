package io.github.shanbei2033.prismwave.nativeapp

import android.content.ContentValues
import android.content.Context
import android.provider.MediaStore
import io.github.shanbei2033.prismwave.nativeapp.catalog.CatalogMetadataStats
import io.github.shanbei2033.prismwave.nativeapp.catalog.OnlineLookupDiagnostic
import io.github.shanbei2033.prismwave.nativeapp.catalog.toSanitizedLine
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.UUID

/** Deliberate allowlist: there is no URI, song, account, token or file path logging. */
internal enum class NativeEvent { Started, LocalRoute, ConnectedRoute, CatalogImported, CatalogImportError, MediaUnavailable, LogExported,
    HomeOffline, HomeTimeout, HomeHttp, HomeTls, HomeNetwork, HomeFormat, HomeSchema, HomeSize, HomeEmpty, HomeCached, HomeLoaded }

internal class NativeDiagnostics(private val context: Context) {
    private val entries = ArrayDeque<String>()
    fun record(event: NativeEvent) {
        synchronized(entries) {
            if (entries.size == 500) entries.removeFirst()
            entries.addLast("${System.currentTimeMillis()} ${event.name}")
        }
    }

    fun recordCatalogMetadata(stats: CatalogMetadataStats) {
        synchronized(entries) {
            if (entries.size == 500) entries.removeFirst()
            entries.addLast("${System.currentTimeMillis()} CatalogMetadata recovered=${stats.fallbackRecovered}" +
                " noTagsDetected=${stats.noTagsDetected} partial=${stats.partialTags}" +
                " cursorOrLookup=${stats.lookupIssues} reader=${stats.readerIssues}" +
                " permission=${stats.permissionFailures} unreadable=${stats.readFailures}")
        }
    }

    fun recordOnlineLookup(diagnostic: OnlineLookupDiagnostic) {
        synchronized(entries) {
            if (entries.size == 500) entries.removeFirst()
            entries.addLast("${System.currentTimeMillis()} ${diagnostic.toSanitizedLine()}")
        }
    }

    suspend fun export(): String = withContext(Dispatchers.IO) {
        val time = SimpleDateFormat("yyyyMMdd-HHmmss", Locale.ROOT).format(Date())
        val name = "PrismWave-Native-$time-${UUID.randomUUID().toString().take(6)}.txt"
        val resolver = context.contentResolver
        val uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, ContentValues().apply {
            put(MediaStore.Downloads.DISPLAY_NAME, name)
            put(MediaStore.Downloads.MIME_TYPE, "text/plain")
            put(MediaStore.Downloads.RELATIVE_PATH, "Download/PrismWave")
            put(MediaStore.Downloads.IS_PENDING, 1)
        }) ?: error("Unable to create export")
        try {
            val text = synchronized(entries) { entries.joinToString("\n", postfix = "\n") }
            resolver.openOutputStream(uri, "w")?.use { it.write(text.toByteArray()) }
                ?: error("Unable to open export")
            check(resolver.update(uri, ContentValues().apply {
                put(MediaStore.Downloads.IS_PENDING, 0)
            }, null, null) > 0)
        } catch (error: Throwable) {
            runCatching { resolver.delete(uri, null, null) }
            throw error
        }
        name
    }
}
