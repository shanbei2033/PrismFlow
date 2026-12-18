package io.github.shanbei2033.prismwave.nativeapp.catalog

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import io.github.shanbei2033.prismwave.nativeapp.BuildConfig
import io.github.shanbei2033.prismwave.nativeapp.ui.ONLINE_MATERIALS_PRIVACY_EN
import io.github.shanbei2033.prismwave.nativeapp.ui.ONLINE_MATERIALS_PRIVACY_ZH

class OnlineMaterialsTest {
    @Test fun generatedBuildConfigEnablesTheUnifiedFirstRunDefault() {
        assertTrue(BuildConfig.ONLINE_MATERIALS_DEFAULT)
    }

    @Test fun savedChoiceOverridesBuildDefault() {
        assertTrue(effectiveOnlineMaterialsEnabled(null, true))
        assertFalse(effectiveOnlineMaterialsEnabled(null, false))
        assertFalse(effectiveOnlineMaterialsEnabled(false, true))
        assertTrue(effectiveOnlineMaterialsEnabled(true, false))
        assertEquals(false, effectiveOnlineMaterialsEnabled(false, true))
    }

    @Test fun privacyCopySeparatesGenericMetadataFromProviderIdentifiers() {
        assertTrue(ONLINE_MATERIALS_PRIVACY_EN.contains("title, artist, album, and duration"))
        assertTrue(ONLINE_MATERIALS_PRIVACY_EN.contains("NetEase lyric lookups may also receive the NetEase track ID"))
        assertTrue(ONLINE_MATERIALS_PRIVACY_EN.contains("AMLL may additionally use an available QQ MID, NetEase ID, or ISRC"))
        assertTrue(ONLINE_MATERIALS_PRIVACY_EN.contains("Provider categories:"))
        assertTrue(ONLINE_MATERIALS_PRIVACY_ZH.contains("网易云歌词查询还可能接收网易云曲目 ID"))
        assertTrue(ONLINE_MATERIALS_PRIVACY_ZH.contains("AMLL 查询还可能使用已有的 QQ MID、网易云 ID 或 ISRC"))
        assertFalse(ONLINE_MATERIALS_PRIVACY_EN.contains("?q="))
        assertFalse(ONLINE_MATERIALS_PRIVACY_ZH.contains("?q="))
    }
}
