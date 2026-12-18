package io.github.shanbei2033.prismwave.nativeapp.catalog

import android.content.Context
import io.github.shanbei2033.prismwave.nativeapp.BuildConfig

internal object OnlineMaterials {
    private const val Store = "online-materials-v1"
    private const val Enabled = "enabled"

    fun enabled(context: Context): Boolean {
        val preferences = context.applicationContext.getSharedPreferences(Store, Context.MODE_PRIVATE)
        val stored = if (preferences.contains(Enabled)) preferences.getBoolean(Enabled, false) else null
        return effectiveOnlineMaterialsEnabled(stored, BuildConfig.ONLINE_MATERIALS_DEFAULT)
    }

    fun setEnabled(context: Context, enabled: Boolean) {
        context.applicationContext.getSharedPreferences(Store, Context.MODE_PRIVATE)
            .edit().putBoolean(Enabled, enabled).apply()
    }
}

internal fun onlineMaterialsDefault(
    debug: Boolean,
    ownerWordLyrics: Boolean,
    personalArtwork: Boolean,
    personalNetEaseLyrics: Boolean,
    personalUnisonLyrics: Boolean,
): Boolean = debug && ownerWordLyrics && personalArtwork && personalNetEaseLyrics && personalUnisonLyrics

internal fun effectiveOnlineMaterialsEnabled(stored: Boolean?, defaultEnabled: Boolean): Boolean =
    stored ?: defaultEnabled
