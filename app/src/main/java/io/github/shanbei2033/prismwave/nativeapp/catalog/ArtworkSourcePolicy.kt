package io.github.shanbei2033.prismwave.nativeapp.catalog

internal fun preferredLocalArtwork(cachedOrEmbedded: String?, sidecar: String?): String? =
    cachedOrEmbedded ?: sidecar

internal fun preferredArtworkUri(manual: String?, local: String?, online: String?): String? =
    manual ?: local ?: online
