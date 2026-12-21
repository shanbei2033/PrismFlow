package io.github.shanbei2033.prismwave.nativeapp

import android.content.Context
import io.github.shanbei2033.prismwave.nativeapp.catalog.CatalogTrack
import io.github.shanbei2033.prismwave.nativeapp.catalog.optNonNullString
import io.github.shanbei2033.prismwave.nativeapp.catalog.upgradeHdArtworkUrl
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.net.URI
import java.util.Locale
import java.util.UUID
import java.util.concurrent.Executors

internal data class SavedPlaylist(
    val id: String,
    val name: String,
    val entries: List<SavedPlaylistEntry>,
    val collageEntryIds: List<String> = emptyList()
) {
    /** Stable track identities retained for existing consumers. Never contains a playback URL. */
    val tracks: List<String> get() = entries.map(SavedPlaylistEntry::trackId)
    val collageEntries: List<SavedPlaylistEntry> get() = collageEntryIds.mapNotNull { id ->
        entries.firstOrNull { it.entryId == id }
    }.takeIf { it.size == 4 }.orEmpty()
}

internal data class SavedPlaylistEntry(
    val entryId: String,
    val trackId: String,
    val title: String = "",
    val artist: String = "",
    val album: String = "",
    val durationMs: Long = 0,
    val provider: String? = null,
    val providerTrackId: String? = null
) {
    internal val identity: PlaylistProviderIdentity?
        get() = PlaylistProviderIdentity.safe(provider, providerTrackId)

    fun metadataOnly(): CatalogTrack = CatalogTrack(
        trackId, title.ifBlank { "未找到曲目" }, artist, album, durationMs,
        provider = provider, providerTrackId = providerTrackId
    )
}

internal data class ResolvedPlaylistEntry(
    val entry: SavedPlaylistEntry,
    val track: CatalogTrack,
    /** Presence in a currently loaded catalog, NOT a grant to play or stream the current item. */
    val isInCurrentCatalog: Boolean
)

/** Accepts only current authorized catalog snapshots, never an old URI as proof of availability. */
internal class PlaylistTrackResolver(
    local: Iterable<CatalogTrack>,
    online: Iterable<CatalogTrack> = emptyList()
) {
    private val localById = local.associateBy(CatalogTrack::id)
    private val onlineById = online.associateBy(CatalogTrack::id)
    private val onlineByProvider = online.mapNotNull { track ->
        PlaylistProviderIdentity.safe(track.provider, track.providerTrackId)?.let { it to track }
    }.toMap()

    fun resolve(entry: SavedPlaylistEntry): ResolvedPlaylistEntry {
        val remoteKey = entry.identity
        val fresh = if (remoteKey != null) onlineByProvider[remoteKey]
            else localById[entry.trackId] ?: onlineById[entry.trackId]
        return ResolvedPlaylistEntry(entry, fresh ?: entry.metadataOnly(), fresh != null)
    }

    /** One ordered UI row per persisted entry, even when it cannot currently be played. */
    fun resolve(playlist: SavedPlaylist): List<ResolvedPlaylistEntry> = playlist.entries.map(::resolve)

    /** Positional artwork hints for a manually selected 2×2 cover; a missing URI is a placeholder. */
    fun resolveCollage(playlist: SavedPlaylist): List<String?> = playlist.collageEntries.map {
        resolve(it).track.artworkUri
    }
}

internal data class PlaylistProviderIdentity(val provider: String, val trackId: String) {
    companion object {
        private val ProviderPattern = Regex("[a-z0-9][a-z0-9._-]{0,31}")
        private val TrackPattern = Regex("[A-Za-z0-9][A-Za-z0-9._-]{0,127}")

        fun safe(provider: String?, trackId: String?): PlaylistProviderIdentity? {
            val p = provider?.trim()?.lowercase(Locale.ROOT) ?: return null
            val t = trackId?.trim() ?: return null
            return if (p.matches(ProviderPattern) && t.matches(TrackPattern))
                PlaylistProviderIdentity(p, t) else null
        }
    }
}

internal class NativeCollections(context: Context) {
    private val prefs = context.applicationContext.getSharedPreferences(PrefsName, Context.MODE_PRIVATE)
    private val read = runCatching {
        PlaylistCollectionsCodec.load(prefs.getString(CurrentKey, null), prefs.getString(LegacyKey, null))
    }
    val loadFailed: Boolean = read.isFailure
    @Volatile var playlists: List<SavedPlaylist> = read.getOrDefault(emptyList())
        private set

    @Synchronized fun create(name: String): Boolean {
        val clean = cleanPlaylistName(name) ?: return false
        return store(playlists + SavedPlaylist(UUID.randomUUID().toString(), clean, emptyList()))
    }

    @Synchronized fun rename(id: String, name: String): Boolean {
        val clean = cleanPlaylistName(name) ?: return false
        return update(id) { it.copy(name = clean) }
    }

    @Synchronized fun delete(id: String): Boolean =
        if (playlists.none { it.id == id }) false else store(playlists.filterNot { it.id == id })

    @Synchronized fun append(id: String, track: CatalogTrack): Boolean {
        val entry = playlistReference(track) ?: return false
        return update(id) { it.withAdded(entry) }
    }

    /** Retains the old local-ID call path; new entries should use the metadata-preserving overload. */
    @Synchronized fun append(id: String, track: String): Boolean {
        val safeId = cleanTrackId(track) ?: return false
        return update(id) { playlist ->
            playlist.withAdded(SavedPlaylistEntry(newEntryId(), safeId))
        }
    }

    @Synchronized fun remove(id: String, track: String): Boolean = update(id) { playlist ->
        playlist.without { it.trackId == track }
    }

    @Synchronized fun removeEntry(id: String, entryId: String): Boolean = update(id) { playlist ->
        playlist.without { it.entryId == entryId }
    }

    /** Explicit bulk delete of saved references only; do not call on a rescan or revoked SAF grant. */
    @Synchronized fun removeTrack(track: String): Boolean =
        store(playlists.map { it.without { entry -> entry.trackId == track } })

    @Synchronized fun move(id: String, from: Int, to: Int): Boolean = update(id) {
        it.withMoved(from, to) ?: return@update null
    }

    /** Useful when a UI exposed stable row keys and an earlier index may have gone stale. */
    @Synchronized fun moveEntry(id: String, entryId: String, to: Int): Boolean = update(id) {
        it.withMoved(it.entries.indexOfFirst { row -> row.entryId == entryId }, to) ?: return@update null
    }

    /** Null restores generated art, otherwise four unique entry IDs from this playlist. */
    @Synchronized fun setCollage(id: String, selection: List<String>?): Boolean = update(id) {
        it.withCollage(selection)
    }

    @Synchronized fun findSavedReference(trackId: String): SavedPlaylistEntry? =
        playlists.asSequence().flatMap { it.entries.asSequence() }.firstOrNull { it.trackId == trackId }

    private fun update(id: String, action: (SavedPlaylist) -> SavedPlaylist?): Boolean {
        val index = playlists.indexOfFirst { it.id == id }
        if (index < 0) return false
        val changed = action(playlists[index]) ?: return false
        if (changed == playlists[index]) return !loadFailed
        return store(playlists.toMutableList().apply { set(index, changed) })
    }

    private fun store(value: List<SavedPlaylist>): Boolean {
        if (loadFailed) return false
        if (value == playlists) return true
        return runCatching {
            // Keep the original version as a migration backup; refuse writes if v2 parsing fails.
            prefs.edit().putString(CurrentKey, PlaylistCollectionsCodec.encode(value)).apply()
            playlists = value
            true
        }.getOrDefault(false)
    }

    private companion object {
        const val PrefsName = "native-collections-v1"
        const val LegacyKey = "list"
        const val CurrentKey = "list-v2"
    }
}

private val TrackIdPattern = Regex("[A-Za-z0-9][A-Za-z0-9._:-]{0,219}")
private val OpaqueIdPattern = Regex("[A-Za-z0-9][A-Za-z0-9._-]{0,99}")
private val UnsafeMetadata = Regex("(?i)\\b(?:https?|content|file|ftp)://\\S+")
private val ControlCharacters = Regex("[\\u0000-\\u001F\\u007F]")

internal fun cleanTrackId(raw: String): String? = raw.trim().takeIf { it.matches(TrackIdPattern) }
private fun cleanOpaqueId(raw: String): String? = raw.trim().takeIf { it.matches(OpaqueIdPattern) }
private fun cleanPlaylistName(raw: String): String? =
    raw.replace(ControlCharacters, " ").trim().take(80).takeIf(String::isNotBlank)
private fun cleanSavedText(raw: String): String =
    raw.replace(ControlCharacters, " ").replace(UnsafeMetadata, "").trim().take(240)

private fun newEntryId(): String = UUID.randomUUID().toString()
private fun legacyEntryId(playlistId: String, trackId: String): String = UUID.nameUUIDFromBytes(
    ("prismwave-playlist-v1\u0000" + playlistId + "\u0000" + trackId).toByteArray(Charsets.UTF_8)
).toString()

internal fun playlistReference(track: CatalogTrack, entryId: String = newEntryId()): SavedPlaylistEntry? {
    val id = cleanTrackId(track.id) ?: return null
    val identity = PlaylistProviderIdentity.safe(track.provider, track.providerTrackId)
    if ((track.provider != null || track.providerTrackId != null) && identity == null) return null
    return SavedPlaylistEntry(
        cleanOpaqueId(entryId) ?: return null,
        id,
        cleanSavedText(track.title),
        cleanSavedText(track.artist),
        cleanSavedText(track.album),
        track.durationMs.coerceAtLeast(0L),
        identity?.provider,
        identity?.trackId
    )
}

/** Same song rule as the Windows playlist: one canonical local/provider identity. */
internal fun SavedPlaylist.withAdded(entry: SavedPlaylistEntry): SavedPlaylist {
    val previous = entries.firstOrNull {
        it.trackId == entry.trackId || (entry.identity != null && it.identity == entry.identity)
    }
    if (previous == null) return copy(entries = entries + entry)
    // Enrich a migrated ID-only row when fresh metadata becomes available, without duplicating it.
    // Identity and available metadata cannot be removed by the legacy append overload.
    if ((previous.identity != null && entry.identity == null) ||
        (previous.identity != null && entry.identity != null && previous.identity != entry.identity))
        return this
    if (entry.identity != null && entries.any { it.entryId != previous.entryId && it.identity == entry.identity })
        return this
    val merged = entry.copy(
        entryId = previous.entryId,
        trackId = previous.trackId,
        title = entry.title.ifBlank { previous.title },
        artist = entry.artist.ifBlank { previous.artist },
        album = entry.album.ifBlank { previous.album },
        durationMs = entry.durationMs.takeIf { it > 0 } ?: previous.durationMs
    )
    return copy(entries = entries.map { if (it.entryId == previous.entryId) merged else it })
}

internal fun SavedPlaylist.without(remove: (SavedPlaylistEntry) -> Boolean): SavedPlaylist {
    val remaining = entries.filterNot(remove)
    if (remaining.size == entries.size) return this
    val stillHasCover = collageEntryIds.all { id -> remaining.any { it.entryId == id } }
    return copy(entries = remaining, collageEntryIds = if (stillHasCover) collageEntryIds else emptyList())
}

internal fun SavedPlaylist.withMoved(from: Int, to: Int): SavedPlaylist? {
    if (from !in entries.indices || to !in entries.indices) return null
    if (from == to) return this
    val order = entries.toMutableList()
    order.add(to, order.removeAt(from))
    return copy(entries = order)
}

internal fun SavedPlaylist.withCollage(selection: List<String>?): SavedPlaylist? {
    if (selection == null) return copy(collageEntryIds = emptyList())
    if (selection.size != 4 || selection.toSet().size != 4 ||
        selection.any { id -> entries.none { it.entryId == id } }) return null
    return copy(collageEntryIds = selection.toList())
}

internal object PlaylistCollectionsCodec {
    fun load(current: String?, legacy: String?): List<SavedPlaylist> {
        if (current == null) return readLegacy(legacy)
        val root = JSONObject(current)
        require(root.getInt("version") == 2)
        val items = root.getJSONArray("playlists")
        val seen = HashSet<String>()
        return List(items.length()) { index ->
            val json = items.getJSONObject(index)
            val id = requireNotNull(cleanOpaqueId(json.getString("id")))
            require(seen.add(id))
            val name = requireNotNull(cleanPlaylistName(json.getString("name")))
            val rows = json.getJSONArray("entries")
            val entryIds = HashSet<String>()
            val songIds = HashSet<String>()
            val providerIds = HashSet<PlaylistProviderIdentity>()
            val entries = List(rows.length()) { rowIndex ->
                val row = rows.getJSONObject(rowIndex)
                val entryId = requireNotNull(cleanOpaqueId(row.getString("id")))
                val trackId = requireNotNull(cleanTrackId(row.getString("trackId")))
                val provider = row.optNonNullString("provider").takeIf(String::isNotBlank)
                val providerTrackId = row.optNonNullString("providerTrackId").takeIf(String::isNotBlank)
                val identity = PlaylistProviderIdentity.safe(provider, providerTrackId)
                require((provider == null && providerTrackId == null) || identity != null)
                require(entryIds.add(entryId) && songIds.add(trackId) &&
                    (identity == null || providerIds.add(identity)))
                SavedPlaylistEntry(entryId, trackId, cleanSavedText(row.optNonNullString("title")),
                    cleanSavedText(row.optNonNullString("artist")), cleanSavedText(row.optNonNullString("album")),
                    row.optLong("durationMs").coerceAtLeast(0L), identity?.provider, identity?.trackId)
            }
            val cover = json.optJSONArray("collage")
            val playlist = SavedPlaylist(id, name, entries)
            if (cover == null || cover.length() == 0) playlist
            else requireNotNull(playlist.withCollage(List(cover.length(), cover::getString)))
        }
    }

    private fun readLegacy(raw: String?): List<SavedPlaylist> {
        if (raw == null) return emptyList()
        val items = JSONArray(raw)
        val seen = HashSet<String>()
        return List(items.length()) { index ->
            val row = items.getJSONObject(index)
            val id = requireNotNull(cleanOpaqueId(row.getString("id")))
            require(seen.add(id))
            val name = requireNotNull(cleanPlaylistName(row.getString("name")))
            val tracks = row.getJSONArray("tracks")
            val refs = List(tracks.length()) { item ->
                val stable = requireNotNull(cleanTrackId(tracks.getString(item)))
                SavedPlaylistEntry(legacyEntryId(id, stable), stable)
            }.distinctBy(SavedPlaylistEntry::trackId)
            SavedPlaylist(id, name, refs)
        }
    }

    fun encode(items: List<SavedPlaylist>): String {
        val list = JSONArray()
        for (playlist in items) {
            val rows = JSONArray()
            for (entry in playlist.entries) {
                // Allowlist fields: never include waveform bytes, artwork or playback URI, cookies or headers.
                val row = JSONObject()
                    .put("id", requireNotNull(cleanOpaqueId(entry.entryId)))
                    .put("trackId", requireNotNull(cleanTrackId(entry.trackId)))
                    .put("title", cleanSavedText(entry.title))
                    .put("artist", cleanSavedText(entry.artist))
                    .put("album", cleanSavedText(entry.album))
                    .put("durationMs", entry.durationMs.coerceAtLeast(0L))
                entry.identity?.let { row.put("provider", it.provider).put("providerTrackId", it.trackId) }
                rows.put(row)
            }
            list.put(JSONObject()
                .put("id", requireNotNull(cleanOpaqueId(playlist.id)))
                .put("name", requireNotNull(cleanPlaylistName(playlist.name)))
                .put("entries", rows)
                .put("collage", JSONArray(playlist.collageEntryIds)))
        }
        return JSONObject().put("version", 2).put("playlists", list).toString()
    }
}

internal data class SavedOnlineTrackRecord(
    val track: CatalogTrack,
    val isFavorite: Boolean = false,
)

private val SavedOnlineProviderPattern = Regex("[a-z0-9][a-z0-9._-]{0,31}")
private val SavedOnlineIsrcPattern = Regex("[A-Z]{2}[A-Z0-9]{3}[0-9]{7}")
private val SavedOnlineSensitiveQueryPattern = Regex("""(?i)(?:^|&)(?:token|access_token|sig|signature|expires|exp|auth|auth_key|key|cookie|wsSecret|wsTime|sign)=""")

internal fun sanitizeSavedOnlineArtworkUri(raw: String?): String? {
    val trimmed = raw?.trim()?.takeIf(String::isNotBlank) ?: return null
    val upgraded = upgradeHdArtworkUrl(trimmed)
    if (upgraded.length > 512) return null
    val uri = runCatching { URI(upgraded) }.getOrNull() ?: return null
    if (uri.scheme != "https" || uri.host.isNullOrBlank() || uri.rawUserInfo != null ||
        uri.rawFragment != null || uri.port !in setOf(-1, 443) || uri.rawPath.isNullOrBlank()
    ) return null
    val query = uri.rawQuery
    if (query != null && SavedOnlineSensitiveQueryPattern.containsMatchIn(query)) return null
    return upgraded
}

internal fun sanitizeSavedOnlinePlaybackUri(raw: String?): String? {
    val trimmed = raw?.trim()?.takeIf(String::isNotBlank) ?: return null
    if (trimmed.length > 512) return null
    val uri = runCatching { URI(trimmed) }.getOrNull() ?: return null
    if (uri.scheme != "https" || uri.rawUserInfo != null || uri.rawFragment != null ||
        uri.rawQuery != null || uri.port !in setOf(-1, 443)
    ) return null
    val host = uri.host?.lowercase(Locale.ROOT) ?: return null
    val path = uri.rawPath.orEmpty()
    // Keep only durable public non-signed stream endpoints; signed CDN URLs resolve freshly on play.
    return if (host == "api.audius.co" && path.matches(Regex("""/v1/tracks/[A-Za-z0-9]{1,32}/stream"""))) {
        trimmed
    } else null
}

internal object SavedOnlineTracksCodec {
    const val MAX_SAVED_ONLINE_TRACKS = 2_000

    fun sanitize(track: CatalogTrack): CatalogTrack? {
        if (track.playbackUri?.startsWith("content:", ignoreCase = true) == true) return null
        val id = cleanTrackId(track.id) ?: return null
        if (id.startsWith("local:") || id.startsWith("saf:") || id.startsWith("hits:")) return null
        val title = cleanSavedText(track.title).takeIf(String::isNotBlank) ?: return null
        val rawProvider = track.provider?.trim()?.lowercase(Locale.ROOT)?.takeIf(String::isNotBlank)
        val rawProviderId = track.providerTrackId?.trim()?.takeIf(String::isNotBlank)
        val identity = PlaylistProviderIdentity.safe(rawProvider, rawProviderId)
        val validProvider = when {
            rawProvider != null && rawProviderId != null -> {
                if (identity == null) return null
                identity.provider to identity.trackId
            }
            rawProvider != null -> {
                if (!rawProvider.matches(SavedOnlineProviderPattern)) return null
                rawProvider to null
            }
            rawProviderId != null -> return null
            else -> null to null
        }
        val cleanIsrc = track.isrc?.trim()?.uppercase(Locale.ROOT)
            ?.takeIf { it.matches(SavedOnlineIsrcPattern) }
        return CatalogTrack(
            id = id,
            title = title,
            artist = cleanSavedText(track.artist),
            album = cleanSavedText(track.album),
            durationMs = track.durationMs.coerceAtLeast(0L),
            artworkUri = sanitizeSavedOnlineArtworkUri(track.artworkUri),
            playbackUri = sanitizeSavedOnlinePlaybackUri(track.playbackUri),
            provider = validProvider.first,
            providerTrackId = validProvider.second,
            isrc = cleanIsrc,
        )
    }

    fun load(raw: String?): List<SavedOnlineTrackRecord> {
        if (raw.isNullOrBlank()) return emptyList()
        val root = JSONObject(raw)
        require(root.getInt("version") == 1)
        val rows = root.getJSONArray("tracks")
        val seenIds = HashSet<String>()
        val seenProviders = HashSet<PlaylistProviderIdentity>()
        val out = ArrayList<SavedOnlineTrackRecord>(minOf(rows.length(), MAX_SAVED_ONLINE_TRACKS))
        for (i in 0 until minOf(rows.length(), MAX_SAVED_ONLINE_TRACKS)) {
            val row = rows.optJSONObject(i) ?: continue
            val candidate = CatalogTrack(
                id = row.optNonNullString("id"),
                title = row.optNonNullString("title"),
                artist = row.optNonNullString("artist"),
                album = row.optNonNullString("album"),
                durationMs = row.optLong("durationMs", 0L).coerceAtLeast(0L),
                artworkUri = row.optNonNullString("artworkUri").takeIf(String::isNotBlank),
                playbackUri = row.optNonNullString("playbackUri").takeIf(String::isNotBlank),
                provider = row.optNonNullString("provider").takeIf(String::isNotBlank),
                providerTrackId = row.optNonNullString("providerTrackId").takeIf(String::isNotBlank),
                isrc = row.optNonNullString("isrc").takeIf(String::isNotBlank),
            )
            val clean = sanitize(candidate) ?: continue
            val identity = PlaylistProviderIdentity.safe(clean.provider, clean.providerTrackId)
            if (!seenIds.add(clean.id)) continue
            if (identity != null && !seenProviders.add(identity)) continue
            out += SavedOnlineTrackRecord(clean, isFavorite = row.optBoolean("favorite", false))
        }
        return out
    }

    fun encode(items: List<SavedOnlineTrackRecord>): String {
        val list = JSONArray()
        for (record in items.take(MAX_SAVED_ONLINE_TRACKS)) {
            val clean = sanitize(record.track) ?: continue
            val row = JSONObject()
                .put("id", clean.id)
                .put("title", clean.title)
                .put("artist", clean.artist)
                .put("album", clean.album)
                .put("durationMs", clean.durationMs)
                .put("favorite", record.isFavorite)
            clean.artworkUri?.let { row.put("artworkUri", it) }
            clean.playbackUri?.let { row.put("playbackUri", it) }
            clean.provider?.let { row.put("provider", it) }
            clean.providerTrackId?.let { row.put("providerTrackId", it) }
            clean.isrc?.let { row.put("isrc", it) }
            list.put(row)
        }
        return JSONObject().put("version", 1).put("tracks", list).toString()
    }
}

/**
 * Persistent store for online tracks explicitly saved to Library ("添加到曲库").
 * Uses atomic temp-rename disk writes serialized on a dedicated daemon worker so
 * local SAF library rescans never wipe saved online tracks and UI threads never block on I/O.
 */
internal class SavedOnlineTracksStore(private val file: File) {
    private val writeExecutor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "saved-online-tracks-io").apply { isDaemon = true }
    }

    @Volatile var loadFailed: Boolean = false
        private set

    @Volatile var records: List<SavedOnlineTrackRecord> = emptyList()
        private set

    private var loaded: Boolean = false

    val tracks: List<CatalogTrack>
        get() = records.map(SavedOnlineTrackRecord::track)

    val trackIds: Set<String>
        get() = records.mapTo(LinkedHashSet()) { it.track.id }

    val favoriteIds: Set<String>
        get() = records.asSequence().filter(SavedOnlineTrackRecord::isFavorite).map { it.track.id }.toSet()

    @Synchronized fun ensureLoaded() {
        if (loaded) return
        loadFromDisk()
    }

    @Synchronized fun loadFromDisk() {
        loaded = true
        if (!file.isFile) {
            records = emptyList()
            loadFailed = false
            return
        }
        val parsed = runCatching {
            SavedOnlineTracksCodec.load(file.readText(Charsets.UTF_8))
        }
        if (parsed.isSuccess) {
            records = parsed.getOrDefault(emptyList())
            loadFailed = false
        } else {
            loadFailed = true
        }
    }

    fun contains(id: String): Boolean = records.any { it.track.id == id }

    fun findMatchingId(track: CatalogTrack): String? {
        val identity = PlaylistProviderIdentity.safe(track.provider, track.providerTrackId)
        return records.firstOrNull { existing ->
            existing.track.id == track.id ||
                (identity != null && PlaylistProviderIdentity.safe(existing.track.provider, existing.track.providerTrackId) == identity)
        }?.track?.id
    }

    fun contains(track: CatalogTrack): Boolean = findMatchingId(track) != null

    fun find(id: String): CatalogTrack? = records.firstOrNull { it.track.id == id }?.track

    @Synchronized fun add(track: CatalogTrack): Boolean {
        ensureLoaded()
        if (loadFailed) return false
        val clean = SavedOnlineTracksCodec.sanitize(track) ?: return false
        val incomingIdentity = PlaylistProviderIdentity.safe(clean.provider, clean.providerTrackId)
        val existingIdx = records.indexOfFirst { existing ->
            existing.track.id == clean.id ||
                (incomingIdentity != null &&
                    PlaylistProviderIdentity.safe(existing.track.provider, existing.track.providerTrackId) == incomingIdentity)
        }
        val next = if (existingIdx >= 0) {
            val prev = records[existingIdx]
            val merged = prev.track.copy(
                title = clean.title.ifBlank { prev.track.title },
                artist = clean.artist.ifBlank { prev.track.artist },
                album = clean.album.ifBlank { prev.track.album },
                durationMs = clean.durationMs.takeIf { it > 0L } ?: prev.track.durationMs,
                artworkUri = clean.artworkUri ?: prev.track.artworkUri,
                playbackUri = clean.playbackUri ?: prev.track.playbackUri,
                provider = clean.provider ?: prev.track.provider,
                providerTrackId = clean.providerTrackId ?: prev.track.providerTrackId,
                isrc = clean.isrc ?: prev.track.isrc,
            )
            records.toMutableList().apply { set(existingIdx, prev.copy(track = merged)) }
        } else {
            (listOf(SavedOnlineTrackRecord(clean)) + records)
                .take(SavedOnlineTracksCodec.MAX_SAVED_ONLINE_TRACKS)
        }
        return persist(next)
    }

    @Synchronized fun remove(id: String): Boolean {
        ensureLoaded()
        if (loadFailed) return false
        val next = records.filterNot { it.track.id == id }
        if (next.size == records.size) return false
        return persist(next)
    }

    @Synchronized fun setFavorite(id: String, enabled: Boolean): Boolean {
        ensureLoaded()
        if (loadFailed) return false
        val idx = records.indexOfFirst { it.track.id == id }
        if (idx < 0) return false
        if (records[idx].isFavorite == enabled) return true
        val next = records.toMutableList().apply { set(idx, records[idx].copy(isFavorite = enabled)) }
        return persist(next)
    }

    @Synchronized fun updateArtwork(id: String, artworkUri: String): Boolean {
        ensureLoaded()
        if (loadFailed) return false
        val cleanArt = sanitizeSavedOnlineArtworkUri(artworkUri) ?: return false
        val idx = records.indexOfFirst { it.track.id == id }
        if (idx < 0) return false
        if (records[idx].track.artworkUri == cleanArt) return true
        val next = records.toMutableList().apply {
            set(idx, records[idx].copy(track = records[idx].track.copy(artworkUri = cleanArt)))
        }
        return persist(next)
    }

    private fun persist(next: List<SavedOnlineTrackRecord>): Boolean {
        val payload = runCatching { SavedOnlineTracksCodec.encode(next) }.getOrNull() ?: return false
        records = next
        writeExecutor.execute {
            runCatching {
                file.parentFile?.mkdirs()
                val tmp = File(file.parentFile, "${file.name}.tmp")
                tmp.writeText(payload, Charsets.UTF_8)
                if (!tmp.renameTo(file)) {
                    tmp.copyTo(file, overwrite = true)
                    tmp.delete()
                }
            }
        }
        return true
    }

    internal fun flushForTests() {
        writeExecutor.submit {}.get()
    }

    companion object {
        @Volatile private var instance: SavedOnlineTracksStore? = null

        fun shared(context: Context): SavedOnlineTracksStore =
            instance ?: synchronized(this) {
                instance ?: SavedOnlineTracksStore(
                    File(context.applicationContext.filesDir, "saved-online-tracks-v1.json"),
                ).also { instance = it }
            }
    }
}
