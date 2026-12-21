import Foundation
import SwiftUI
import XCTest
@testable import PrismFlow

final class PrismL10nTests: XCTestCase {
    private var previousSavedLanguageRaw: String?
    private var previousActiveLanguage: PrismAppLanguage = .system

    override func setUp() {
        super.setUp()
        previousSavedLanguageRaw = UserDefaults.standard.string(forKey: PrismL10n.userDefaultsKey)
        previousActiveLanguage = PrismL10n.language
        PrismL10n.clearTraditionalCache()
    }

    override func tearDown() {
        PrismL10n.setLanguage(previousActiveLanguage, persist: false)
        if let previousSavedLanguageRaw {
            UserDefaults.standard.set(previousSavedLanguageRaw, forKey: PrismL10n.userDefaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: PrismL10n.userDefaultsKey)
        }
        PrismL10n.clearTraditionalCache()
        super.tearDown()
    }

    // MARK: - PrismAppLanguage.parse & System Resolution

    func testParseCanonicalAndLegacyLanguageTags() {
        XCTAssertEqual(PrismAppLanguage.parse("system"), .system)
        XCTAssertEqual(PrismAppLanguage.parse("SYSTEM"), .system)
        XCTAssertEqual(PrismAppLanguage.parse(" auto "), .system)
        XCTAssertEqual(PrismAppLanguage.parse(""), .system)
        XCTAssertEqual(PrismAppLanguage.parse("fr-FR"), .system)
        XCTAssertEqual(PrismAppLanguage.parse("unknown"), .system)

        XCTAssertEqual(PrismAppLanguage.parse("zh-Hans"), .zhHans)
        XCTAssertEqual(PrismAppLanguage.parse("zh-Hans-CN"), .zhHans)
        XCTAssertEqual(PrismAppLanguage.parse("zh_CN"), .zhHans)
        XCTAssertEqual(PrismAppLanguage.parse("zh-SG"), .zhHans)
        XCTAssertEqual(PrismAppLanguage.parse("zh-Hans-HK"), .zhHans)
        XCTAssertEqual(PrismAppLanguage.parse("zh"), .zhHans)

        XCTAssertEqual(PrismAppLanguage.parse("zh-Hant"), .zhHant)
        XCTAssertEqual(PrismAppLanguage.parse("zh-Hant-TW"), .zhHant)
        XCTAssertEqual(PrismAppLanguage.parse("zh-Hant-US"), .zhHant)
        XCTAssertEqual(PrismAppLanguage.parse("zh-TW"), .zhHant)
        XCTAssertEqual(PrismAppLanguage.parse("zh-HK"), .zhHant)
        XCTAssertEqual(PrismAppLanguage.parse("zh-MO"), .zhHant)
        XCTAssertEqual(PrismAppLanguage.parse("zh_HK"), .zhHant)

        XCTAssertEqual(PrismAppLanguage.parse("en"), .en)
        XCTAssertEqual(PrismAppLanguage.parse("en-US"), .en)
        XCTAssertEqual(PrismAppLanguage.parse("en_GB"), .en)
    }

    func testResolveSystemLanguageDetectsTraditionalSimplifiedAndEnglish() {
        XCTAssertEqual(PrismAppLanguage.resolveSystem(preferredLanguages: ["zh-Hant-TW", "en-US"]), .zhHant)
        XCTAssertEqual(PrismAppLanguage.resolveSystem(preferredLanguages: ["zh-HK"]), .zhHant)
        XCTAssertEqual(PrismAppLanguage.resolveSystem(preferredLanguages: ["zh-TW"]), .zhHant)
        XCTAssertEqual(PrismAppLanguage.resolveSystem(preferredLanguages: ["zh-MO"]), .zhHant)
        XCTAssertEqual(PrismAppLanguage.resolveSystem(preferredLanguages: ["zh-Hant"]), .zhHant)
        XCTAssertEqual(PrismAppLanguage.resolveSystem(preferredLanguages: ["zh-Hans-CN"]), .zhHans)
        XCTAssertEqual(PrismAppLanguage.resolveSystem(preferredLanguages: ["zh-CN"]), .zhHans)
        XCTAssertEqual(PrismAppLanguage.resolveSystem(preferredLanguages: ["zh"]), .zhHans)
        XCTAssertEqual(PrismAppLanguage.resolveSystem(preferredLanguages: ["en-US"]), .en)
        XCTAssertEqual(PrismAppLanguage.resolveSystem(preferredLanguages: ["ja-JP"]), .en)
        XCTAssertEqual(PrismAppLanguage.resolveSystem(preferredLanguages: []), .en)
    }

    func testAppSettingsPreferredLanguageDefaultAndBackwardCompatibility() throws {
        // Fresh installs default to "system"
        let fresh = AppSettings()
        XCTAssertEqual(fresh.preferredLanguage, "system")
        XCTAssertEqual(fresh.appLanguage, .system)

        // Legacy JSON missing preferredLanguage defaults cleanly to "system"
        let missingKey = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(missingKey.preferredLanguage, "system")
        XCTAssertEqual(missingKey.appLanguage, .system)

        // Existing saved "zh-Hans" decodes verbatim to .zhHans
        let existingSimplified = try JSONDecoder().decode(
            AppSettings.self,
            from: Data(#"{"preferredLanguage":"zh-Hans"}"#.utf8)
        )
        XCTAssertEqual(existingSimplified.preferredLanguage, "zh-Hans")
        XCTAssertEqual(existingSimplified.appLanguage, .zhHans)

        // Traditional Chinese & English round-trip cleanly
        let encodedHant = try JSONEncoder().encode(AppSettings(preferredLanguage: PrismAppLanguage.zhHant.rawValue))
        let decodedHant = try JSONDecoder().decode(AppSettings.self, from: encodedHant)
        XCTAssertEqual(decodedHant.preferredLanguage, "zh-Hant")
        XCTAssertEqual(decodedHant.appLanguage, .zhHant)
    }

    // MARK: - PrismL10n 3-Way Translation & UserDefaults Mirror

    func testTwoArgAndThreeArgLocalizationUnderAllLanguages() {
        PrismL10n.setLanguage(.zhHans)
        XCTAssertEqual(PrismL10n.language, .zhHans)
        XCTAssertEqual(PrismL10n.resolvedLanguage, .zhHans)
        XCTAssertTrue(PrismL10n.isChinese)
        XCTAssertEqual(UserDefaults.standard.string(forKey: PrismL10n.userDefaultsKey), "zh-Hans")
        XCTAssertEqual(PrismL10n.tr("播放队列", "Up Next"), "播放队列")
        XCTAssertEqual(PrismL10n.tr("跟随系统", "跟隨系統", "System"), "跟随系统")

        PrismL10n.setLanguage(.zhHant)
        XCTAssertEqual(PrismL10n.language, .zhHant)
        XCTAssertEqual(PrismL10n.resolvedLanguage, .zhHant)
        XCTAssertTrue(PrismL10n.isChinese)
        XCTAssertEqual(UserDefaults.standard.string(forKey: PrismL10n.userDefaultsKey), "zh-Hant")
        XCTAssertEqual(PrismL10n.tr("播放队列", "Up Next"), "播放佇列")
        XCTAssertEqual(PrismL10n.tr("跟随系统", "跟隨系統", "System"), "跟隨系統")

        PrismL10n.setLanguage(.en)
        XCTAssertEqual(PrismL10n.language, .en)
        XCTAssertEqual(PrismL10n.resolvedLanguage, .en)
        XCTAssertFalse(PrismL10n.isChinese)
        XCTAssertEqual(UserDefaults.standard.string(forKey: PrismL10n.userDefaultsKey), "en")
        XCTAssertEqual(PrismL10n.tr("播放队列", "Up Next"), "Up Next")
        XCTAssertEqual(PrismL10n.tr("跟随系统", "跟隨系統", "System"), "System")
    }

    func testFeedLanguageTagMapping() {
        XCTAssertEqual(PrismAppLanguage.zhHans.feedLanguageTag, "zh-Hans")
        XCTAssertEqual(PrismAppLanguage.zhHant.feedLanguageTag, "zh-Hant")
        XCTAssertEqual(PrismAppLanguage.en.feedLanguageTag, "en-US")
    }

    func testEnvironmentValuesPrismLanguageDefaultAndMutation() {
        var env = EnvironmentValues()
        XCTAssertEqual(env.prismLanguage, .system)
        env.prismLanguage = .zhHant
        XCTAssertEqual(env.prismLanguage, .zhHant)
    }

    // MARK: - Curated Traditional Chinese Glossary & ICU Fallback

    func testCuratedTraditionalChineseGlossaryPhrases() {
        let cases: [(String, String)] = [
            ("曲库", "曲庫"),
            ("播放队列", "播放佇列"),
            ("液态玻璃", "液態玻璃"),
            ("简体中文", "簡體中文"),
            ("繁体中文", "繁體中文"),
            ("Top 100 趋势", "Top 100 趨勢"),
            ("逐字歌词", "逐字歌詞"),
            ("歌词来源与显示", "歌詞來源與顯示"),
            ("在线音源管理", "線上音源管理"),
            ("在线歌曲", "線上歌曲"),
            ("在线模式", "線上模式"),
            ("离线", "離線"),
            ("减弱动态效果", "減弱動態效果"),
            ("跟随系统", "跟隨系統"),
            ("本地曲库", "本機曲庫"),
            ("本地文件", "本機檔案"),
            ("本地歌曲", "本機歌曲"),
            ("文件夹", "資料夾"),
            ("默认", "預設"),
            ("搜索", "搜尋"),
            ("登录", "登入"),
            ("刷新", "重新整理"),
            ("保存", "儲存"),
            ("扫描", "掃描"),
            ("设置", "設定"),
            ("导入", "匯入"),
            ("导出", "匯出"),
            ("音频", "音訊"),
            ("缓存", "快取"),
            ("网络", "網路"),
            ("连接", "連線"),
            ("质量", "品質"),
            ("无损", "無損"),
            ("均衡器", "等化器"),
            ("添加到曲库", "加入曲庫"),
            ("全部播放", "全部播放"),
            ("播放选项", "播放選項"),
            ("单曲循环", "單曲循環"),
            ("列表循环", "列表循環"),
            ("随机播放", "隨機播放"),
            ("顺序播放", "順序播放"),
            ("为您推荐", "為你推薦"),
            ("为你推荐", "為你推薦"),
            ("每日专辑", "每日專輯"),
            ("流派探索", "流派探索"),
            ("频道", "頻道"),
            ("电台", "電台"),
            ("首页", "首頁"),
            ("艺人", "藝人"),
            ("歌单", "歌單"),
            ("专辑", "專輯"),
            ("歌词", "歌詞"),
            ("取消收藏", "取消收藏"),
            ("换一批", "換一批"),
            ("信息", "資訊"),
            ("诊断", "診斷"),
            ("日志", "日誌"),
            ("隐私", "隱私"),
            ("账户", "帳戶"),
            ("账号", "帳號"),
            ("会员", "會員"),
            ("重试", "重試"),
            ("清空", "清空"),
            ("删除", "刪除"),
            ("确认", "確認"),
            ("关闭", "關閉"),
            ("开启", "開啟"),
            ("启用", "啟用"),
            ("切换", "切換"),
            ("语言", "語言"),
        ]

        for (simplified, expectedTraditional) in cases {
            XCTAssertEqual(
                PrismL10n.toTraditionalChinese(simplified),
                expectedTraditional,
                "Expected '\(simplified)' -> '\(expectedTraditional)'"
            )
        }
    }

    func testCompoundSentencesDisambiguationAndICUFallback() {
        // Glossary phrases embedded in longer sentences + ICU Hans-Hant for remaining characters
        XCTAssertEqual(
            PrismL10n.toTraditionalChinese("已添加到曲库"),
            "已加入曲庫"
        )
        XCTAssertEqual(
            PrismL10n.toTraditionalChinese("清除在线歌曲缓存？"),
            "清除線上歌曲快取？"
        )
        XCTAssertEqual(
            PrismL10n.toTraditionalChinese("HITS 电台"),
            "HITS 電台"
        )
        XCTAssertEqual(
            PrismL10n.toTraditionalChinese("控制首页发现"),
            "控制首頁發現"
        )
        XCTAssertEqual(
            PrismL10n.toTraditionalChinese("复制分享码"),
            "複製分享碼"
        )
        // Regression guard: "本地文件夹" must match 5-char phrase -> "本機資料夾" (never split into "本機檔案夾")
        XCTAssertEqual(
            PrismL10n.toTraditionalChinese("尚未添加任何本地文件夹或音乐文件。"),
            "尚未添加任何本機資料夾或音樂檔案。"
        )
        XCTAssertEqual(
            PrismL10n.toTraditionalChinese("曲库里的音乐"),
            "曲庫裡的音樂"
        )
        // Pure ICU fallback on non-glossary Simplified characters
        XCTAssertEqual(
            PrismL10n.toTraditionalChinese("音乐与爱"),
            "音樂與愛"
        )
        // ASCII fast path bypasses cache and returns verbatim
        let beforeCount = PrismL10n.traditionalCacheCount
        XCTAssertEqual(PrismL10n.toTraditionalChinese("Apple Music 10-Band EQ"), "Apple Music 10-Band EQ")
        XCTAssertEqual(PrismL10n.traditionalCacheCount, beforeCount)
    }

    func testTraditionalCacheMemoizationAndThreadSafety() {
        PrismL10n.clearTraditionalCache()
        XCTAssertEqual(PrismL10n.traditionalCacheCount, 0)

        let first = PrismL10n.toTraditionalChinese("在线音源管理")
        let second = PrismL10n.toTraditionalChinese("在线音源管理")
        XCTAssertEqual(first, "線上音源管理")
        XCTAssertEqual(second, first)
        XCTAssertEqual(PrismL10n.traditionalCacheCount, 1)

        // Concurrent reads & writes under DispatchQueue.concurrentPerform must remain race-free
        PrismL10n.setLanguage(.zhHant, persist: false)
        let samples = ["播放队列", "液态玻璃", "本地曲库", "Top 100 趋势", "歌词来源与显示", "均衡器"]
        let expected = ["播放佇列", "液態玻璃", "本機曲庫", "Top 100 趨勢", "歌詞來源與顯示", "等化器"]
        let collector = LockedMismatchCollector()

        DispatchQueue.concurrentPerform(iterations: 120) { i in
            let idx = i % samples.count
            let actual = PrismL10n.tr(samples[idx], "EN")
            if actual != expected[idx] {
                collector.append("\(samples[idx]) -> \(actual) != \(expected[idx])")
            }
        }
        let mismatches = collector.snapshot()
        XCTAssertTrue(mismatches.isEmpty, "Unexpected concurrent mismatches: \(mismatches)")
    }
}

private final class LockedMismatchCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []

    func append(_ message: String) {
        lock.withLock { items.append(message) }
    }

    func snapshot() -> [String] {
        lock.withLock { items }
    }
}
