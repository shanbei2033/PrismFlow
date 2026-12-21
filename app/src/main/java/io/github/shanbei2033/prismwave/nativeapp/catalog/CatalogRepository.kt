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
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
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
    private val fileStamps = LinkedHashMap<String, TrackFileStamp>()

    private data class EnumeratedDoc(
        val uri: Uri,
        val displayName: String? = null,
        val mimeType: String? = null,
        val sizeBytes: Long? = null,
        val lastModifiedMs: Long? = null,
        val parentId: String? = null,
    ) {
        val stamp: TrackFileStamp?
            get() = if (sizeBytes != null && sizeBytes > 0L && lastModifiedMs != null && lastModifiedMs > 0L)
                TrackFileStamp(sizeBytes, lastModifiedMs) else null
    }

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
        locked { scan(uris.distinct().take(MAX_TRACKS).map { EnumeratedDoc(it) }, keepDocumentGrants = true) }

    suspend fun importTree(treeUri: Uri): CatalogImportResult = locked {
        if (treeUri.scheme != ContentResolver.SCHEME_CONTENT || !DocumentsContract.isTreeUri(treeUri)) {
            return@locked CatalogImportResult(read(), 0, 1, "请选择系统文件选择器中的文件夹。")
        }
        if (!keepGrant(treeUri)) {
            return@locked CatalogImportResult(read(), 0, 1, "无法保留该文件夹的访问授权。")
        }
        try {
            val lyricLocations = linkedMapOf<String, TreeLyricLocation>()
            val directoryChildren = hashMapOf<String, List<SidecarChild>>()
            val docs = enumerateTree(treeUri, lyricLocations, directoryChildren)
            read()
            val key = stableId(treeUri)
            val rootDoc = DocumentsContract.buildDocumentUriUsingTree(treeUri, DocumentsContract.getTreeDocumentId(treeUri))
            val name = resolver.query(rootDoc, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                ?.use { c -> if (c.moveToFirst()) c.getStringOrNull(OpenableColumns.DISPLAY_NAME) else null }
                ?: "已授权的文件夹"
            val before = roots[key]?.trackIds.orEmpty()
            roots[key] = StoredRoot(treeUri.toString(), name, before + docs.map { stableId(it.uri) }, lyricLocations)
            scan(
                docs,
                keepDocumentGrants = false,
                treeLocations = lyricLocations,
                directoryChildren = directoryChildren,
            ).also { write(it.snapshot) }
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
        var metadata = CatalogMetadataStats()
        val attempted = mutableSetOf<String>()
        val succeeded = mutableSetOf<String>()
        val permissions = resolver.persistedUriPermissions.filter { it.isReadPermission }.map { it.uri.toString() }.toSet()
        // Determine independently persisted picker grants from the provider, not the
        // currently working playback URI (which may have been repaired through a tree).
        val manualDocs = permissions.asSequence().map(Uri::parse)
            .filterNot(DocumentsContract::isTreeUri).associateBy(::stableId).filterKeys(manualIds::contains)
        if (manualDocs.isNotEmpty()) {
            val scanned = scan(manualDocs.values.map { EnumeratedDoc(it) }, keepDocumentGrants = false, succeeded = succeeded)
            snapshot = scanned.snapshot
            imports += scanned.imported
            failures += scanned.failed
            metadata += scanned.metadata
            attempted += manualDocs.keys
        }
        val unreadableManual = manualDocs.keys - succeeded
        for ((key, source) in roots.toMap()) {
            currentCoroutineContext().ensureActive()
            if (source.uri !in permissions) {
                failures++
                metadata += CatalogMetadataStats(permissionFailures = 1)
                continue
            }
            try {
                val lyricLocations = linkedMapOf<String, TreeLyricLocation>()
                val directoryChildren = hashMapOf<String, List<SidecarChild>>()
                val docs = enumerateTree(Uri.parse(source.uri), lyricLocations, directoryChildren)
                roots[key] = source.copy(trackIds = source.trackIds + docs.map { stableId(it.uri) }, lyricLocations = lyricLocations)
                val unread = docs.filterNot { stableId(it.uri) in succeeded }
                val result = scan(
                    unread,
                    keepDocumentGrants = false,
                    succeeded = succeeded,
                    unreadableManual = unreadableManual,
                    treeLocations = lyricLocations,
                    directoryChildren = directoryChildren,
                )
                attempted += unread.map { stableId(it.uri) }
                snapshot = result.snapshot
                imports += result.imported
                failures += result.failed
                metadata += result.metadata
            } catch (_: SecurityException) {
                failures++
                metadata += CatalogMetadataStats(permissionFailures = 1)
            } catch (_: IOException) {
                failures++
                metadata += CatalogMetadataStats(readFailures = 1)
            } catch (_: IllegalArgumentException) {
                failures++
                metadata += CatalogMetadataStats(lookupIssues = 1)
            }
        }
        val missingManual = (manualIds - attempted).size
        if (missingManual > 0) {
            failures += missingManual
            metadata += CatalogMetadataStats(permissionFailures = missingManual)
        }
        if (roots.isNotEmpty()) write(snapshot)
        CatalogImportResult(snapshot, imports, failures,
            if (failures > 0) "部分来源无法读取；已有记录保留，请检查文件或文件夹授权。" else null, metadata)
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
        fileStamps.remove(id)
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

    private suspend fun scan(
        docs: List<EnumeratedDoc>,
        keepDocumentGrants: Boolean,
        succeeded: MutableSet<String>? = null,
        unreadableManual: Set<String> = emptySet(),
        treeLocations: Map<String, TreeLyricLocation> = emptyMap(),
        directoryChildren: Map<String, List<SidecarChild>> = emptyMap(),
    ): CatalogImportResult {
        val old = read()
        val tracks = old.tracks.associateByTo(LinkedHashMap()) { it.id }
        var added = 0
        var failed = 0
        var unavailableGrant = false
        var stats = CatalogMetadataStats()
        val persistedSet = resolver.persistedUriPermissions.filter { it.isReadPermission }.map { it.uri.toString() }.toSet()
        val persistedFiles = if (keepDocumentGrants || manualIds.isEmpty()) emptySet() else persistedSet

        // Pre-plan eligible work sequentially so MAX_TRACKS cap and deterministic ordering are exact,
        // then execute the heavy MediaMetadataRetriever / stream / bitmap work with bounded concurrency.
        data class PlannedDoc(
            val doc: EnumeratedDoc,
            val id: String,
            val previous: CatalogTrack?,
            val savedStamp: TrackFileStamp?,
        )
        val planned = ArrayList<PlannedDoc>(docs.size)
        var projectedCount = tracks.size
        val plannedIds = HashSet<String>()
        for (doc in docs) {
            currentCoroutineContext().ensureActive()
            if (doc.uri.scheme != ContentResolver.SCHEME_CONTENT) {
                failed++
                continue
            }
            val id = stableId(doc.uri)
            if (!plannedIds.add(id)) continue
            if (id !in tracks) {
                if (projectedCount >= MAX_TRACKS) {
                    failed++
                    continue
                }
                projectedCount++
            }
            planned += PlannedDoc(doc, id, tracks[id], fileStamps[id])
        }

        val scanGate = Semaphore(SCAN_CONCURRENCY)
        val results = coroutineScope {
            planned.map { item ->
                async(Dispatchers.IO) {
                    scanGate.withPermit {
                        currentCoroutineContext().ensureActive()
                        val previous = item.previous
                        val location = treeLocations[item.id]
                        val parentChildren = location?.parentId?.let(directoryChildren::get)
                        val audioDocId = if (location != null && DocumentsContract.isTreeUri(item.doc.uri)) {
                            runCatching { DocumentsContract.getDocumentId(item.doc.uri) }.getOrNull()
                        } else null
                        val hasExistingCover = previous?.artworkUri?.let(::cachedCoverExists) == true
                        val hasSidecarCandidate = !hasExistingCover && audioDocId != null && parentChildren != null &&
                            selectArtworkChildren(audioDocId, parentChildren, true).isNotEmpty()
                        val freshStamp = item.doc.stamp
                        if (canReuseUnchangedTrack(
                                previous = previous,
                                savedStamp = item.savedStamp,
                                freshStamp = freshStamp,
                                hasValidCoverFile = hasExistingCover,
                                hasEligibleSidecarCover = hasSidecarCandidate,
                            )
                        ) {
                            val reused = previous!!.copy(playbackUri = item.doc.uri.toString())
                            return@withPermit item to TrackRead(reused)
                        }
                        // Fast path when only a newly added sidecar cover needs to be attached to an unchanged file.
                        if (previous != null && item.savedStamp != null && item.savedStamp == freshStamp &&
                            previous.durationMs > 0L && hasSidecarCandidate
                        ) {
                            val sidecar = try {
                                sidecarCoverThumbnail(item.id, item.doc.uri, requireNotNull(location), parentChildren, persistedSet)
                            } catch (cancelled: CancellationException) {
                                throw cancelled
                            } catch (_: Exception) {
                                null
                            }
                            if (sidecar != null) {
                                return@withPermit item to TrackRead(
                                    previous.copy(artworkUri = sidecar, playbackUri = item.doc.uri.toString()),
                                )
                            }
                        }
                        val readResult = try {
                            readTrack(
                                doc = item.doc,
                                id = item.id,
                                previousTitle = previous?.title,
                                treeLocation = location,
                                preloadedChildren = parentChildren,
                                persistedTreePermissions = persistedSet,
                            )
                        } catch (error: CancellationException) {
                            throw error
                        } catch (_: SecurityException) {
                            TrackRead(null, CatalogMetadataStats(permissionFailures = 1))
                        } catch (_: IOException) {
                            TrackRead(null, CatalogMetadataStats(readFailures = 1))
                        } catch (_: RuntimeException) {
                            TrackRead(null, CatalogMetadataStats(readFailures = 1))
                        }
                        item to readResult
                    }
                }
            }.awaitAll()
        }

        for ((item, result) in results) {
            currentCoroutineContext().ensureActive()
            stats += result.stats
            val track = result.track
            if (track == null) {
                failed++
                continue
            }
            if (keepDocumentGrants && !keepGrant(item.doc.uri)) {
                unavailableGrant = true
                stats += CatalogMetadataStats(permissionFailures = 1)
                failed++
                continue
            }
            val previous = tracks[item.id]
            // Keep an independently granted picker URI, but always enrich its tags.
            val preserveManualUri = !keepDocumentGrants && item.id in manualIds && item.id !in unreadableManual &&
                previous?.playbackUri in persistedFiles
            if (keepDocumentGrants) manualIds.add(item.id)
            tracks[item.id] = mergeScannedMetadata(previous, track, preserveManualUri)
            item.doc.stamp?.let { fileStamps[item.id] = it }
            succeeded?.add(item.id)
            added++
        }
        currentCoroutineContext().ensureActive()
        if (added > 0) trimArt()
        val merged = CatalogSnapshot(tracks.values.map { dropMissingCachedCover(it, ::cachedCoverExists) }, old.favoriteIds)
        if (added > 0 || merged != old) write(merged)
        val warning = when {
            unavailableGrant || stats.permissionFailures > 0 -> "部分文件未获持久访问授权，请用系统文件选择器重新授权；已有曲库保留。"
            stats.readFailures > 0 -> "读到 ${added} 首；另有 ${stats.readFailures} 首读取出错，已有曲库保留。"
            else -> null
        }
        return CatalogImportResult(merged, added, failed, warning, stats)
    }

    private fun keepGrant(uri: Uri): Boolean = try {
        resolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
        true
    } catch (_: SecurityException) {
        resolver.persistedUriPermissions.any { it.isReadPermission && it.uri == uri }
    } catch (_: IllegalArgumentException) { false }

    private data class TrackRead(val track: CatalogTrack?, val stats: CatalogMetadataStats = CatalogMetadataStats())

    private fun readTrack(
        doc: EnumeratedDoc,
        id: String,
        previousTitle: String?,
        treeLocation: TreeLyricLocation? = null,
        preloadedChildren: List<SidecarChild>? = null,
        persistedTreePermissions: Set<String>? = null,
    ): TrackRead {
        val uri = doc.uri
        var lookupIssue = false
        var readerIssue = false
        // Provider display-name queries are optional. A failing cursor must not hide readable audio.
        fun <T> optionalLookup(block: () -> T): T? = try { block() }
            catch (cancelled: CancellationException) { throw cancelled }
            catch (_: RuntimeException) { lookupIssue = true; null }
        val queriedName = doc.displayName ?: optionalLookup {
            resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                if (c.moveToFirst()) c.getStringOrNull(OpenableColumns.DISPLAY_NAME) else null
            }
        }
        if (queriedName == null) lookupIssue = true
        val name = queriedName ?: uri.lastPathSegment?.substringAfterLast('/') ?: "音频"
        val mime = doc.mimeType ?: optionalLookup { resolver.getType(uri) }
        val extension = name.substringAfterLast('.', "").lowercase(Locale.ROOT)
        if (!lookupIssue && mime?.startsWith("audio/") != true && extension !in allowedAudioExtensions) return TrackRead(null)

        val existingCover = coverFile(id).takeIf { it.isFile && it.length() > 0 }?.let { Uri.fromFile(it).toString() }
        var platformAccepted = false
        var nativeAlbumArtist: String? = null
        val native = try {
            MediaMetadataRetriever().use { metadata ->
                // Android's URI overload can fall back to a media-server URI after provider
                // errors. Keep the picker descriptor/its offset explicit so we preserve the
                // grant and can distinguish descriptor failure from blank tag fields.
                resolver.openAssetFileDescriptor(uri, "r")?.use { fd ->
                    if (fd.declaredLength >= 0L) metadata.setDataSource(fd.fileDescriptor, fd.startOffset, fd.declaredLength)
                    else metadata.setDataSource(fd.fileDescriptor)
                    platformAccepted = true
                    fun field(key: Int): String? = try {
                        metadata.extractMetadata(key)?.trim()?.takeIf { it.isNotEmpty() && '�' !in it }
                    } catch (cancelled: CancellationException) { throw cancelled }
                      catch (_: RuntimeException) { readerIssue = true; null }
                    val picture = if (existingCover == null) try {
                        metadata.embeddedPicture?.takeIf { it.size <= MaxTagArtworkBytes }
                    } catch (cancelled: CancellationException) { throw cancelled }
                      catch (_: RuntimeException) { readerIssue = true; null } else null
                    val artist = field(MediaMetadataRetriever.METADATA_KEY_ARTIST)
                    if (artist == null) nativeAlbumArtist = field(MediaMetadataRetriever.METADATA_KEY_ALBUMARTIST)
                    EmbeddedAudioTags(field(MediaMetadataRetriever.METADATA_KEY_TITLE), artist,
                        field(MediaMetadataRetriever.METADATA_KEY_ALBUM),
                        field(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull()?.coerceAtLeast(0) ?: 0L,
                        picture)
                } ?: throw IOException("No access to audio descriptor")
            }
        } catch (cancelled: CancellationException) { throw cancelled }
          catch (forbidden: SecurityException) { throw forbidden }
          catch (_: IOException) { readerIssue = true; EmbeddedAudioTags() }
          catch (_: RuntimeException) { readerIssue = true; EmbeddedAudioTags() }

        val nativeCover = existingCover ?: try { coverThumbnail(id) { native.artwork } }
            catch (cancelled: CancellationException) { throw cancelled }
            catch (_: IOException) { readerIssue = true; null }
            catch (_: RuntimeException) { readerIssue = true; null }

        val fallback = if (needsEmbeddedFallbackStream(platformAccepted, extension, native, nativeCover != null)) {
            try { resolver.openInputStream(uri)?.buffered()?.use(::readEmbeddedAudioTags) ?: throw IOException("No audio stream") }
            catch (cancelled: CancellationException) { throw cancelled }
            catch (forbidden: SecurityException) {
                if (!platformAccepted) throw forbidden
                readerIssue = true
                EmbeddedAudioTags()
            } catch (_: IOException) { readerIssue = true; EmbeddedAudioTags() }
              catch (_: RuntimeException) { readerIssue = true; EmbeddedAudioTags() }
        } else EmbeddedAudioTags()
        val tags = native.then(fallback)
        val embeddedCover = nativeCover ?: try { coverThumbnail(id) { fallback.artwork } }
            catch (cancelled: CancellationException) { throw cancelled }
            catch (_: IOException) { readerIssue = true; null }
            catch (_: RuntimeException) { readerIssue = true; null }
        val sidecarCover = if (embeddedCover == null && treeLocation != null) try {
            sidecarCoverThumbnail(id, uri, treeLocation, preloadedChildren, persistedTreePermissions)
        } catch (cancelled: CancellationException) { throw cancelled }
          catch (_: SecurityException) { readerIssue = true; null }
          catch (_: IOException) { readerIssue = true; null }
          catch (_: RuntimeException) { readerIssue = true; null } else null
        val cover = preferredLocalArtwork(embeddedCover, sidecarCover)
        val artist = tags.artist ?: nativeAlbumArtist
        val populated = listOf(tags.title, artist, tags.album, cover).count { it != null }
        val hasReadableSource = platformAccepted || fallback.title != null || fallback.artist != null ||
            fallback.album != null || fallback.durationMs > 0 || fallback.artwork != null
        val recovered = (native.title == null && fallback.title != null) ||
            (native.artist == null && fallback.artist != null) || (native.album == null && fallback.album != null) ||
            (nativeCover == null && cover != null)
        val stats = CatalogMetadataStats(
            fallbackRecovered = if (recovered) 1 else 0,
            noTagsDetected = if (populated == 0 && !readerIssue && hasReadableSource) 1 else 0,
            partialTags = if (populated in 1..3) 1 else 0,
            lookupIssues = if (lookupIssue) 1 else 0,
            readerIssues = if (readerIssue) 1 else 0,
            readFailures = if (!hasReadableSource) 1 else 0
        )
        if (!hasReadableSource) return TrackRead(null, stats)
        val title = tags.title ?: previousTitle ?: name.substringBeforeLast('.').ifBlank { "音频" }
        return TrackRead(CatalogTrack(id, title, artist ?: "未知艺术家", tags.album ?: "未知专辑",
            tags.durationMs, cover, uri.toString()), stats)
    }

    /** Retry one sparse selected local entry, off the UI thread, without changing its source or memberships. */
    suspend fun repairSelected(trackId: String): CatalogSnapshot? = locked {
        val now = read()
        val previous = now.tracks.firstOrNull { it.id == trackId } ?: return@locked null
        val uri = previous.playbackUri?.let(Uri::parse) ?: return@locked null
        val treeLocation = roots.values.firstNotNullOfOrNull { it.lyricLocations[trackId] }
        val verified = try { readTrack(EnumeratedDoc(uri), trackId, previous.title, treeLocation).track }
            catch (cancelled: CancellationException) { throw cancelled }
            catch (_: IOException) { null }
            catch (_: RuntimeException) { null } ?: return@locked null
        val next = mergeScannedMetadata(previous, verified, preserveManualUri = true)
        if (next == previous) return@locked null
        currentCoroutineContext().ensureActive()
        trimArt()
        now.copy(tracks = now.tracks.map { dropMissingCachedCover(if (it.id == trackId) next else it, ::cachedCoverExists) }).also(::write)
    }

    private suspend fun enumerateTree(
        tree: Uri,
        lyricLocations: MutableMap<String, TreeLyricLocation>,
        directoryChildren: MutableMap<String, List<SidecarChild>>,
    ): List<EnumeratedDoc> {
        val result = ArrayList<EnumeratedDoc>()
        val pending = ArrayDeque<String>()
        val seen = HashSet<String>()
        pending.add(DocumentsContract.getTreeDocumentId(tree))
        var visited = 0
        val columns = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_MIME_TYPE,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_SIZE,
            DocumentsContract.Document.COLUMN_LAST_MODIFIED,
        )
        while (pending.isNotEmpty() && result.size < MAX_TRACKS && visited < MAX_TREE_ROWS) {
            currentCoroutineContext().ensureActive()
            val id = pending.removeFirst()
            if (!seen.add(id)) continue
            val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, id)
            val childrenCursor = resolver.query(children, columns, null, null, null)
                ?: throw IOException("No folder listing from documents provider")
            val dirEntries = ArrayList<SidecarChild>()
            var dirExceededSidecarLimit = false
            childrenCursor.use { cursor ->
                val idCol = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DOCUMENT_ID)
                val mimeCol = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_MIME_TYPE)
                val nameCol = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
                val sizeCol = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_SIZE)
                val modCol = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_LAST_MODIFIED)
                while (cursor.moveToNext() && result.size < MAX_TRACKS && visited < MAX_TREE_ROWS) {
                    visited++
                    if (visited % 64 == 0) currentCoroutineContext().ensureActive()
                    val child = if (idCol >= 0 && !cursor.isNull(idCol)) cursor.getString(idCol) else null
                    if (child == null) continue
                    val type = if (mimeCol >= 0 && !cursor.isNull(mimeCol)) cursor.getString(mimeCol).orEmpty() else ""
                    val displayName = if (nameCol >= 0 && !cursor.isNull(nameCol)) cursor.getString(nameCol) else null
                    val isDir = type == DocumentsContract.Document.MIME_TYPE_DIR
                    if (!dirExceededSidecarLimit && displayName != null) {
                        if (dirEntries.size >= MAX_SIDECAR_CHILDREN) {
                            dirExceededSidecarLimit = true
                            dirEntries.clear()
                        } else {
                            dirEntries += SidecarChild(child, displayName, isDir)
                        }
                    }
                    val extension = displayName?.substringAfterLast('.', "")?.lowercase(Locale.ROOT).orEmpty()
                    if (isDir) pending.add(child)
                    else if (type.startsWith("audio/") || extension in allowedAudioExtensions) {
                        val document = DocumentsContract.buildDocumentUriUsingTree(tree, child)
                        val size = if (sizeCol >= 0 && !cursor.isNull(sizeCol)) cursor.getLong(sizeCol) else null
                        val modified = if (modCol >= 0 && !cursor.isNull(modCol)) cursor.getLong(modCol) else null
                        result.add(EnumeratedDoc(document, displayName, type.ifBlank { null }, size, modified, id))
                        lyricLocations[stableId(document)] = TreeLyricLocation(document.toString(), id)
                    }
                }
            }
            if (!dirExceededSidecarLimit) directoryChildren[id] = dirEntries
        }
        return result.distinctBy { it.uri }
    }

    private fun coverThumbnail(id: String, readEmbedded: () -> ByteArray?): String? {
        val file = coverFile(id)
        if (file.isFile && file.length() > 0L) return Uri.fromFile(file).toString()
        val bytes = readEmbedded()
        if (bytes == null || bytes.isEmpty() || bytes.size > MaxTagArtworkBytes) return null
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

    private fun sidecarCoverThumbnail(
        id: String,
        audio: Uri,
        indexed: TreeLyricLocation,
        preloadedChildren: List<SidecarChild>? = null,
        persistedTreePermissions: Set<String>? = null,
    ): String? {
        if (indexed.documentUri != audio.toString() || audio.scheme != ContentResolver.SCHEME_CONTENT ||
            !DocumentsContract.isTreeUri(audio)) return null
        val authority = audio.authority ?: return null
        val treeId = DocumentsContract.getTreeDocumentId(audio)
        val tree = DocumentsContract.buildTreeDocumentUri(authority, treeId)
        val hasTreeReadPermission = if (persistedTreePermissions != null) {
            tree.toString() in persistedTreePermissions
        } else {
            resolver.persistedUriPermissions.any { it.isReadPermission && it.uri == tree }
        }
        if (!hasTreeReadPermission) return null

        val audioId = DocumentsContract.getDocumentId(audio)
        val children = preloadedChildren ?: run {
            val loaded = ArrayList<SidecarChild>()
            var exceededLimit = false
            val cursor = resolver.query(DocumentsContract.buildChildDocumentsUriUsingTree(tree, indexed.parentId),
                arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                    DocumentsContract.Document.COLUMN_DISPLAY_NAME, DocumentsContract.Document.COLUMN_MIME_TYPE),
                null, null, null) ?: return null
            cursor.use {
                val idCol = it.getColumnIndex(DocumentsContract.Document.COLUMN_DOCUMENT_ID)
                val nameCol = it.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
                val mimeCol = it.getColumnIndex(DocumentsContract.Document.COLUMN_MIME_TYPE)
                if (idCol < 0 || nameCol < 0) return null
                while (it.moveToNext()) {
                    if (it.position >= MAX_SIDECAR_CHILDREN) {
                        exceededLimit = true
                        break
                    }
                    val childId = if (!it.isNull(idCol)) it.getString(idCol) else null
                    val name = if (!it.isNull(nameCol)) it.getString(nameCol) else null
                    if (childId == null || name == null) continue
                    val mime = if (mimeCol >= 0 && !it.isNull(mimeCol)) it.getString(mimeCol) else null
                    loaded += SidecarChild(childId, name, mime == DocumentsContract.Document.MIME_TYPE_DIR)
                }
            }
            if (exceededLimit) return null
            loaded
        }

        for (sidecar in selectArtworkChildren(audioId, children, hasTreeReadPermission)) {
            val sidecarUri = DocumentsContract.buildDocumentUriUsingTree(tree, sidecar.id)
            val bytes = try { readBoundedArtwork(sidecarUri) }
                catch (cancelled: CancellationException) { throw cancelled }
                catch (_: SecurityException) { null }
                catch (_: IOException) { null }
                catch (_: RuntimeException) { null } ?: continue
            val cover = try { coverThumbnail(id) { bytes } }
                catch (cancelled: CancellationException) { throw cancelled }
                catch (_: IOException) { null }
                catch (_: RuntimeException) { null }
            if (cover != null) return cover
        }
        return null
    }

    private fun readBoundedArtwork(uri: Uri): ByteArray? {
        val input = resolver.openInputStream(uri) ?: return null
        input.use { stream ->
            val bytes = ByteArrayOutputStream()
            val buffer = ByteArray(8192)
            while (true) {
                val count = stream.read(buffer)
                if (count < 0) break
                if (count == 0) continue
                if (bytes.size() + count > MaxTagArtworkBytes) return null
                bytes.write(buffer, 0, count)
            }
            return bytes.toByteArray().takeIf { it.isNotEmpty() }
        }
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
        roots.clear()
        manualIds.clear()
        fileStamps.clear()
        val snapshot = try {
            val json = JSONObject(stateFile.readFully().decodeToString())
            val tracks = json.getJSONArray("tracks")
            val favorites = json.getJSONArray("favorites")
            val savedRoots = json.optJSONArray("roots")
            for (index in 0 until (savedRoots?.length() ?: 0)) {
                val root = savedRoots?.optJSONObject(index) ?: continue
                val owned = root.optJSONArray("ids")
                val ids = (0 until (owned?.length()?.coerceAtMost(MAX_TRACKS) ?: 0)).mapNotNull {
                    owned?.optNonNullString(it)?.takeIf(String::isNotBlank)
                }.toSet()
                val locations = root.optJSONObject("lyricParents")
                val indexed = ids.mapNotNull { id ->
                    val pair = locations?.optJSONArray(id) ?: return@mapNotNull null
                    val uri = pair.optNonNullString(0)
                    val parent = pair.optNonNullString(1)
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
                val size = track.optLong("size", -1L)
                val modified = track.optLong("modified", -1L)
                if (size > 0L && modified > 0L) fileStamps[id] = TrackFileStamp(size, modified)
                val cover = coverFile(id.takeIf { it.matches(SAFE_ID) } ?: "missing")
                CatalogTrack(id, track.getString("title"), track.getString("artist"), track.getString("album"),
                    track.getLong("durationMs"), if (cover.isFile) Uri.fromFile(cover).toString() else null,
                    track.getString("source"))
            }, List(favorites.length().coerceAtMost(MAX_TRACKS), favorites::getString).toSet())
        } catch (_: FileNotFoundException) {
            CatalogSnapshot()
        } catch (_: org.json.JSONException) {
            roots.clear(); manualIds.clear(); fileStamps.clear(); CatalogSnapshot()
        } catch (_: java.io.IOException) {
            roots.clear(); manualIds.clear(); fileStamps.clear(); CatalogSnapshot()
        }
        saved = snapshot
        return snapshot
    }

    private fun write(snapshot: CatalogSnapshot) {
        val array = JSONArray()
        for (track in snapshot.tracks) {
            val row = JSONObject().put("id", track.id).put("title", track.title)
                .put("artist", track.artist).put("album", track.album)
                .put("durationMs", track.durationMs).put("source", track.playbackUri)
            fileStamps[track.id]?.let { stamp ->
                row.put("size", stamp.sizeBytes).put("modified", stamp.lastModifiedMs)
            }
            array.put(row)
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
        const val SCAN_CONCURRENCY = 5
        const val MAX_TRACKS = 10_000
        const val MAX_TREE_ROWS = 25_000
        const val MAX_SIDECAR_CHILDREN = 10_000
        const val MAX_DECODE_PIXELS = 64_000_000L
        const val MAX_CACHE_BYTES = 64L * 1024 * 1024
    }
}

internal data class TrackFileStamp(val sizeBytes: Long, val lastModifiedMs: Long)

internal fun canReuseUnchangedTrack(
    previous: CatalogTrack?,
    savedStamp: TrackFileStamp?,
    freshStamp: TrackFileStamp?,
    hasValidCoverFile: Boolean,
    hasEligibleSidecarCover: Boolean,
): Boolean {
    if (previous == null || savedStamp == null || freshStamp == null || savedStamp != freshStamp) return false
    if (previous.durationMs <= 0L) return false
    if (hasEligibleSidecarCover && !hasValidCoverFile) return false
    return true
}

internal fun needsEmbeddedFallbackStream(
    platformAccepted: Boolean,
    extension: String,
    native: EmbeddedAudioTags,
    hasCover: Boolean,
): Boolean {
    if (!platformAccepted) return true
    return when (extension.lowercase(Locale.ROOT)) {
        "mp3", "flac", "ogg", "opus" ->
            native.title == null || native.artist == null || native.album == null ||
                native.durationMs <= 0L || !hasCover
        "wav" ->
            native.title == null || native.artist == null || native.album == null
        else -> false
    }
}
