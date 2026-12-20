package io.github.shanbei2033.prismwave.nativeapp.catalog

import android.content.Context

internal object OnlineMaterials {
    @Suppress("UNUSED_PARAMETER")
    fun enabled(context: Context): Boolean = true
}

@Suppress("UNUSED_PARAMETER")
internal fun effectiveOnlineMaterialsEnabled(stored: Boolean?, defaultEnabled: Boolean): Boolean = true
