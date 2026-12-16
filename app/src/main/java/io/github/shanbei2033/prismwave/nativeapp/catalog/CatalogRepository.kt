package io.github.shanbei2033.prismwave.nativeapp.catalog

import android.content.ContentResolver
import android.content.Context
import android.content.Intent
import android.database.Cursor
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.util.AtomicFile
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.FileNotFoundException
import java.io.IOException
import java.security.MessageDigest
import java.util.Locale

/**
 * Safely imports explicit ACTION_OPEN_DOCUMENT or ACTION_OPEN_DOCUMENT_TREE choices.
 * No MediaStore enumeration, network search, provider login, or music-file writes.
 * Keep one instance per app process; serializers and metadata reads run off the UI thread.
 */
class CatalogRepository(context: Context) {
    private val app = context.applicationContext
    private val resolver = app.contentResolver
    private val stateFile = AtomicFile(File(app.filesDir, "catalog-v1.json"))
    private val coverDir = File(app.cacheDir, "catalog-cover-v1")
    private val lock = Mutex()
    private val allowedAudioExtensions = setOf("mp3", "flac", "m4a", "mp4", "aac", "ogg", "opus", "wav", "mka", "wma", "aiff", "ape", "dsf", "dff")
    private var saved: CatalogSnapshot? = null
    private data class StoredRoot(val uri: String, val name: String, val trackIds: Set<String>,
        val lyricLocations: Map<String, TreeLyricLocation> = emptyMap())
    private val roots = LinkedHashMap<String, StoredRoot>()
    private val manualIds = LinkedHashSet<String>()

    suspend fun snapshot(): CatalogSnapshot = locked {
        val old = read()
        old.copy(tracks = old.tracks.map { dropMissingCachedCover(it, ::cachedCoverExists) })
    }

    suspend fun lyricTreeLocation(trackId: String): TreeLyricLocation? = locked {
        read()
        val granted = resolver.persistedUriPermissions.filter { it.isReadPermission }.map { it.uri.toString() }.toSet()
        roots.values.firstNotNullOfOrNull { root ->
            root.lyricLocations[trackId]?.takeIf { root.uri in granted }
        }
    }

    suspend fun importDocuments(uris: List<Uri>): CatalogImportResult =
        locked { scan(uris.distinct().take(MAX_TRACKS), keepDocumentGrants = true) }

    suspend fun importTree(treeUri: Uri): CatalogImportResult = locked {
        if (treeUri.scheme != ContentResolver.SCHEME_CONTENT || !DocumentsContract.isTreeUri(treeUri)) {
            return@locked CatalogImportResult(read(), 0, 1, "请选择系统文件选择器中的文件夹。")
        }
        if (!keepGrant(treeUri)) {
            return@locked CatalogImportResult(read(), 0, 1, "无法保留该文件夹的访问授权。")
        }
        try {
            val lyricLocations = linkedMapOf<String, TreeLyricLocation>()
            val docs = enumerateTree(treeUri, lyricLocations)
            read()
            val key = stableId(treeUri)
            val rootDoc = DocumentsContract.buildDocumentUriUsingTree(treeUri, DocumentsContract.getTreeDocumentId(treeUri))
            val name = resolver.query(rootDoc, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                ?.use { c -> if (c.moveToFirst()) c.getStringOrNull(OpenableColumns.DISPLAY_NAME) else null }
                ?: "已授权的文件夹"
            val before = roots[key]?.trackIds.orEmpty()
            roots[key] = StoredRoot(treeUri.toString(), name, before + docs.map(::stableId), lyricLocations)
            scan(docs, keepDocumentGrants = false).also { write(it.snapshot) }
        } catch (error: SecurityException) {
            CatalogImportResult(read(), 0, 1, "无法访问该文件夹，请重新授权。")
        } catch (error: IOException) {
            CatalogImportResult(read(), 0, 1, "无法读取该文件夹，请稍后重试。")
        }
    }

    suspend fun sources(): List<CatalogSource> = locked {
        read()
        val permissions = resolver.persistedUriPermissions.filter { it.isReadPermission }.map { it.uri.toString() }.toSet()
        roots.map { (id, root) -> CatalogSource(id, root.name, root.uri, root.uri in permissions) }
    }

    suspend fun rescan(): CatalogImportResult = locked {
        var snapshot = read()
        var imports = 0
        var failures = 0
        val permissions = resolver.persistedUriPermissions.filter { it.isReadPermission }.map { it.uri.toString() }.toSet()
        val manualDocs = snapshot.tracks.filter { it.id in manualIds }
            .mapNotNull { entry -> entry.playbackUri?.takeIf(permissions::contains)?.let { entry.id to Uri.parse(it) } }
            .toMap()
        if (manualDocs.isNotEmpty()) {
            val scanned = scan(manualDocs.values.toList(), keepDocumentGrants = false)
            snapshot = scanned.snapshot
            imports += scanned.imported
            failures += scanned.failed
        }
        if (roots.isEmpty()) failures += (manualIds.size - manualDocs.size).coerceAtLeast(0)
        for ((key, source) in roots.toMap()) {
            currentCoroutineContext().ensureActive()
            if (source.uri !in permissions) {
                failures++
                continue
            }
            try {
                val lyricLocations = linkedMapOf<String, TreeLyricLocation>()
                val docs = enumerateTree(Uri.parse(source.uri), lyricLocations)
                roots[key] = source.copy(trackIds = source.trackIds + docs.map(::stableId), lyricLocations = lyricLocations)
                val result = scan(docs.filterNot { stableId(it) in manualDocs }, keepDocumentGrants = false)
                snapshot = result.snapshot
                imports += result.imported
                failures += result.failed
            } catch (_: SecurityException) { failures++ }
            catch (_: IOException) { failures++ }
            catch (_: IllegalArgumentException) { failures++ }
        }
        if (roots.isNotEmpty()) write(snapshot)
        CatalogImportResult(snapshot, imports, failures,
            if (failures > 0) "部分来源无法读取；已有记录保留，请检查文件或文件夹授权。" else null)
    }

    suspend fun removeSource(id: String): CatalogSnapshot = locked {
        val before = read()
        val source = roots.remove(id) ?: return@locked before
        val otherOwners = roots.values.flatMap { it.trackIds }.toSet() + manualIds
        val exclusive = source.trackIds - otherOwners
        val retained = before.tracks.filterNot { it.id in exclusive }.map { track ->
            val previousUri = track.playbackUri?.let(Uri::parse)
            val surviving = roots.values.firstOrNull { track.id in it.trackIds }
            if (track.id !in source.trackIds || track.id in manualIds || surviving == null ||
                previousUri == null || !DocumentsContract.isTreeUri(previousUri)) track
            else try {
                val doc = DocumentsContract.getDocumentId(previousUri)
                track.copy(playbackUri = DocumentsContract.buildDocumentUriUsingTree(Uri.parse(surviving.uri), doc).toString())
            } catch (_: IllegalArgumentException) { track }
        }
        val next = before.copy(tracks = retained, favoriteIds = before.favoriteIds - exclusive)
        write(next)
        // Do not delete or write the original audio. Release only the removed root grant.
        try { resolver.releasePersistableUriPermission(Uri.parse(source.uri), Intent.FLAG_GRANT_READ_URI_PERMISSION) }
        catch (_: SecurityException) { }
        next
    }

    suspend fun remove(id: String): CatalogSnapshot = locked {
        val old = read()
        val track = old.tracks.firstOrNull { it.id == id } ?: return@locked old
        val next = old.copy(tracks = old.tracks.filterNot { it.id == id }, favoriteIds = old.favoriteIds - id)
        manualIds.remove(id)
        write(next)
        coverFile(id).delete()
        val uri = track.playbackUri?.let(Uri::parse)
        if (uri != null && !DocumentsContract.isTreeUri(uri)) {
            try {
                resolver.releasePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
            } catch (_: SecurityException) { }
        }
        next
    }

    suspend fun setFavorite(id: String, enabled: Boolean): CatalogSnapshot = locked {
        val old = read()
        if (old.tracks.none { it.id == id }) return@locked old
        val ids = if (enabled) old.favoriteIds + id else old.favoriteIds - id
        old.copy(favoriteIds = ids).also(::write)
    }

    private suspend fun <T> locked(action: suspend () -> T): T =
        withContext(Dispatchers.IO) { lock.withLock { action() } }

    private suspend fun scan(uris: List<Uri>, keepDocumentGrants: Boolean): CatalogImportResult {
        val old = read()
        val tracks = old.tracks.associateByTo(LinkedHashMap()) { it.id }
        var added = 0
        var failed = 0
        var unavailableGrant = false
        val persistedFiles = if (keepDocumentGrants || manualIds.isEmpty()) emptySet() else
            resolver.persistedUriPermissions.filter { it.isReadPermission }.map { it.uri.toString() }.toSet()
        for (uri in uris) {
            currentCoroutineContext().ensureActive()
            if (uri.scheme != ContentResolver.SCHEME_CONTENT) {
                failed++
                continue
            }
            val id = stableId(uri)
            if (tracks.size >= MAX_TRACKS && id !in tracks) {
                failed++
                continue
            }
            val track = try { readTrack(uri, id, tracks[id]?.title) } catch (error: CancellationException) { throw error }
                catch (_: RuntimeException) { null } catch (_: IOException) { null }
            if (track == null) {
                failed++
                continue
            }
            if (keepDocumentGrants && !keepGrant(uri)) {
                unavailableGrant = true
                failed++
                continue
            }
            val previous = tracks[id]
            // Keep an independently granted picker URI, but always enrich its tags.
            val preserveManualUri = !keepDocumentGrants && id in manualIds && previous?.playbackUri in persistedFiles
            if (keepDocumentGrants) manualIds.add(id)
            tracks[id] = mergeScannedMetadata(previous, track, preserveManualUri)
            added++
        }
        currentCoroutineContext().ensureActive()
        if (added > 0) trimArt()
        val merged = CatalogSnapshot(tracks.values.map { dropMissingCachedCover(it, ::cachedCoverExists) }, old.favoriteIds)
        if (added > 0 || merged != old) write(merged)
        return CatalogImportResult(merged, added, failed, if (unavailableGrant) "部分文件没有持久访问授权，请用系统文件选择器重新导入。" else null)
    }

    private fun keepGrant(uri: Uri): Boolean = try {
        resolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
        true
    } catch (_: SecurityException) {
        resolver.persistedUriPermissions.any { it.isReadPermission && it.uri == uri }
    } catch (_: IllegalArgumentException) { false }

    private fun readTrack(uri: Uri, id: String, previousTitle: String?): CatalogTrack? {
        val name = resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
            if (c.moveToFirst()) c.getStringOrNull(OpenableColumns.DISPLAY_NAME) else null
        } ?: "音频"
        val mime = resolver.getType(uri)
        if (mime?.startsWith("audio/") != true &&
            name.substringAfterLast('.', "").lowercase(Locale.ROOT) !in allowedAudioExtensions) return null

        return MediaMetadataRetriever().use { metadata ->
            metadata.setDataSource(app, uri)
            fun field(key: Int) = metadata.extractMetadata(key)?.trim()?.takeIf(String::isNotEmpty)
            val title = field(MediaMetadataRetriever.METADATA_KEY_TITLE) ?: previousTitle ?: name.substringBeforeLast('.').ifBlank { "音频" }
            val artist = field(MediaMetadataRetriever.METADATA_KEY_ARTIST) ?: "未知艺术家"
            val album = field(MediaMetadataRetriever.METADATA_KEY_ALBUM) ?: "未知专辑"
            val duration = field(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull()?.coerceAtLeast(0) ?: 0
            val cover = try { coverThumbnail(id) { metadata.embeddedPicture } } catch (_: IOException) { null }
                catch (_: RuntimeException) { null }
            CatalogTrack(id, title, artist, album, duration, cover, uri.toString())
        }
    }

    private suspend fun enumerateTree(tree: Uri, lyricLocations: MutableMap<String, TreeLyricLocation>): List<Uri> {
        val result = ArrayList<Uri>()
        val pending = ArrayDeque<String>()
        val seen = HashSet<String>()
        pending.add(DocumentsContract.getTreeDocumentId(tree))
        var visited = 0
        val columns = arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_MIME_TYPE, DocumentsContract.Document.COLUMN_DISPLAY_NAME)
        while (pending.isNotEmpty() && result.size < MAX_TRACKS && visited < MAX_TREE_ROWS) {
            currentCoroutineContext().ensureActive()
            val id = pending.removeFirst()
            if (!seen.add(id)) continue
            val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, id)
            resolver.query(children, columns, null, null, null)?.use { cursor ->
                while (cursor.moveToNext() && result.size < MAX_TRACKS && visited < MAX_TREE_ROWS) {
                    visited++
                    if (visited % 64 == 0) currentCoroutineContext().ensureActive()
                    val child = cursor.getStringOrNull(DocumentsContract.Document.COLUMN_DOCUMENT_ID) ?: continue
                    val type = cursor.getStringOrNull(DocumentsContract.Document.COLUMN_MIME_TYPE).orEmpty()
                    val extension = cursor.getStringOrNull(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
                        ?.substringAfterLast('.', "")?.lowercase(Locale.ROOT).orEmpty()
                    if (type == DocumentsContract.Document.MIME_TYPE_DIR) pending.add(child)
                    else if (type.startsWith("audio/") || extension in allowedAudioExtensions) {
                        val document = DocumentsContract.buildDocumentUriUsingTree(tree, child)
                        result.add(document)
                        lyricLocations[stableId(document)] = TreeLyricLocation(document.toString(), id)
                    }
                }
            }
        }
        return result.distinct()
    }

    private fun coverThumbnail(id: String, readEmbedded: () -> ByteArray?): String? {
        val file = coverFile(id)
        if (file.isFile && file.length() > 0L) return Uri.fromFile(file).toString()
        val bytes = readEmbedded()
        if (bytes == null || bytes.isEmpty() || bytes.size > MAX_EMBEDDED_BYTES) return null
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0 ||
            bounds.outWidth.toLong() * bounds.outHeight > MAX_DECODE_PIXELS) return null
        var sample = 1
        while (maxOf(bounds.outWidth, bounds.outHeight) / sample > 2 * COVER_EDGE) sample *= 2
        val source = BitmapFactory.decodeByteArray(bytes, 0, bytes.size,
            BitmapFactory.Options().apply { inSampleSize = sample }) ?: return null
        try {
            val edge = maxOf(source.width, source.height)
            val image = if (edge <= COVER_EDGE) source else Bitmap.createScaledBitmap(
                source, (source.width * COVER_EDGE / edge).coerceAtLeast(1),
                (source.height * COVER_EDGE / edge).coerceAtLeast(1), true)
            try {
                coverDir.mkdirs()
                val atomic = AtomicFile(file)
                val stream = atomic.startWrite()
                try {
                    if (!image.compress(Bitmap.CompressFormat.JPEG, 86, stream)) throw IOException("Artwork encode failed")
                    atomic.finishWrite(stream)
                } catch (error: Throwable) {
                    atomic.failWrite(stream)
                    throw error
                }
            } finally { if (image !== source) image.recycle() }
        } finally { source.recycle() }
        return Uri.fromFile(file).toString()
    }

    private fun coverFile(id: String): File = File(coverDir, "${id.removePrefix("saf:")}.jpg")

    private fun cachedCoverExists(source: String): Boolean {
        val uri = Uri.parse(source)
        if (uri.scheme != "file") return true
        val file = uri.path?.let(::File) ?: return false
        return file.isFile && file.length() > 0L
    }

    private fun trimArt() {
        val files = coverDir.listFiles { f -> f.isFile && f.extension == "jpg" } ?: return
        var bytes = files.sumOf(File::length)
        if (bytes <= MAX_CACHE_BYTES) return
        for (file in files.sortedBy(File::lastModified)) {
            val length = file.length()
            if (file.delete()) bytes -= length
            if (bytes <= MAX_CACHE_BYTES) break
        }
    }

    private fun read(): CatalogSnapshot {
        saved?.let { return it }
        val snapshot = try {
            val json = JSONObject(stateFile.readFully().decodeToString())
            val tracks = json.getJSONArray("tracks")
            val favorites = json.getJSONArray("favorites")
            val savedRoots = json.optJSONArray("roots")
            for (index in 0 until (savedRoots?.length() ?: 0)) {
                val root = savedRoots?.optJSONObject(index) ?: continue
                val owned = root.optJSONArray("ids")
                val ids = (0 until (owned?.length()?.coerceAtMost(MAX_TRACKS) ?: 0)).mapNotNull { owned?.optString(it) }.toSet()
                val locations = root.optJSONObject("lyricParents")
                val indexed = ids.mapNotNull { id ->
                    val pair = locations?.optJSONArray(id) ?: return@mapNotNull null
                    val uri = pair.optString(0)
                    val parent = pair.optString(1)
                    if (uri.isBlank() || parent.isBlank()) null else id to TreeLyricLocation(uri, parent)
                }.toMap()
                roots[root.getString("id")] = StoredRoot(root.getString("uri"), root.getString("name"), ids, indexed)
            }
            val savedManual = json.optJSONArray("manual")
            if (savedManual == null) {
                // Migration from initial catalog version kept selected document grants.
                for (index in 0 until tracks.length().coerceAtMost(MAX_TRACKS)) {
                    val track = tracks.getJSONObject(index)
                    if (!DocumentsContract.isTreeUri(Uri.parse(track.getString("source")))) manualIds.add(track.getString("id"))
                }
            } else {
                for (index in 0 until savedManual.length().coerceAtMost(MAX_TRACKS)) manualIds.add(savedManual.getString(index))
            }
            CatalogSnapshot(List(tracks.length().coerceAtMost(MAX_TRACKS)) { index ->
                val track = tracks.getJSONObject(index)
                val id = track.getString("id")
                val cover = coverFile(id.takeIf { it.matches(SAFE_ID) } ?: "missing")
                CatalogTrack(id, track.getString("title"), track.getString("artist"), track.getString("album"),
                    track.getLong("durationMs"), if (cover.isFile) Uri.fromFile(cover).toString() else null,
                    track.getString("source"))
            }, List(favorites.length().coerceAtMost(MAX_TRACKS), favorites::getString).toSet())
        } catch (_: FileNotFoundException) { CatalogSnapshot() }
        saved = snapshot
        return snapshot
    }

    private fun write(snapshot: CatalogSnapshot) {
        val array = JSONArray()
        for (track in snapshot.tracks) {
            array.put(JSONObject().put("id", track.id).put("title", track.title)
                .put("artist", track.artist).put("album", track.album)
                .put("durationMs", track.durationMs).put("source", track.playbackUri))
        }
        val rootsJson = JSONArray()
        for ((id, root) in roots) rootsJson.put(JSONObject().put("id", id).put("uri", root.uri)
            .put("name", root.name).put("ids", JSONArray(root.trackIds.toList()))
            .put("lyricParents", JSONObject().apply {
                for ((trackId, path) in root.lyricLocations)
                    put(trackId, JSONArray(listOf(path.documentUri, path.parentId)))
            }))
        val state = JSONObject().put("tracks", array).put("favorites", JSONArray(snapshot.favoriteIds.toList()))
            .put("roots", rootsJson).put("manual", JSONArray(manualIds.toList()))
        val stream = stateFile.startWrite()
        try {
            stream.write(state.toString().encodeToByteArray())
            stateFile.finishWrite(stream)
        } catch (error: Throwable) {
            stateFile.failWrite(stream)
            throw error
        }
        saved = snapshot
    }

    private fun Cursor.getStringOrNull(name: String): String? =
        getColumnIndex(name).takeIf { it >= 0 && !isNull(it) }?.let(::getString)

    private fun stableId(uri: Uri): String {
        // The same document can be picked individually or via a tree URI. Keep
        // the provider identity, not the transport URI shape, stable for playlists/favorites.
        val documentId = try {
            if (DocumentsContract.isDocumentUri(app, uri)) DocumentsContract.getDocumentId(uri) else null
        } catch (_: IllegalArgumentException) { null }
        val identity = if (documentId == null) uri.toString() else listOf("document", uri.authority.orEmpty(), documentId).joinToString(":")
        return "saf:" + MessageDigest.getInstance("SHA-256").digest(identity.encodeToByteArray())
            .joinToString("") { String.format(Locale.ROOT, "%02x", it) }
    }

    private companion object {
        val SAFE_ID = Regex("saf:[0-9a-f]{64}")
        const val COVER_EDGE = 256
        const val MAX_TRACKS = 10_000
        const val MAX_TREE_ROWS = 25_000
        const val MAX_DECODE_PIXELS = 64_000_000L
        const val MAX_EMBEDDED_BYTES = 12 * 1024 * 1024
        const val MAX_CACHE_BYTES = 64L * 1024 * 1024
    }
}
