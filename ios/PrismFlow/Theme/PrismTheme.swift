import Foundation
import SwiftUI

// MARK: - Localization & Formatting

/// Strictly synchronous, Swift 6 concurrency-safe state container for `PrismL10n`.
/// Never holds its `NSLock` across `await`, I/O, or ICU string transforms.
private final class LockedL10nState: @unchecked Sendable {
    private static let maxCacheEntries = 2048

    private let lock = NSLock()
    private var selectedLanguage: PrismAppLanguage
    private var systemLanguage: PrismAppLanguage
    private var resolved: PrismAppLanguage
    private var traditionalCache: [String: String] = [:]

    init(userDefaultsKey: String) {
        let initialSystem = PrismAppLanguage.resolveSystem(preferredLanguages: Locale.preferredLanguages)
        let savedRaw = UserDefaults.standard.string(forKey: userDefaultsKey)
        let initialSelected = savedRaw.map(PrismAppLanguage.parse) ?? .system
        self.systemLanguage = initialSystem
        self.selectedLanguage = initialSelected
        self.resolved = initialSelected == .system ? initialSystem : initialSelected
    }

    var language: PrismAppLanguage {
        lock.withLock { selectedLanguage }
    }

    var resolvedLanguage: PrismAppLanguage {
        lock.withLock { resolved }
    }

    func setLanguage(_ next: PrismAppLanguage, refreshedSystem: PrismAppLanguage?) {
        lock.withLock {
            if let refreshedSystem {
                systemLanguage = refreshedSystem
            }
            selectedLanguage = next
            resolved = next == .system ? systemLanguage : next
        }
    }

    func cachedTraditional(for simplified: String) -> String? {
        lock.withLock { traditionalCache[simplified] }
    }

    func storeTraditional(_ traditional: String, for simplified: String) {
        lock.withLock {
            if traditionalCache[simplified] == nil && traditionalCache.count >= Self.maxCacheEntries {
                traditionalCache.removeAll(keepingCapacity: true)
            }
            traditionalCache[simplified] = traditional
        }
    }

    var cacheCount: Int {
        lock.withLock { traditionalCache.count }
    }

    func clearCache() {
        lock.withLock { traditionalCache.removeAll(keepingCapacity: true) }
    }
}

public enum PrismL10n {
    /// Mirrored to `UserDefaults.standard` so Frame 0 on cold start reflects the user's
    /// chosen language even before `AppSettingsStore` finishes loading.
    public static let userDefaultsKey = "prismflow.preferredLanguage"

    private static let state = LockedL10nState(userDefaultsKey: userDefaultsKey)

    private struct GlossaryEntry: Sendable {
        let simplified: String
        let traditional: String
    }

    /// Curated Hong Kong / Taiwan music-player phrase glossary, indexed by first character
    /// and sorted longest-first for deterministic O(1)-bucket longest-match replacement.
    /// Matched phrases emit verbatim so ICU `Hans-Hant` never corrupts 1-to-many characters
    /// (e.g. `電台`, `控制`, `複製`, `恢復`, `節目表`, `封面`).
    private static let glossaryByFirstChar: [Character: [GlossaryEntry]] = {
        let pairs: [(String, String)] = [
            // Multi-word & music-player domain phrases (authentic HK/TW terms)
            ("歌词来源与显示", "歌詞來源與顯示"),
            ("添加到播放队列", "加入播放佇列"),
            ("在线音源管理", "線上音源管理"),
            ("减弱动态效果", "減弱動態效果"),
            ("添加到曲库", "加入曲庫"),
            ("添加到歌单", "加入歌單"),
            ("添加到队列", "加入佇列"),
            ("播放队列", "播放佇列"),
            ("逐字歌词", "逐字歌詞"),
            ("在线歌曲", "線上歌曲"),
            ("在线模式", "線上模式"),
            ("液态玻璃", "液態玻璃"),
            ("跟随系统", "跟隨系統"),
            ("简体中文", "簡體中文"),
            ("繁体中文", "繁體中文"),
            ("本地文件夹", "本機資料夾"),
            ("本地曲库", "本機曲庫"),
            ("本地文件", "本機檔案"),
            ("本地歌曲", "本機歌曲"),
            ("本地音乐", "本機音樂"),
            ("本地歌词", "本機歌詞"),
            ("本地曲目", "本機曲目"),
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
            ("取消收藏", "取消收藏"),
            ("文件夹", "資料夾"),
            ("均衡器", "等化器"),
            ("换一批", "換一批"),
            ("网易云", "網易雲"),
            ("元数据", "中繼資料"),
            ("钥匙串", "鑰匙圈"),
            ("服务器", "伺服器"),
            ("节目表", "節目表"),
            ("自定义", "自訂"),
            ("二维码", "二維碼"),
            ("移动端", "行動端"),
            ("桌面端", "桌面端"),
            // Core UI & music nouns / verbs
            ("在线", "線上"),
            ("离线", "離線"),
            ("文件", "檔案"),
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
            ("频道", "頻道"),
            ("电台", "電台"),
            ("首页", "首頁"),
            ("艺人", "藝人"),
            ("曲库", "曲庫"),
            ("歌单", "歌單"),
            ("专辑", "專輯"),
            ("趋势", "趨勢"),
            ("歌词", "歌詞"),
            ("队列", "佇列"),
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
            // Disambiguations guarding 1-to-many Simplified -> Traditional ICU mappings
            ("系统", "系統"),
            ("复制", "複製"),
            ("控制", "控制"),
            ("限制", "限制"),
            ("恢复", "恢復"),
            ("平台", "平台"),
            ("后台", "後台"),
            ("软件", "軟體"),
            ("硬件", "硬體"),
            ("数据", "資料"),
            ("内存", "記憶體"),
            ("链接", "連結"),
            ("蓝牙", "藍牙"),
            ("粘贴", "貼上"),
            ("加载", "載入"),
            ("相册", "相簿"),
            ("菜单", "選單"),
            ("支持", "支援"),
            ("重置", "重設"),
            ("兼容", "相容"),
            ("响应", "回應"),
            ("界面", "介面"),
            ("列表", "列表"),
            ("并排", "並排"),
            ("并行", "並行"),
            ("发现", "發現"),
            ("发送", "發送"),
            ("封面", "封面"),
            ("桌面", "桌面"),
            ("里面", "裡面"),
            ("里的", "裡的"),
            ("这里", "這裡"),
            ("返回", "返回"),
            ("回填", "回填"),
        ]

        var buckets: [Character: [GlossaryEntry]] = [:]
        for (src, dst) in pairs {
            guard let first = src.first else { continue }
            buckets[first, default: []].append(GlossaryEntry(simplified: src, traditional: dst))
        }
        for key in Array(buckets.keys) {
            buckets[key]?.sort { lhs, rhs in
                if lhs.simplified.count != rhs.simplified.count {
                    return lhs.simplified.count > rhs.simplified.count
                }
                return lhs.simplified < rhs.simplified
            }
        }
        return buckets
    }()

    /// Currently configured user preference (`.system`, `.zhHans`, `.zhHant`, or `.en`).
    public static var language: PrismAppLanguage {
        state.language
    }

    /// Concrete resolved display language (always `.zhHans`, `.zhHant`, or `.en`).
    public static var resolvedLanguage: PrismAppLanguage {
        state.resolvedLanguage
    }

    /// True for both Simplified (`.zhHans`) and Traditional (`.zhHant`) Chinese.
    public static var isChinese: Bool {
        let lang = state.resolvedLanguage
        return lang == .zhHans || lang == .zhHant
    }

    /// Updates the active app language synchronously and mirrors it to `UserDefaults.standard`.
    public static func setLanguage(_ language: PrismAppLanguage) {
        setLanguage(language, persist: true)
    }

    internal static func setLanguage(_ language: PrismAppLanguage, persist: Bool) {
        let refreshedSystem: PrismAppLanguage? = language == .system
            ? PrismAppLanguage.resolveSystem(preferredLanguages: Locale.preferredLanguages)
            : nil
        state.setLanguage(language, refreshedSystem: refreshedSystem)
        if persist && UserDefaults.standard.string(forKey: userDefaultsKey) != language.rawValue {
            UserDefaults.standard.set(language.rawValue, forKey: userDefaultsKey)
        }
    }

    /// 2-argument localization helper (100% source-compatible across all 551+ call sites).
    /// Automatically derives Traditional Chinese via the memoized glossary + ICU engine for `.zhHant`.
    public static func tr(_ zhHans: String, _ en: String) -> String {
        switch state.resolvedLanguage {
        case .zhHans:
            return zhHans
        case .zhHant:
            return toTraditionalChinese(zhHans)
        case .en, .system:
            return en
        }
    }

    /// Explicit 3-way localization helper for strings with custom Traditional Chinese wording.
    public static func tr(_ zhHans: String, _ zhHant: String, _ en: String) -> String {
        switch state.resolvedLanguage {
        case .zhHans:
            return zhHans
        case .zhHant:
            return zhHant
        case .en, .system:
            return en
        }
    }

    /// High-quality Simplified -> Traditional Chinese converter with O(1) bounded memoization.
    /// Applies the curated HK/TW music-player phrase glossary first, then runs Foundation's
    /// built-in ICU `"Hans-Hant"` transform on all remaining Simplified Chinese segments.
    public static func toTraditionalChinese(_ simplified: String) -> String {
        guard !simplified.isEmpty else { return simplified }
        if simplified.utf8.allSatisfy({ $0 < 0x80 }) {
            return simplified
        }
        if let cached = state.cachedTraditional(for: simplified) {
            return cached
        }

        let converted = convertUncachedToTraditionalChinese(simplified)
        state.storeTraditional(converted, for: simplified)
        return converted
    }

    internal static var traditionalCacheCount: Int {
        state.cacheCount
    }

    internal static func clearTraditionalCache() {
        state.clearCache()
    }

    private static func convertUncachedToTraditionalChinese(_ input: String) -> String {
        var output = ""
        output.reserveCapacity(input.utf8.count)
        var pendingGap = ""
        var index = input.startIndex

        func flushPendingGap() {
            guard !pendingGap.isEmpty else { return }
            if pendingGap.utf8.allSatisfy({ $0 < 0x80 }) {
                output.append(pendingGap)
            } else {
                let transformed = pendingGap.applyingTransform(
                    StringTransform(rawValue: "Hans-Hant"),
                    reverse: false
                ) ?? pendingGap
                output.append(transformed)
            }
            pendingGap.removeAll(keepingCapacity: true)
        }

        while index < input.endIndex {
            let ch = input[index]
            if let candidates = glossaryByFirstChar[ch] {
                var matched: GlossaryEntry?
                let remaining = input[index...]
                for candidate in candidates where remaining.hasPrefix(candidate.simplified) {
                    matched = candidate
                    break
                }
                if let matched {
                    flushPendingGap()
                    output.append(matched.traditional)
                    index = input.index(index, offsetBy: matched.simplified.count, limitedBy: input.endIndex) ?? input.endIndex
                    continue
                }
            }
            pendingGap.append(ch)
            index = input.index(after: index)
        }
        flushPendingGap()
        return output
    }
}

public func prismFormatDuration(_ ms: Int64) -> String {
    let sec = max(0, ms) / 1000
    let seconds = sec % 60
    let minutes = (sec / 60) % 60
    let hours = sec / 3600
    if hours > 0 {
        return String(format: "%d:%02d:%02d", hours, minutes, seconds)
    }
    return String(format: "%d:%02d", minutes, seconds)
}

// MARK: - Color Hex Helper

public extension Color {
    init(prismHex hex: UInt32, alpha: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }
}

// MARK: - Semantic Color Palette (1:1 Parity with Android PrismNativeApp)

public struct PrismPaletteColors: Sendable {
    public let primary: Color
    public let onPrimary: Color
    public let primaryContainer: Color
    public let onPrimaryContainer: Color
    public let background: Color
    public let onBackground: Color
    public let surface: Color
    public let onSurface: Color
    public let surfaceVariant: Color
    public let onSurfaceVariant: Color
    public let outlineVariant: Color
    public let error: Color
    public let plainBarSurface: Color
    public let isDark: Bool

    public static let dark = PrismPaletteColors(
        primary: Color(prismHex: 0xB8B3FF),
        onPrimary: Color(prismHex: 0x201D45),
        primaryContainer: Color(prismHex: 0x39395E),
        onPrimaryContainer: Color(prismHex: 0xF1EFFF),
        background: Color(prismHex: 0x0E1017),
        onBackground: Color(prismHex: 0xF7F7FC),
        surface: Color(prismHex: 0x141721),
        onSurface: Color(prismHex: 0xF7F7FC),
        surfaceVariant: Color(prismHex: 0x1D202A),
        onSurfaceVariant: Color(prismHex: 0xBCBDCC),
        outlineVariant: Color(prismHex: 0x343847),
        error: Color(prismHex: 0xFFABAA),
        plainBarSurface: Color(prismHex: 0x171922),
        isDark: true
    )

    public static let light = PrismPaletteColors(
        primary: Color(prismHex: 0x575398),
        onPrimary: .white,
        primaryContainer: Color(prismHex: 0xE5E2FF),
        onPrimaryContainer: Color(prismHex: 0x27244C),
        background: Color(prismHex: 0xF8F8FE),
        onBackground: Color(prismHex: 0x1C1E29),
        surface: .white,
        onSurface: Color(prismHex: 0x1C1E29),
        surfaceVariant: Color(prismHex: 0xEAEAF5),
        onSurfaceVariant: Color(prismHex: 0x595C71),
        outlineVariant: Color(prismHex: 0xD8D9E7),
        error: Color(prismHex: 0xAC262C),
        plainBarSurface: Color(prismHex: 0xF8F8FE),
        isDark: false
    )

    public static func forScheme(_ colorScheme: ColorScheme) -> PrismPaletteColors {
        colorScheme == .dark ? .dark : .light
    }
}

// MARK: - Full Play Contrast Guard (1:1 Parity with PrismFullPlayContrast.kt)

public enum PrismFullPlayContrast {
    public static let controlScrimAlpha: Double = 0.84
    public static let lyricsScrimAlpha: Double = 0.0
    public static let queueScrimAlpha: Double = 0.0
    public static let lyricActiveAlpha: Double = 1.0
    public static let lyricMinAlpha: Double = 0.54
    public static let translationAlphaFactor: Double = 0.86

    /// Upper-bound ambient luminance emitted by PrismOrganicFieldRaster after highlight compression.
    public static func organicCompressedLuminance(_ coverLuminance: Double) -> Double {
        let safe = min(max(coverLuminance, 0.0), 1.0)
        let compression = 0.76 / (1.0 + max(0.0, safe - 0.42) * 1.7)
        return min(max(safe * compression * compression, 0.0), 1.0)
    }

    public static func whiteInkContrastRatio(
        coverLuminance: Double,
        blackScrimAlpha: Double,
        foregroundAlpha: Double = 1.0
    ) -> Double {
        let safeCover = min(max(coverLuminance, 0.0), 1.0)
        let safeScrim = min(max(blackScrimAlpha, 0.0), 1.0)
        let safeFg = min(max(foregroundAlpha, 0.0), 1.0)
        let background = safeCover * (1.0 - safeScrim)
        let foreground = background * (1.0 - safeFg) + safeFg
        return (foreground + 0.05) / (background + 0.05)
    }
}

// MARK: - Layout Metrics

public enum PrismMetrics {
    public static let dockHeight: CGFloat = 64
    public static let navigationHeight: CGFloat = 64
    public static let chromeGap: CGFloat = 8
    /// Bottom padding from physical screen edge on Face ID iPhones (clears the 13pt Home Indicator pill by 10pt while staying 11pt lower than the 34pt safe area).
    public static let chromeBottomMarginFaceID: CGFloat = 23
    /// Bottom padding from physical screen edge on non-Home-Indicator devices.
    public static let chromeBottomMarginCompact: CGFloat = 10
    public static let chromeBottomMargin: CGFloat = 8
    public static let contentBelowChrome: CGFloat = 14
    public static let horizontalPadding: CGFloat = 20
    public static let minTapTarget: CGFloat = 44

    /// Total reserved bottom inset so scrollable content clears the floating Dock and Tab Bar
    /// comfortably across both Face ID and non-Home-Indicator devices.
    public static var bottomChromeClearance: CGFloat {
        dockHeight + navigationHeight + chromeGap + chromeBottomMarginCompact + contentBelowChrome
    }
}

// MARK: - Environment Keys

private struct PrismPaletteEnvironmentKey: EnvironmentKey {
    static let defaultValue: PrismPaletteColors = .dark
}

private struct PrismLiquidGlassEnabledKey: EnvironmentKey {
    static let defaultValue: Bool = true
}

private struct PrismAnimationsEnabledKey: EnvironmentKey {
    static let defaultValue: Bool = true
}

private struct PrismLanguageEnvironmentKey: EnvironmentKey {
    static let defaultValue: PrismAppLanguage = .system
}

public extension EnvironmentValues {
    var prismColors: PrismPaletteColors {
        get { self[PrismPaletteEnvironmentKey.self] }
        set { self[PrismPaletteEnvironmentKey.self] = newValue }
    }

    var prismLiquidGlassEnabled: Bool {
        get { self[PrismLiquidGlassEnabledKey.self] }
        set { self[PrismLiquidGlassEnabledKey.self] = newValue }
    }

    var prismAnimationsEnabled: Bool {
        get { self[PrismAnimationsEnabledKey.self] }
        set { self[PrismAnimationsEnabledKey.self] = newValue }
    }

    var prismLanguage: PrismAppLanguage {
        get { self[PrismLanguageEnvironmentKey.self] }
        set { self[PrismLanguageEnvironmentKey.self] = newValue }
    }
}
