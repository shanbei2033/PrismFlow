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
    data class Found(val lines: List<TimedLyric>) : SidecarLyricsResult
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
                while (it.moveToNext()) {
                    currentCoroutineContext().ensureActive()
                    if (!isCurrent()) return@withContext unavailable(SidecarFailure.STALE)
                    if (it.position >= 10_000) return@withContext unavailable(SidecarFailure.LIMIT)
                    val id = it.getString(0) ?: continue
                    val name = it.getString(1) ?: continue
                    children += SidecarChild(id, name, it.getString(2) == DocumentsContract.Document.MIME_TYPE_DIR)
                }
            }
            val sidecar = selectLrcChild(audioId, children) ?: return@withContext unavailable(SidecarFailure.NOT_FOUND)
            if (!isCurrent()) return@withContext unavailable(SidecarFailure.STALE)
            val stream = resolver.openInputStream(DocumentsContract.buildDocumentUriUsingTree(tree, sidecar))
                ?: return@withContext unavailable(SidecarFailure.IO)
            val content = stream.use {
                val bytes = ByteArrayOutputStream()
                val buffer = ByteArray(8192)
                while (true) {
                    currentCoroutineContext().ensureActive()
                    if (!isCurrent()) return@withContext unavailable(SidecarFailure.STALE)
                    val n = it.read(buffer)
                    if (n < 0) break
                    if (bytes.size() + n > 512 * 1024) return@withContext unavailable(SidecarFailure.LIMIT)
                    bytes.write(buffer, 0, n)
                }
                val raw = bytes.toByteArray()
                when {
                    raw.size >= 2 && raw[0] == 0xff.toByte() && raw[1] == 0xfe.toByte() ->
                        String(raw, 2, raw.size - 2, Charsets.UTF_16LE)
                    raw.size >= 2 && raw[0] == 0xfe.toByte() && raw[1] == 0xff.toByte() ->
                        String(raw, 2, raw.size - 2, Charsets.UTF_16BE)
                    else -> raw.decodeToString().removePrefix("\uFEFF")
                }
            }
            val lines = parseLrc(content).filter { it.text.isNotBlank() }
            if (!isCurrent()) unavailable(SidecarFailure.STALE)
            else if (lines.isEmpty()) unavailable(SidecarFailure.INVALID)
            else SidecarLyricsResult.Found(lines)
        } catch (_: SecurityException) { unavailable(SidecarFailure.PERMISSION_LOST) }
          catch (_: UnsupportedOperationException) { unavailable(SidecarFailure.UNSUPPORTED) }
          catch (_: IllegalArgumentException) { unavailable(SidecarFailure.UNSUPPORTED) }
          catch (_: IOException) { unavailable(SidecarFailure.IO) }
    }
}
