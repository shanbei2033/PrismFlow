package io.github.shanbei2033.prismwave.nativeapp.catalog

import android.content.ContentResolver
import android.content.Context
import android.net.Uri
import android.provider.DocumentsContract
import java.io.ByteArrayOutputStream
import java.io.IOException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext

data class TreeLyricLocation(val documentUri: String, val parentId: String)

enum class SidecarFailure { NOT_FOUND, UNSUPPORTED, PERMISSION_LOST, INVALID, LIMIT, IO, STALE }
sealed interface SidecarLyricsResult {
    data class Found(val lines: List<TimedLyric>, val plainLines: List<String> = emptyList()) : SidecarLyricsResult
    data class Unavailable(val reason: SidecarFailure) : SidecarLyricsResult
}

/** Called only for existing app-catalog tracks. Does not request permissions, scan a root or override a user's LRC. */
class LocalSidecarLyrics(context: Context) {
    private val resolver = context.applicationContext.contentResolver

    suspend fun load(trackUri: String, indexed: TreeLyricLocation? = null, isCurrent: () -> Boolean): SidecarLyricsResult = withContext(Dispatchers.IO) {
        fun unavailable(reason: SidecarFailure) = SidecarLyricsResult.Unavailable(reason)
        try {
            currentCoroutineContext().ensureActive()
            if (!isCurrent()) return@withContext unavailable(SidecarFailure.STALE)
            val audio = Uri.parse(indexed?.documentUri ?: trackUri)
            if (audio.scheme != ContentResolver.SCHEME_CONTENT || !DocumentsContract.isTreeUri(audio))
                return@withContext unavailable(SidecarFailure.UNSUPPORTED)
            val authority = audio.authority ?: return@withContext unavailable(SidecarFailure.INVALID)
            val treeId = DocumentsContract.getTreeDocumentId(audio)
            val audioId = DocumentsContract.getDocumentId(audio)
            val tree = DocumentsContract.buildTreeDocumentUri(authority, treeId)
            if (resolver.persistedUriPermissions.none { it.isReadPermission && it.uri == tree })
                return@withContext unavailable(SidecarFailure.PERMISSION_LOST)
            // The scanner records proven parent membership; old catalogs can still use the provider path.
            val parent = indexed?.parentId ?: run {
                val path = DocumentsContract.findDocumentPath(resolver, audio)?.path
                    ?: return@withContext unavailable(SidecarFailure.UNSUPPORTED)
                if (path.size < 2 || path.first() != treeId || path.last() != audioId)
                    return@withContext unavailable(SidecarFailure.UNSUPPORTED)
                path[path.lastIndex - 1]
            }
            val columns = arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                DocumentsContract.Document.COLUMN_DISPLAY_NAME, DocumentsContract.Document.COLUMN_MIME_TYPE)
            val children = ArrayList<SidecarChild>()
            val cursor = resolver.query(DocumentsContract.buildChildDocumentsUriUsingTree(tree, parent),
                columns, null, null, null) ?: return@withContext unavailable(SidecarFailure.IO)
            cursor.use {
                val idCol = it.getColumnIndex(DocumentsContract.Document.COLUMN_DOCUMENT_ID)
                val nameCol = it.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
                val mimeCol = it.getColumnIndex(DocumentsContract.Document.COLUMN_MIME_TYPE)
                if (idCol < 0 || nameCol < 0) return@withContext unavailable(SidecarFailure.IO)
                while (it.moveToNext()) {
                    currentCoroutineContext().ensureActive()
                    if (!isCurrent()) return@withContext unavailable(SidecarFailure.STALE)
                    if (it.position >= 10_000) return@withContext unavailable(SidecarFailure.LIMIT)
                    val id = if (!it.isNull(idCol)) it.getString(idCol) else null
                    val name = if (!it.isNull(nameCol)) it.getString(nameCol) else null
                    if (id == null || name == null) continue
                    val mime = if (mimeCol >= 0 && !it.isNull(mimeCol)) it.getString(mimeCol) else null
                    children += SidecarChild(id, name, mime == DocumentsContract.Document.MIME_TYPE_DIR)
                }
            }
            val candidates = selectLyricChildren(audioId, children)
            var best = LocalLyricText()
            var failure = SidecarFailure.NOT_FOUND
            for (sidecar in candidates) {
                currentCoroutineContext().ensureActive()
                if (!isCurrent()) return@withContext unavailable(SidecarFailure.STALE)
                val text = try {
                    val uri = DocumentsContract.buildDocumentUriUsingTree(tree, sidecar.id)
                    resolver.openInputStream(uri)?.use { input ->
                        val bytes = ByteArrayOutputStream()
                        val buffer = ByteArray(8192)
                        while (true) {
                            currentCoroutineContext().ensureActive()
                            if (!isCurrent()) return@withContext unavailable(SidecarFailure.STALE)
                            val n = input.read(buffer)
                            if (n < 0) break
                            if (bytes.size() + n > 512 * 1024) {
                                failure = SidecarFailure.LIMIT
                                return@use null
                            }
                            bytes.write(buffer, 0, n)
                        }
                        val decoded = decodeLocalLyricText(bytes.toByteArray())
                        // Do not display encrypted/binary wrappers as plain-text lyrics.
                        if (sidecar.name.substringAfterLast('.').lowercase() in setOf("qrc", "yrc") &&
                            !decoded.lines.hasWordTiming) LocalLyricText() else decoded
                    }
                } catch (_: SecurityException) { failure = SidecarFailure.PERMISSION_LOST; null }
                  catch (_: IOException) { failure = SidecarFailure.IO; null }
                  catch (_: IllegalArgumentException) { failure = SidecarFailure.INVALID; null }
                if (text == null) {
                    if (failure == SidecarFailure.NOT_FOUND) failure = SidecarFailure.IO
                    continue
                }
                if (text.isEmpty()) failure = SidecarFailure.INVALID
                if (text.quality > best.quality) best = text
                if (best.lines.hasWordTiming) break
            }
            if (!isCurrent()) unavailable(SidecarFailure.STALE)
            else if (best.isEmpty()) unavailable(failure)
            else SidecarLyricsResult.Found(best.lines, best.plainLines)
        } catch (_: SecurityException) { unavailable(SidecarFailure.PERMISSION_LOST) }
          catch (_: UnsupportedOperationException) { unavailable(SidecarFailure.UNSUPPORTED) }
          catch (_: IllegalArgumentException) { unavailable(SidecarFailure.UNSUPPORTED) }
          catch (_: IOException) { unavailable(SidecarFailure.IO) }
    }
}
