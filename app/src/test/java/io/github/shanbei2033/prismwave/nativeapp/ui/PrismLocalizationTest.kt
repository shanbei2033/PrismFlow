package io.github.shanbei2033.prismwave.nativeapp.ui

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Locale

class PrismLocalizationTest {

    @Test
    fun appLanguageTagParsingHandlesCanonicalAliasesAndFallback() {
        assertEquals(PrismAppLanguage.System, PrismAppLanguage.fromTag(null))
        assertEquals(PrismAppLanguage.System, PrismAppLanguage.fromTag(""))
        assertEquals(PrismAppLanguage.System, PrismAppLanguage.fromTag("   "))
        assertEquals(PrismAppLanguage.System, PrismAppLanguage.fromTag("system"))
        assertEquals(PrismAppLanguage.System, PrismAppLanguage.fromTag("SYSTEM"))
        assertEquals(PrismAppLanguage.System, PrismAppLanguage.fromTag("unknown-tag"))

        assertEquals(PrismAppLanguage.ZhHans, PrismAppLanguage.fromTag("zh-Hans"))
        assertEquals(PrismAppLanguage.ZhHans, PrismAppLanguage.fromTag("zh-hans"))
        assertEquals(PrismAppLanguage.ZhHans, PrismAppLanguage.fromTag("ZhHans"))
        assertEquals(PrismAppLanguage.ZhHans, PrismAppLanguage.fromTag("zh-CN"))
        assertEquals(PrismAppLanguage.ZhHans, PrismAppLanguage.fromTag("zh-Hans-HK"))

        assertEquals(PrismAppLanguage.ZhHant, PrismAppLanguage.fromTag("zh-Hant"))
        assertEquals(PrismAppLanguage.ZhHant, PrismAppLanguage.fromTag("zh-hant"))
        assertEquals(PrismAppLanguage.ZhHant, PrismAppLanguage.fromTag("ZhHant"))
        assertEquals(PrismAppLanguage.ZhHant, PrismAppLanguage.fromTag("zh-Hant-CN"))
        assertEquals(PrismAppLanguage.ZhHant, PrismAppLanguage.fromTag("zh-TW"))
        assertEquals(PrismAppLanguage.ZhHant, PrismAppLanguage.fromTag("zh-HK"))
        assertEquals(PrismAppLanguage.ZhHant, PrismAppLanguage.fromTag("zh-MO"))

        assertEquals(PrismAppLanguage.En, PrismAppLanguage.fromTag("en"))
        assertEquals(PrismAppLanguage.En, PrismAppLanguage.fromTag("EN"))
        assertEquals(PrismAppLanguage.En, PrismAppLanguage.fromTag("en-US"))

        // Round-trip every enum entry via its persisted tag.
        for (entry in PrismAppLanguage.entries) {
            assertEquals(entry, PrismAppLanguage.fromTag(entry.tag))
        }
    }

    @Test
    fun resolveSystemLanguageDetectsTraditionalSimplifiedAndEnglish() {
        assertEquals(PrismAppLanguage.ZhHant, PrismLocalization.resolveSystemLanguage(Locale.forLanguageTag("zh-Hant")))
        assertEquals(PrismAppLanguage.ZhHant, PrismLocalization.resolveSystemLanguage(Locale.forLanguageTag("zh-Hant-TW")))
        assertEquals(PrismAppLanguage.ZhHant, PrismLocalization.resolveSystemLanguage(Locale.forLanguageTag("zh-Hant-HK")))
        assertEquals(PrismAppLanguage.ZhHant, PrismLocalization.resolveSystemLanguage(Locale.TAIWAN))
        assertEquals(PrismAppLanguage.ZhHant, PrismLocalization.resolveSystemLanguage(Locale.forLanguageTag("zh-HK")))
        assertEquals(PrismAppLanguage.ZhHant, PrismLocalization.resolveSystemLanguage(Locale.forLanguageTag("zh-MO")))

        assertEquals(PrismAppLanguage.ZhHans, PrismLocalization.resolveSystemLanguage(Locale.SIMPLIFIED_CHINESE))
        assertEquals(PrismAppLanguage.ZhHans, PrismLocalization.resolveSystemLanguage(Locale.forLanguageTag("zh-Hans")))
        assertEquals(PrismAppLanguage.ZhHans, PrismLocalization.resolveSystemLanguage(Locale.forLanguageTag("zh-Hans-HK")))
        assertEquals(PrismAppLanguage.ZhHans, PrismLocalization.resolveSystemLanguage(Locale.forLanguageTag("zh-SG")))
        assertEquals(PrismAppLanguage.ZhHans, PrismLocalization.resolveSystemLanguage(Locale.forLanguageTag("zh")))

        assertEquals(PrismAppLanguage.En, PrismLocalization.resolveSystemLanguage(Locale.US))
        assertEquals(PrismAppLanguage.En, PrismLocalization.resolveSystemLanguage(Locale.UK))
        assertEquals(PrismAppLanguage.En, PrismLocalization.resolveSystemLanguage(Locale.JAPAN))
        assertEquals(PrismAppLanguage.En, PrismLocalization.resolveSystemLanguage(Locale.FRENCH))
    }

    @Test
    fun resolveLanguageRespectsExplicitOverridesOverSystemLocale() {
        val tw = Locale.TAIWAN
        val us = Locale.US
        assertEquals(PrismAppLanguage.ZhHant, PrismLocalization.resolveLanguage(PrismAppLanguage.System, tw))
        assertEquals(PrismAppLanguage.En, PrismLocalization.resolveLanguage(PrismAppLanguage.System, us))
        assertEquals(PrismAppLanguage.ZhHans, PrismLocalization.resolveLanguage(PrismAppLanguage.ZhHans, us))
        assertEquals(PrismAppLanguage.ZhHant, PrismLocalization.resolveLanguage(PrismAppLanguage.ZhHant, us))
        assertEquals(PrismAppLanguage.En, PrismLocalization.resolveLanguage(PrismAppLanguage.En, tw))
    }

    @Test
    fun curatedGlossaryConvertsAllAuthenticMusicDomainTerms() {
        val expected = listOf(
            "播放队列" to "播放佇列",
            "逐字歌词" to "逐字歌詞",
            "在线" to "線上",
            "离线" to "離線",
            "减弱动态效果" to "減弱動態效果",
            "液态玻璃" to "液態玻璃",
            "跟随系统" to "跟隨系統",
            "简体中文" to "簡體中文",
            "繁体中文" to "繁體中文",
            "本地曲库" to "本機曲庫",
            "文件夹" to "資料夾",
            "默认" to "預設",
            "搜索" to "搜尋",
            "登录" to "登入",
            "刷新" to "重新整理",
            "保存" to "儲存",
            "扫描" to "掃描",
            "设置" to "設定",
            "导入" to "匯入",
            "导出" to "匯出",
            "音频" to "音訊",
            "缓存" to "快取",
            "网络" to "網路",
            "连接" to "連線",
            "质量" to "品質",
            "无损" to "無損",
            "均衡器" to "等化器",
            "添加到曲库" to "加入曲庫",
            "单曲循环" to "單曲循環",
            "列表循环" to "列表循環",
            "随机播放" to "隨機播放",
            "顺序播放" to "順序播放",
            "为你推荐" to "為你推薦",
            "首页" to "首頁",
            "艺人" to "藝人",
            "曲库" to "曲庫",
            "歌单" to "歌單",
            "专辑" to "專輯",
            "趋势" to "趨勢",
            "歌词" to "歌詞",
            "电台" to "電台",
            "频道" to "頻道",
            "换一批" to "換一批",
            "语言" to "語言",
            "诊断" to "診斷",
            "日志" to "日誌",
            "信息" to "資訊",
            "账号" to "帳號",
            "会员" to "會員",
            "删除" to "刪除",
            "确认" to "確認",
            "关闭" to "關閉",
            "开启" to "開啟",
            "启用" to "啟用",
            "切换" to "切換",
            "重试" to "重試",
        )
        for ((zhHans, zhHant) in expected) {
            assertEquals("Mismatch for $zhHans", zhHant, PrismLocalization.toTraditionalChinese(zhHans))
        }
    }

    @Test
    fun commonUiSentencesConvertCleanlyWithZeroLeftoverSimplifiedChars() {
        val sampleUiStrings = listOf(
            "Top 100 趋势" to "Top 100 趨勢",
            "外观、本地曲库、音频与诊断" to "外觀、本機曲庫、音訊與診斷",
            "已启用 · 硬件背景模糊与折射" to "已啟用 · 硬體背景模糊與折射",
            "兼容样式 · 系统已减少动态效果" to "相容樣式 · 系統已減少動態效果",
            "你可以在设置的「本地曲库」导入音乐。" to "你可以在設定的「本機曲庫」匯入音樂。",
            "添加到文件夹" to "添加到資料夾",
            "导入音乐文件" to "匯入音樂檔案",
            "清除在线歌曲缓存？" to "清除線上歌曲快取？",
            "不会删除曲库和歌单。" to "不會刪除曲庫和歌單。",
            "保存日志到下载" to "儲存日誌到下載",
            "文件 → 下载 → PrismWave" to "檔案 → 下載 → PrismWave",
            "在线音源管理" to "線上音源管理",
            "已启用 5/6 个音源 · 320k 音质" to "已啟用 5/6 個音源 · 320k 音質",
            "正在匹配逐字歌词…" to "正在匹配逐字歌詞…",
            "从队列移除" to "從佇列移除",
            "添加到队列" to "加入佇列",
            "添加到歌单" to "加入歌單",
            "复制分享码" to "複製分享碼",
            "网络不可用" to "網路不可用",
            "仍然可以播放曲库里的音乐。" to "仍然可以播放曲庫裡的音樂。",
            "网易云音乐账号" to "網易雲音樂帳號",
            "已关闭 · 10段EQ" to "已關閉 · 10段EQ",
            "歌词来源与显示" to "歌詞來源與顯示",
            "这里还没有可显示的歌曲。" to "這裡還沒有可顯示的歌曲。",
            "已识别预设" to "已識別預設",
            "只清除封面" to "只清除封面",
            "系统声音设置" to "系統聲音設定",
            "手机扬声器" to "手機揚聲器",
            "蓝牙音频" to "藍牙音訊",
            "节目表" to "節目表",
        )
        for ((input, expected) in sampleUiStrings) {
            assertEquals("Failed for: $input", expected, PrismLocalization.toTraditionalChinese(input))
        }

        // Verify zero leftover Simplified characters from our conversion table appear in converted UI copy.
        val simplifiedOnlyChars = PrismLocalization.simplifiedToTraditionalChars.keys
        for ((input, _) in sampleUiStrings) {
            val output = PrismLocalization.toTraditionalChinese(input)
            val leftover = output.filter { it in simplifiedOnlyChars }
            assertTrue(
                "Found untranslated Simplified chars '$leftover' in '$output' (from '$input')",
                leftover.isEmpty(),
            )
        }
    }

    @Test
    fun charTableHasNoIdentityMappingsAndTranslateRoutesThreeWays() {
        assertFalse(PrismLocalization.simplifiedToTraditionalChars.isEmpty())
        for ((simplified, traditional) in PrismLocalization.simplifiedToTraditionalChars) {
            assertTrue(
                "Identity mapping found for '$simplified'",
                simplified != traditional,
            )
        }

        assertEquals("首页", PrismLocalization.translate("首页", "Home", PrismAppLanguage.ZhHans))
        assertEquals("首頁", PrismLocalization.translate("首页", "Home", PrismAppLanguage.ZhHant))
        assertEquals("Home", PrismLocalization.translate("首页", "Home", PrismAppLanguage.En))

        assertEquals("自定义", PrismLocalization.translate("自定义", "自訂", "Custom", PrismAppLanguage.ZhHans))
        assertEquals("自訂", PrismLocalization.translate("自定义", "自訂", "Custom", PrismAppLanguage.ZhHant))
        assertEquals("Custom", PrismLocalization.translate("自定义", "自訂", "Custom", PrismAppLanguage.En))
    }

    @Test
    fun memoCacheCachesNonAsciiAndSkipsPureAsciiStrings() {
        PrismLocalization.clearCacheForTests()
        assertEquals("Top 100 Trending", PrismLocalization.toTraditionalChinese("Top 100 Trending"))
        assertEquals(0, PrismLocalization.cacheSizeForTests())

        val first = PrismLocalization.toTraditionalChinese("Top 100 趋势")
        val second = PrismLocalization.toTraditionalChinese("Top 100 趋势")
        assertEquals("Top 100 趨勢", first)
        assertEquals(first, second)
        assertEquals(1, PrismLocalization.cacheSizeForTests())
    }
}
