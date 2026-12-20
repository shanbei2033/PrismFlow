package io.github.shanbei2033.prismwave.nativeapp

import android.content.Context
import io.github.shanbei2033.prismwave.nativeapp.catalog.CatalogTrack
import io.github.shanbei2033.prismwave.nativeapp.catalog.optNonNullString
import org.json.JSONArray
import org.json.JSONObject
import java.util.Locale
import java.util.UUID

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
