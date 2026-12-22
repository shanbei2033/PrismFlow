package io.github.shanbei2033.prismwave.nativeapp.catalog

internal fun preferredLocalArtwork(cachedOrEmbedded: String?, sidecar: String?): String? =
    cachedOrEmbedded ?: sidecar

internal fun preferredArtworkUri(manual: String?, local: String?, online: String?): String? =
    manual ?: local ?: online

/**
 * Standard online cover & metadata sources (iTunes, NetEase, QQ Music, bounded GDStudio, Deezer, MusicBrainz)
 * are available whenever online materials are enabled; only TheAudioDB remains gated on PERSONAL_ARTWORK.
 */
internal fun isStandardOnlineArtworkSourceAllowed(
    source: MetadataSource,
    onlineMaterialsEnabled: Boolean,
    personalArtworkEnabled: Boolean = false,
): Boolean {
    if (!onlineMaterialsEnabled) return false
    return when (source) {
        MetadataSource.ITunes,
        MetadataSource.NetEase,
        MetadataSource.GdStudio,
        MetadataSource.Deezer,
        MetadataSource.MusicBrainz -> true
        MetadataSource.TheAudioDB -> personalArtworkEnabled
    }
}

/** Cover URL download permission: iTunes / NetEase / QQ Music require only online opt-in; TheAudioDB requires PERSONAL_ARTWORK. */
internal fun isMetadataCoverUrlPermitted(
    url: String,
    onlineMaterialsEnabled: Boolean,
    personalArtworkEnabled: Boolean,
): Boolean {
    if (!onlineMaterialsEnabled) return false
    val isAudioDb = publicImageUrl(url, audioDb = true) != null
    return !isAudioDb || personalArtworkEnabled
}
