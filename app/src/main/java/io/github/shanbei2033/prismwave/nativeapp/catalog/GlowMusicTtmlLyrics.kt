package io.github.shanbei2033.prismwave.nativeapp.catalog

import android.content.Context
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.net.SocketTimeoutException
import java.net.URI
import java.net.URL
import java.net.URLEncoder
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicReference
import javax.net.ssl.HttpsURLConnection
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlin.math.abs
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONArray
import org.json.JSONObject

internal data class TtmlHttpReply(
    val status: Int,
    val body: String = "",
    val retryAfter: String? = null,
)

private val AllowedTtmlHosts = setOf(
    "2755337087.github.io",
    "fastly.jsdelivr.net",
    "cdn.jsdelivr.net",
    "raw.githubusercontent.com",
    "itunes.apple.com",
)

private const val IndexCacheDirName = "ttml-index-v1"
private const val IndexMaxAgeMs = 7L * 24 * 60 * 60 * 1000
private const val IndexMaxBytes = 8 * 1024 * 1024
private const val TtmlMaxBytes = 384 * 1024
private const val DefaultHostCooldownMs = 180_000L

private val ttmlPool = Executors.newFixedThreadPool(6) { job ->
    Thread(job, "prismflow-ttml-hub").apply { isDaemon = true }
}
private val ttmlCloser = Executors.newSingleThreadExecutor { job ->
    Thread(job, "prismflow-ttml-close").apply { isDaemon = true }
}
private val ttmlIndexScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

// Lazy Android ICU Transliterator with pure-Kotlin fallback so local JVM unit tests work without NoClassDefFoundError.
private val icuTraditionalToSimplified: Any? by lazy {
    try {
        android.icu.text.Transliterator.getInstance("Traditional-Simplified")
    } catch (_: Throwable) {
        null
    }
}

private val fallbackTradToSimp: Map<Char, Char> = mapOf(
    '愛' to '爱', '夢' to '梦', '風' to '风', '雲' to '云', '聽' to '听', '說' to '说', '誰' to '谁',
    '飛' to '飞', '無' to '无', '樂' to '乐', '聲' to '声', '時' to '时', '間' to '间', '記' to '记',
    '憶' to '忆', '遺' to '遗', '開' to '开', '結' to '结', '離' to '离', '溫' to '温', '獨' to '独',
    '倫' to '伦', '鄧' to '邓', '陳' to '陈', '傑' to '杰', '張' to '张', '學' to '学', '孫' to '孙',
    '蘇' to '苏', '綠' to '绿', '靜' to '静', '劉' to '刘', '華' to '华', '國' to '国', '臺' to '台',
    '語' to '语', '點' to '点', '畫' to '画', '燈' to '灯', '藍' to '蓝', '紅' to '红', '黃' to '黄',
    '長' to '长', '門' to '门', '關' to '关', '問' to '问', '題' to '题', '難' to '难', '過' to '过',
    '錯' to '错', '對' to '对', '會' to '会', '來' to '来', '這' to '这', '個' to '个', '們' to '们',
    '為' to '为', '與' to '与', '讓' to '让', '給' to '给', '從' to '从', '進' to '进', '還' to '还',
    '邊' to '边', '遠' to '远', '連' to '连', '運' to '运', '動' to '动', '經' to '经', '總' to '总',
    '線' to '线', '萬' to '万', '葉' to '叶', '變' to '变', '戀' to '恋', '歲' to '岁', '當' to '当',
    '電' to '电', '靈' to '灵', '響' to '响', '頭' to '头', '願' to '愿', '飄' to '飘', '馬' to '马',
    '驚' to '惊', '體' to '体', '魚' to '鱼', '鳥' to '鸟', '龍' to '龙', '實' to '实', '寫' to '写',
    '寶' to '宝', '將' to '将', '尋' to '寻', '淚' to '泪', '滿' to '满', '熱' to '热', '現' to '现',
    '發' to '发', '盡' to '尽', '確' to '确', '禮' to '礼', '種' to '种', '節' to '节', '簡' to '简',
    '純' to '纯', '紙' to '纸', '細' to '细', '絕' to '绝', '緣' to '缘', '轉' to '转', '輕' to '轻',
    '雙' to '双', '雜' to '杂', '舊' to '旧', '書' to '书', '機' to '机', '極' to '极', '樣' to '样',
    '樹' to '树', '橋' to '桥', '歡' to '欢', '歸' to '归', '氣' to '气', '決' to '决', '沒' to '没',
    '漢' to '汉', '遊' to '游', '準' to '准', '滅' to '灭', '潔' to '洁', '濤' to '涛', '燒' to '烧',
    '環' to '环', '產' to '产', '異' to '异', '盤' to '盘', '眾' to '众', '碼' to '码', '稱' to '称',
    '穩' to '稳', '窮' to '穷', '競' to '竞', '筆' to '笔', '範' to '范', '築' to '筑', '簽' to '签',
    '籃' to '篮', '納' to '纳', '紛' to '纷', '級' to '级', '緊' to '紧', '織' to '织', '繞' to '绕',
    '繪' to '绘', '繼' to '继', '羅' to '罗', '聯' to '联', '聰' to '聪', '職' to '职', '勝' to '胜',
    '脈' to '脉', '腳' to '脚', '脫' to '脱', '臉' to '脸', '臨' to '临', '興' to '兴', '舉' to '举',
    '榮' to '荣', '藥' to '药', '藝' to '艺', '蘭' to '兰', '處' to '处', '虛' to '虚', '號' to '号',
    '虧' to '亏', '蟲' to '虫', '衛' to '卫', '衝' to '冲', '補' to '补', '裝' to '装', '裡' to '里',
    '製' to '制', '複' to '复', '襲' to '袭', '見' to '见', '規' to '规', '視' to '视', '親' to '亲',
    '覺' to '觉', '覽' to '览', '觀' to '观', '觸' to '触', '計' to '计', '訊' to '讯', '討' to '讨',
    '訓' to '训', '託' to '托', '設' to '设', '許' to '许', '訴' to '诉', '詞' to '词', '試' to '试',
    '詩' to '诗', '誠' to '诚', '話' to '话', '該' to '该', '詳' to '详', '認' to '认', '誕' to '诞',
    '誘' to '诱', '誤' to '误', '課' to '课', '調' to '调', '談' to '谈', '請' to '请', '論' to '论',
    '謎' to '谜', '講' to '讲', '謝' to '谢', '證' to '证', '識' to '识', '譜' to '谱', '譯' to '译',
    '議' to '议', '護' to '护', '譽' to '誉', '讀' to '读', '讚' to '赞', '豐' to '丰', '貝' to '贝',
    '負' to '负', '財' to '财', '責' to '责', '賢' to '贤', '賣' to '卖', '質' to '质', '賞' to '赏',
    '賴' to '赖', '賺' to '赚', '賽' to '赛', '贈' to '赠', '贊' to '赞', '贏' to '赢', '趕' to '赶',
    '趙' to '赵', '跡' to '迹', '蹤' to '踪', '躍' to '跃', '輪' to '轮', '軟' to '软', '較' to '较',
    '載' to '载', '輝' to '辉', '輩' to '辈', '輸' to '输', '辭' to '辞', '辯' to '辩', '農' to '农',
    '週' to '周', '達' to '达', '違' to '违', '遙' to '遥', '適' to '适', '遲' to '迟', '遷' to '迁',
    '選' to '选', '邁' to '迈', '邏' to '逻', '郵' to '邮', '鄉' to '乡', '鄭' to '郑', '鄰' to '邻',
    '醜' to '丑', '醫' to '医', '釋' to '释', '針' to '针', '釣' to '钓', '鈴' to '铃', '銀' to '银',
    '銅' to '铜', '銘' to '铭', '銷' to '销', '鋒' to '锋', '錄' to '录', '錢' to '钱', '錦' to '锦',
    '鍵' to '键', '鍾' to '钟', '鎮' to '镇', '鏡' to '镜', '鐘' to '钟', '鐵' to '铁', '鑑' to '鉴',
    '閃' to '闪', '閉' to '闭', '閏' to '闰', '閒' to '闲', '閣' to '阁', '閱' to '阅', '闊' to '阔',
    '陣' to '阵', '陰' to '阴', '陸' to '陆', '陽' to '阳', '隊' to '队', '階' to '阶', '際' to '际',
    '隨' to '随', '險' to '险', '隱' to '隐', '隻' to '只', '雞' to '鸡', '霧' to '雾', '韓' to '韩',
    '韻' to '韵', '頁' to '页', '頂' to '顶', '項' to '项', '順' to '顺', '須' to '须', '預' to '预',
    '領' to '领', '頻' to '频', '顆' to '颗', '額' to '额', '顏' to '颜', '類' to '类', '顧' to '顾',
    '顯' to '显', '飯' to '饭', '飲' to '饮', '飾' to '饰', '飽' to '饱', '餅' to '饼', '養' to '养',
    '館' to '馆', '駐' to '驻', '駕' to '驾', '駛' to '驶', '騎' to '骑', '騙' to '骗', '騷' to '骚',
    '驅' to '驱', '驗' to '验', '髮' to '发', '鬥' to '斗', '鬧' to '闹', '魯' to '鲁', '鮮' to '鲜',
    '鳳' to '凤', '鳴' to '鸣', '鴻' to '鸿', '鶴' to '鹤', '鷹' to '鹰', '鹽' to '盐', '麗' to '丽',
    '麥' to '麦', '黨' to '党', '齊' to '齐', '齒' to '齿', '齡' to '龄', '龜' to '龟', '壞' to '坏',
    '壓' to '压', '場' to '场', '塊' to '块', '堅' to '坚', '執' to '执', '夢' to '梦', '夠' to '够',
    '夾' to '夹', '奪' to '夺', '獎' to '奖', '奮' to '奋', '媽' to '妈', '娛' to '娱', '嬰' to '婴',
    '學' to '学', '寧' to '宁', '審' to '审', '寬' to '宽', '寵' to '宠', '專' to '专', '導' to '导',
    '層' to '层', '島' to '岛', '師' to '师', '帶' to '带', '幣' to '币', '幫' to '帮', '廣' to '广',
    '廳' to '厅', '應' to '应', '懷' to '怀', '態' to '态', '戲' to '戏', '戰' to '战', '擁' to '拥',
    '擇' to '择', '擔' to '担', '據' to '据', '換' to '换', '揮' to '挥', '損' to '损', '搖' to '摇',
    '數' to '数', '斷' to '断', '權' to '权', '條' to '条', '構' to '构', '標' to '标', '樓' to '楼',
    '殘' to '残', '潛' to '潜', '濃' to '浓', '濟' to '济', '濱' to '滨', '燦' to '灿', '監' to '监',
    '聲' to '声', '聽' to '听', '說' to '说', '誰' to '谁', '飛' to '飞', '點' to '点', '畫' to '画',
)

internal fun foldToSimplifiedChinese(value: String): String {
    if (value.isEmpty()) return value
    val transliterator = icuTraditionalToSimplified
    if (transliterator != null) {
        val converted = try {
            (transliterator as android.icu.text.Transliterator).transliterate(value)
        } catch (_: Throwable) {
            null
        }
        if (converted != null) return converted
    }
    var changed = false
    val sb = StringBuilder(value.length)
    for (ch in value) {
        val mapped = fallbackTradToSimp[ch]
        if (mapped != null) {
            sb.append(mapped)
            changed = true
        } else {
            sb.append(ch)
        }
    }
    return if (changed) sb.toString() else value
}

/**
 * Per-host 180s circuit breaker for degraded overseas/CDN hosts in Mainland China.
 * Trips strictly on transport/timeout errors — NEVER on HTTP 404 or coroutine cancellation.
 */
internal class HostCooldownGuard(
    private val cooldownMs: Long = DefaultHostCooldownMs,
    private val clockMs: () -> Long = { System.currentTimeMillis() },
) {
    private val blockedUntil = ConcurrentHashMap<String, Long>()

    fun isDegraded(host: String): Boolean {
        val key = host.lowercase(Locale.ROOT)
        val until = blockedUntil[key] ?: return false
        if (clockMs() < until) return true
        blockedUntil.remove(key, until)
        return false
    }

    fun recordTransportFailure(host: String) {
        val key = host.lowercase(Locale.ROOT)
        blockedUntil[key] = clockMs() + cooldownMs
    }

    fun recordSuccess(host: String) {
        blockedUntil.remove(host.lowercase(Locale.ROOT))
    }

    fun clear() = blockedUntil.clear()
}

internal suspend fun requestTtmlText(
    urlString: String,
    maxBytes: Int = TtmlMaxBytes,
    maxRedirects: Int = 2,
    readTimeoutMs: Int = 4_500,
    wallTimeoutMs: Long = 8_000L,
): TtmlHttpReply {
    var currentUrl = urlString
    var hops = 0
    while (true) {
        currentCoroutineContext().ensureActive()
        val parsed = runCatching { URI(currentUrl) }.getOrNull()
            ?: throw IOException("Invalid TTML URL")
        val host = parsed.host?.lowercase(Locale.ROOT)
        require(parsed.scheme == "https" && host != null && host in AllowedTtmlHosts &&
            parsed.userInfo == null && parsed.port in setOf(-1, 443)) {
            "Host not allowlisted for TTML fetch"
        }
        val (reply, redirectLocation) = requestTtmlSingleHop(currentUrl, maxBytes, readTimeoutMs, wallTimeoutMs)
        if (reply.status in setOf(301, 302, 303, 307, 308) && !redirectLocation.isNullOrBlank() && hops < maxRedirects) {
            val resolved = runCatching { parsed.resolve(redirectLocation).toString() }.getOrNull()
                ?: throw IOException("Malformed redirect")
            val nextHost = runCatching { URI(resolved).host?.lowercase(Locale.ROOT) }.getOrNull()
            if (nextHost == null || nextHost !in AllowedTtmlHosts) {
                throw IOException("Redirect host not allowlisted")
            }
            currentUrl = resolved
            hops++
            continue
        }
        return reply
    }
}

private suspend fun requestTtmlSingleHop(
    urlString: String,
    maxBytes: Int,
    readTimeoutMs: Int,
    wallTimeoutMs: Long,
): Pair<TtmlHttpReply, String?> = suspendCancellableCoroutine { continuation ->
    val active = AtomicReference<HttpsURLConnection?>()
    val task = ttmlPool.submit {
        var conn: HttpsURLConnection? = null
        try {
            if (!continuation.isActive) return@submit
            conn = URL(urlString).openConnection() as HttpsURLConnection
            active.set(conn)
            if (!continuation.isActive) return@submit
            conn.connectTimeout = 3_500
            conn.readTimeout = readTimeoutMs
            conn.instanceFollowRedirects = false
            conn.useCaches = false
            conn.setRequestProperty("User-Agent", "PrismFlow/0.2 (Android)")
            conn.setRequestProperty("Accept", "application/json, application/xml, text/xml, text/plain;q=0.9")
            val status = conn.responseCode
            val retryAfter = conn.getHeaderField("Retry-After")
            val location = conn.getHeaderField("Location")
            if (status != 200) {
                if (continuation.isActive) continuation.resume(TtmlHttpReply(status, "", retryAfter) to location)
                return@submit
            }
            if (conn.contentLength > maxBytes) throw IOException("TTML payload exceeds size limit")
            val wallNanos = wallTimeoutMs * 1_000_000L
            val body = conn.inputStream.use { input ->
                val out = ByteArrayOutputStream()
                val buf = ByteArray(16_384)
                val started = System.nanoTime()
                while (continuation.isActive) {
                    val count = input.read(buf)
                    if (count < 0) break
                    if (out.size() + count > maxBytes) throw IOException("TTML payload exceeds limit")
                    if (System.nanoTime() - started > wallNanos) throw SocketTimeoutException()
                    out.write(buf, 0, count)
                }
                if (!continuation.isActive) return@use ""
                out.toByteArray().decodeToString(throwOnInvalidSequence = false)
            }
            if (continuation.isActive) continuation.resume(TtmlHttpReply(status, body, retryAfter) to null)
        } catch (error: Exception) {
            if (continuation.isActive) continuation.resumeWithException(error)
        } finally {
            active.compareAndSet(conn, null)
            runCatching { conn?.disconnect() }
        }
    }
    continuation.invokeOnCancellation {
        task.cancel(true)
        val opened = active.getAndSet(null)
        if (opened != null) ttmlCloser.execute { runCatching { opened.disconnect() } }
    }
}

private val ttmlParenBracketRegex = Regex("""\s*[（(][^）)]*[）)]\s*""")
private val ttmlSquareBracketRegex = Regex("""\s*[【\[][^】\]]*[】\]]\s*""")
private val ttmlFeatTailRegex = Regex("""\s*(?:-|/)?\s*(?:feat\.?|ft\.?|with)\s+.+$""", RegexOption.IGNORE_CASE)
private val ttmlArtistTokenSplitRegex = Regex("""\s+(?:feat\.?|ft\.?|featuring|with|x)\s+|[、,;/\\&＆]""", RegexOption.IGNORE_CASE)
private val ttmlEditionBracketStripRegex = Regex(
    """[（(\[][^）)\]]*?(?:live|remaster|版|伴奏|纯音乐|翻唱)[^）)\]]*?[）)\]]""",
    RegexOption.IGNORE_CASE,
)
private val ttmlCjkRegex = Regex("""[\u3040-\u30ff\u3400-\u4dbf\u4e00-\u9fff\uac00-\ud7af]""")
private val ttmlLiveJaZhRegex = Regex("""现场|演唱会|音乐节|ライヴ|ライブ""")
private val ttmlInstJaZhRegex = Regex("""伴奏|纯音乐|純音楽|纯伴奏""")
private val ttmlRemixJaZhRegex = Regex("""混音|リミックス""")
private val ttmlAcousticJaZhRegex = Regex("""不插电|アコースティック""")
private val ttmlCoverZhRegex = Regex("""翻唱|翻奏""")
private val ttmlAltZhRegex = Regex("""加速|加快|降调|慢速|片段|串烧|铃声|纯享""")

private val timingShiftEditionTags = listOf(
    "live", "现场", "演唱会", "音乐节", "concert", "remix", "伴奏",
    "instrumental", "karaoke", "off vocal", "less vocal", "backing track",
    "cover", "翻唱", "acoustic", "unplugged", "demo", "radio edit",
    "extended", "tv size", "tv-size", "tv ver", "short ver", "movie ver",
    "sped up", "slowed", "加快", "慢速", "dj版", "dj ", "nightcore",
    "1.2x", "0.8x", "片段", "串烧", "铃声", "纯享",
)

internal fun ttmlCoreTitle(value: String): String {
    var out = ttmlParenBracketRegex.replace(value, " ")
    out = ttmlSquareBracketRegex.replace(out, " ")
    out = ttmlFeatTailRegex.replace(out, " ")
    return out.trim()
}

internal fun ttmlNormalizedFull(value: String): String {
    val simp = canonical(foldToSimplifiedChinese(value))
    val stripped = ttmlEditionBracketStripRegex.replace(simp, "")
    return stripped.filter { it.isLetterOrDigit() }
}

internal fun ttmlNormalizedKey(value: String): String {
    val core = ttmlCoreTitle(value).ifBlank { value }
    return ttmlNormalizedFull(core)
}

private fun isAsciiAlnumChar(ch: Char): Boolean =
    ch in '0'..'9' || ch in 'A'..'Z' || ch in 'a'..'z'

internal fun ttmlContainsEditionKeyword(haystackLower: String, kw: String): Boolean {
    if (haystackLower.isEmpty() || kw.isEmpty() || haystackLower.length < kw.length) return false
    val checkLeft = isAsciiAlnumChar(kw.first())
    val checkRight = isAsciiAlnumChar(kw.last())
    var start = 0
    while (start <= haystackLower.length - kw.length) {
        if (haystackLower.regionMatches(start, kw, 0, kw.length, ignoreCase = false)) {
            val end = start + kw.length
            val leftOk = !checkLeft || start == 0 || !isAsciiAlnumChar(haystackLower[start - 1])
            if (leftOk) {
                val rightOk = when {
                    !checkRight || end == haystackLower.length || !isAsciiAlnumChar(haystackLower[end]) -> true
                    kw == "remaster" && end + 2 <= haystackLower.length &&
                        haystackLower[end] == 'e' && haystackLower[end + 1] == 'd' ->
                        end + 2 == haystackLower.length || !isAsciiAlnumChar(haystackLower[end + 2])
                    kw.endsWith(" ver") && end + 4 <= haystackLower.length &&
                        haystackLower.regionMatches(end, "sion", 0, 4, ignoreCase = false) ->
                        end + 4 == haystackLower.length || !isAsciiAlnumChar(haystackLower[end + 4])
                    else -> false
                }
                if (rightOk) return true
            }
        }
        start++
    }
    return false
}

internal fun ttmlVersionTags(value: String): Set<String> {
    val norm = canonical(foldToSimplifiedChinese(value))
    val tags = HashSet<String>()
    if (ttmlContainsEditionKeyword(norm, "live") || ttmlContainsEditionKeyword(norm, "concert") ||
        ttmlLiveJaZhRegex.containsMatchIn(norm)
    ) tags += "live"
    if (ttmlContainsEditionKeyword(norm, "instrumental") || ttmlContainsEditionKeyword(norm, "off vocal") ||
        ttmlContainsEditionKeyword(norm, "less vocal") || ttmlContainsEditionKeyword(norm, "backing track") ||
        ttmlInstJaZhRegex.containsMatchIn(norm)
    ) tags += "instrumental"
    if (ttmlContainsEditionKeyword(norm, "remix") || ttmlRemixJaZhRegex.containsMatchIn(norm)) tags += "remix"
    if (ttmlContainsEditionKeyword(norm, "acoustic") || ttmlContainsEditionKeyword(norm, "unplugged") ||
        ttmlAcousticJaZhRegex.containsMatchIn(norm)
    ) tags += "acoustic"
    if (ttmlContainsEditionKeyword(norm, "karaoke") || norm.contains("カラオケ")) tags += "karaoke"
    if (ttmlContainsEditionKeyword(norm, "cover") || ttmlCoverZhRegex.containsMatchIn(norm)) tags += "cover"
    if (ttmlContainsEditionKeyword(norm, "tv size") || ttmlContainsEditionKeyword(norm, "tv-size") ||
        ttmlContainsEditionKeyword(norm, "tv ver") || ttmlContainsEditionKeyword(norm, "short ver") ||
        ttmlContainsEditionKeyword(norm, "movie ver") || ttmlContainsEditionKeyword(norm, "radio edit") ||
        ttmlContainsEditionKeyword(norm, "extended") || ttmlContainsEditionKeyword(norm, "demo")
    ) tags += "cut"
    if (ttmlContainsEditionKeyword(norm, "dj") || ttmlContainsEditionKeyword(norm, "dj版") ||
        ttmlContainsEditionKeyword(norm, "sped up") || ttmlContainsEditionKeyword(norm, "slowed") ||
        ttmlContainsEditionKeyword(norm, "nightcore") || ttmlContainsEditionKeyword(norm, "1.2x") ||
        ttmlContainsEditionKeyword(norm, "0.8x") || ttmlAltZhRegex.containsMatchIn(norm)
    ) tags += "alt"
    return tags
}

internal fun ttmlHasMismatchedEditionTag(trackTitle: String, trackAlbum: String, candidateMeta: String): Boolean {
    val refLow = canonical(foldToSimplifiedChinese("$trackTitle $trackAlbum"))
    val candLow = canonical(foldToSimplifiedChinese(candidateMeta))
    return timingShiftEditionTags.any { tag ->
        ttmlContainsEditionKeyword(candLow, tag) && !ttmlContainsEditionKeyword(refLow, tag)
    }
}

private fun ttmlEditDistance(a: String, b: String): Int {
    if (a.isEmpty()) return b.length
    if (b.isEmpty()) return a.length
    var prev = IntArray(b.length + 1) { it }
    for (i in a.indices) {
        val cur = IntArray(b.length + 1)
        cur[0] = i + 1
        for (j in b.indices) {
            val cost = if (a[i] == b[j]) 0 else 1
            cur[j + 1] = minOf(cur[j] + 1, prev[j + 1] + 1, prev[j] + cost)
        }
        prev = cur
    }
    return prev[b.length]
}

internal fun ttmlTextSimilarity(first: String, second: String): Double {
    if (first.isBlank() || second.isBlank()) return 0.0
    val left = ttmlNormalizedFull(first)
    val right = ttmlNormalizedFull(second)
    if (left.isEmpty() || right.isEmpty()) return 0.0
    if (left == right) return 1.0
    val maxLen = maxOf(left.length, right.length).toDouble()
    if (left.contains(right) || right.contains(left)) {
        return minOf(left.length, right.length).toDouble() / maxLen
    }
    return (1.0 - ttmlEditDistance(left, right).toDouble() / maxLen).coerceAtLeast(0.0)
}

internal fun ttmlArtistsCompatible(rawWanted: String, rawFound: String): Boolean {
    val wanted = ttmlNormalizedFull(rawWanted)
    val found = ttmlNormalizedFull(rawFound)
    if (wanted.isEmpty() || found.isEmpty()) return true
    if (wanted == found || found.contains(wanted) || wanted.contains(found)) return true
    if (sameArtistEntity(foldToSimplifiedChinese(rawWanted), foldToSimplifiedChinese(rawFound))) return true
    val wTokens = ttmlArtistTokenSplitRegex.split(rawWanted).map(::ttmlNormalizedFull).filter(String::isNotEmpty)
    val fTokens = ttmlArtistTokenSplitRegex.split(rawFound).map(::ttmlNormalizedFull).filter(String::isNotEmpty)
    return wTokens.any { wt ->
        wt.length >= 2 && fTokens.any { ft -> ft == wt || ft.contains(wt) || wt.contains(ft) }
    }
}

private fun ttmlDurationBonus(expectedMs: Double, candidateMs: Double): Double {
    if (expectedMs <= 0.0 || candidateMs <= 0.0) return 0.0
    val delta = abs(expectedMs - candidateMs)
    return when {
        delta <= 3_000.0 -> 14.0
        delta <= 8_000.0 -> 8.0
        delta <= 15_000.0 -> 3.0
        delta <= 30_000.0 -> -8.0
        else -> -30.0
    }
}

internal fun scoreTtmlCatalogEntry(
    key: OnlineLyricKey,
    entryTitles: List<String>,
    entryArtists: List<String>,
    entryAlbums: List<String>,
    entryDurationSec: Double? = null,
): Double {
    val queryTitle = key.title
    val queryAlbum = key.album.orEmpty()
    val queryVersionTags = ttmlVersionTags(queryTitle)
    val bestTitle = entryTitles.firstOrNull() ?: return 0.0
    if (entryTitles.none { ttmlVersionTags(it) == queryVersionTags }) return 0.0
    val candMeta = "$bestTitle ${entryAlbums.joinToString(" ")}"
    if (ttmlHasMismatchedEditionTag(queryTitle, queryAlbum, candMeta)) return 0.0

    val qCore = ttmlCoreTitle(queryTitle).ifBlank { queryTitle }
    var bestTitleSim = 0.0
    for (et in entryTitles) {
        if (ttmlVersionTags(et) != queryVersionTags) continue
        val eCore = ttmlCoreTitle(et).ifBlank { et }
        val sim = maxOf(ttmlTextSimilarity(queryTitle, et), ttmlTextSimilarity(qCore, eCore))
        if (sim > bestTitleSim) bestTitleSim = sim
    }
    if (bestTitleSim < 0.85) return 0.0

    val artistJoined = entryArtists.joinToString(", ")
    val queryArtist = key.artist.orEmpty()
    val artistScore = if (queryArtist.isBlank()) {
        if (artistJoined.isBlank()) 20.0 else 14.0
    } else if (artistJoined.isBlank()) {
        12.0
    } else {
        if (!ttmlArtistsCompatible(queryArtist, artistJoined)) return 0.0
        val directSim = maxOf(
            ttmlTextSimilarity(queryArtist, artistJoined),
            entryArtists.maxOfOrNull { ttmlTextSimilarity(queryArtist, it) } ?: 0.0,
        )
        20.0 + directSim * 15.0
    }

    val albumScore = if (queryAlbum.isNotBlank() && entryAlbums.isNotEmpty()) {
        val albSim = entryAlbums.maxOfOrNull { ttmlTextSimilarity(queryAlbum, it) } ?: 0.0
        if (albSim >= 0.75) 12.0 else albSim * 6.0
    } else 0.0

    val durScore = if (key.durationSeconds != null && entryDurationSec != null && entryDurationSec > 0.0) {
        val delta = abs(key.durationSeconds - entryDurationSec)
        if (delta > 15.0) return 0.0
        ttmlDurationBonus(key.durationSeconds * 1000.0, entryDurationSec * 1000.0)
    } else 0.0

    return bestTitleSim * 70.0 + artistScore + albumScore + durScore
}

internal data class ItunesTrackIdentity(
    val appleMusicIds: List<String>,
    val title: String? = null,
    val artist: String? = null,
    val album: String? = null,
    val durationSeconds: Double? = null,
    val localizedTitle: String? = null,
    val localizedArtist: String? = null,
    val localizedAlbum: String? = null,
    val artworkUrl1200: String? = null,
) {
    fun localizedAltKey(original: OnlineLyricKey): OnlineLyricKey? {
        val locT = localizedTitle?.trim()?.takeIf(String::isNotEmpty) ?: return null
        val locA = localizedArtist?.trim()?.takeIf(String::isNotEmpty) ?: original.artist
        val sameTitle = ttmlNormalizedFull(locT) == ttmlNormalizedFull(original.title)
        val sameArtist = locA == null || original.artist == null ||
            ttmlNormalizedFull(locA) == ttmlNormalizedFull(original.artist)
        if (sameTitle && sameArtist) return null
        return OnlineLyricKey(
            title = locT,
            artist = locA,
            album = localizedAlbum?.takeIf(String::isNotBlank) ?: original.album,
            durationSeconds = original.durationSeconds ?: durationSeconds,
        )
    }
}

private val StorefrontLangs = mapOf(
    "hk" to "zh_hk",
    "tw" to "zh_tw",
    "us" to "en_us",
    "cn" to "zh_cn",
)

/**
 * Shared LRU iTunes Search + Cross-Storefront Localization (`hk`/`us` parallel primary, `tw`/`cn` fallback,
 * `/lookup?id=...&country=cn&lang=zh_cn` Simplified Chinese localization).
 * Supplies multi-edition `appleMusicIds`, localized queries, and 1200px HD covers across AMLL, LunaBeat, and Zennmn.
 */
internal class ItunesAppleMusicIdLookup(
    private val transport: suspend (String) -> TtmlHttpReply = {
        requestTtmlText(it, maxBytes = 512 * 1024, readTimeoutMs = 2_400, wallTimeoutMs = 4_000L)
    },
    private val cooldown: HostCooldownGuard = HostCooldownGuard(),
) {
    private val emptyMarker = ItunesTrackIdentity(emptyList())
    private val cache = object : LinkedHashMap<String, ItunesTrackIdentity>(128, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, ItunesTrackIdentity>?): Boolean = size > 128
    }
    private val inFlight = ConcurrentHashMap<String, Deferred<ItunesTrackIdentity?>>()

    fun clear() {
        synchronized(cache) { cache.clear() }
        cooldown.clear()
    }

    fun resetCooldown() {
        cooldown.clear()
    }

    suspend fun findAppleMusicId(key: OnlineLyricKey): String? =
        lookupIdentity(key)?.appleMusicIds?.firstOrNull()

    suspend fun lookupIdentity(key: OnlineLyricKey): ItunesTrackIdentity? {
        val normTitle = ttmlNormalizedFull(key.title)
        if (normTitle.isEmpty()) return null
        val normArtist = key.artist?.let(::ttmlNormalizedFull).orEmpty()
        val durBucket = ((key.durationSeconds ?: 0.0) / 2.0).toInt()
        val cacheKey = "$normTitle|$normArtist|$durBucket"

        repeat(2) {
            synchronized(cache) {
                val existing = cache[cacheKey]
                if (existing != null) return if (existing === emptyMarker) null else existing
            }
            val created = ttmlIndexScope.async(start = CoroutineStart.LAZY) {
                resolveUncached(key, cacheKey)
            }
            val active = inFlight.putIfAbsent(cacheKey, created) ?: run {
                created.invokeOnCompletion { inFlight.remove(cacheKey, created) }
                created.start()
                created
            }
            if (active !== created) {
                created.cancel()
            }
            try {
                // Return directly on normal completion (including null) so waiting providers never re-fire bursts.
                return active.await()
            } catch (_: CancellationException) {
                currentCoroutineContext().ensureActive()
                // Foreign/previous owner cancelled while we are still active; re-check cache or retry once.
            } catch (_: Exception) {
                return null
            }
        }
        return null
    }

    private data class StorefrontSearchOutcome(
        val http200: Boolean = false,
        val transportError: Boolean = false,
        val scoredIds: Map<String, Double> = emptyMap(),
        val bestScore: Double = 0.0,
        val bestTitle: String? = null,
        val bestArtist: String? = null,
        val bestAlbum: String? = null,
        val bestStorefront: String? = null,
        val bestDurationSec: Double? = null,
        val bestArtwork1200: String? = null,
    )

    private suspend fun searchStorefront(country: String, key: OnlineLyricKey): StorefrontSearchOutcome {
        val lang = StorefrontLangs[country] ?: "en_us"
        val core = ttmlCoreTitle(key.title).ifBlank { key.title }
        val term = listOfNotNull(core, key.artist?.let(::primaryArtistHint)).joinToString(" ").trim().take(120)
        if (term.isEmpty()) return StorefrontSearchOutcome()
        val encoded = URLEncoder.encode(term, "UTF-8")
        val url = "https://itunes.apple.com/search?term=$encoded&media=music&entity=song&limit=12&country=$country&lang=$lang"
        val reply = try {
            transport(url)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            return StorefrontSearchOutcome(transportError = true)
        }
        if (reply.status == 429 || reply.status >= 500) {
            return StorefrontSearchOutcome(transportError = true)
        }
        if (reply.status != 200 || reply.body.isBlank()) {
            return StorefrontSearchOutcome(http200 = reply.status == 200)
        }
        return scoreItunesSearchPayload(reply.body, key, country)
    }

    private suspend fun resolveUncached(key: OnlineLyricKey, cacheKey: String): ItunesTrackIdentity? {
        if (cooldown.isDegraded("itunes.apple.com")) return null
        val isCjk = ttmlCjkRegex.containsMatchIn(key.title) ||
            (key.artist != null && ttmlCjkRegex.containsMatchIn(key.artist))
        // Never query degraded country=cn alone: race HK + US (or US + HK), then optional TW/CN if score < 82.
        val storefronts = if (isCjk) listOf("hk", "us", "tw", "cn") else listOf("us", "hk", "cn")

        val mergedScores = LinkedHashMap<String, Double>()
        var bestScore = 0.0
        var bestOutcome: StorefrontSearchOutcome? = null
        var anyHttp200 = false
        var allTransportFailed = true

        fun merge(out: StorefrontSearchOutcome) {
            if (out.http200) anyHttp200 = true
            if (!out.transportError) allTransportFailed = false
            for ((id, score) in out.scoredIds) {
                val prev = mergedScores[id]
                if (prev == null || score > prev) mergedScores[id] = score
            }
            if (out.bestScore > bestScore) {
                bestScore = out.bestScore
                bestOutcome = out
            }
        }

        val primaryOutcomes = coroutineScope {
            storefronts.take(2).map { sf -> async { searchStorefront(sf, key) } }.map { it.await() }
        }
        primaryOutcomes.forEach(::merge)

        if (bestScore < 82.0) {
            for (extraSf in storefronts.drop(2)) {
                currentCoroutineContext().ensureActive()
                val out = searchStorefront(extraSf, key)
                merge(out)
                if (bestScore >= 82.0) break
            }
        }

        if (anyHttp200) {
            cooldown.recordSuccess("itunes.apple.com")
        } else if (allTransportFailed) {
            cooldown.recordTransportFailure("itunes.apple.com")
            return null
        }

        val orderedIds = mergedScores.entries.sortedByDescending { it.value }.map { it.key }.take(6)
        if (orderedIds.isEmpty()) {
            // Only negatively cache when at least one storefront returned HTTP 200 cleanly.
            if (anyHttp200) {
                synchronized(cache) { cache[cacheKey] = emptyMarker }
            }
            return null
        }

        var locTitle: String? = null
        var locArtist: String? = null
        var locAlbum: String? = null
        val bestTitle = bestOutcome?.bestTitle
        val bestArtist = bestOutcome?.bestArtist
        val needsLocalization = bestOutcome?.bestStorefront != "cn" &&
            (!ttmlCjkRegex.containsMatchIn(bestTitle.orEmpty()) ||
                (key.artist != null && !ttmlCjkRegex.containsMatchIn(bestArtist.orEmpty())))
        if (needsLocalization && !cooldown.isDegraded("itunes.apple.com")) {
            val localized = localizeTrackIdsToChinese(orderedIds, key)
            if (localized != null) {
                locTitle = localized.first
                locArtist = localized.second
                locAlbum = localized.third
            }
        }

        val identity = ItunesTrackIdentity(
            appleMusicIds = orderedIds,
            title = bestOutcome?.bestTitle,
            artist = bestOutcome?.bestArtist,
            album = bestOutcome?.bestAlbum,
            durationSeconds = bestOutcome?.bestDurationSec ?: key.durationSeconds,
            localizedTitle = locTitle,
            localizedArtist = locArtist,
            localizedAlbum = locAlbum,
            artworkUrl1200 = bestOutcome?.bestArtwork1200,
        )
        synchronized(cache) { cache[cacheKey] = identity }
        return identity
    }

    private suspend fun localizeTrackIdsToChinese(
        orderedIds: List<String>,
        key: OnlineLyricKey,
    ): Triple<String, String, String>? = withTimeoutOrNull(2_000L) {
        coroutineScope {
            val idParam = orderedIds.take(6).joinToString(",")
            val expectedVersions = ttmlVersionTags(key.title)
            val expectedMs = (key.durationSeconds ?: 0.0) * 1000.0
            suspend fun fetchRegion(country: String): Triple<String, String, String>? {
                val url = "https://itunes.apple.com/lookup?id=$idParam&country=$country&lang=zh_cn"
                val reply = try {
                    transport(url)
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: Exception) {
                    return null
                }
                if (reply.status != 200 || reply.body.isBlank()) return null
                val root = runCatching { JSONObject(reply.body.trimStart('\uFEFF')) }.getOrNull() ?: return null
                val rows = root.optJSONArray("results") ?: return null
                val byId = LinkedHashMap<String, JSONObject>()
                for (i in 0 until minOf(rows.length(), 12)) {
                    val row = rows.optJSONObject(i) ?: continue
                    if (row.optNonNullString("kind").let { it.isNotEmpty() && it != "song" }) continue
                    val tid = row.optIdString("trackId")
                    if (tid.isNotEmpty()) byId[tid] = row
                }
                val chosen = orderedIds.firstNotNullOfOrNull { id ->
                    val cand = byId[id] ?: return@firstNotNullOfOrNull null
                    val cMs = cand.optLong("trackTimeMillis", 0L).toDouble()
                    if (expectedMs > 10_000.0 && cMs > 10_000.0 && abs(expectedMs - cMs) > 12_000.0) return@firstNotNullOfOrNull null
                    val cName = cand.optNonNullString("trackName")
                    if (ttmlVersionTags(cName) != expectedVersions) return@firstNotNullOfOrNull null
                    cand
                } ?: return null
                val lt = foldToSimplifiedChinese(chosen.optNonNullString("trackName"))
                val la = foldToSimplifiedChinese(chosen.optNonNullString("artistName"))
                val lAlb = foldToSimplifiedChinese(chosen.optNonNullString("collectionName"))
                return if (ttmlCjkRegex.containsMatchIn(lt) || ttmlCjkRegex.containsMatchIn(la)) {
                    Triple(lt, la, lAlb)
                } else null
            }
            val cnJob = async { fetchRegion("cn") }
            val hkJob = async { fetchRegion("hk") }
            try {
                cnJob.await()?.also { hkJob.cancel() } ?: hkJob.await()
            } finally {
                cnJob.cancel()
                hkJob.cancel()
            }
        }
    }.also {
        currentCoroutineContext().ensureActive()
    }

    private fun scoreItunesSearchPayload(
        body: String,
        key: OnlineLyricKey,
        country: String,
    ): StorefrontSearchOutcome {
        val root = runCatching { JSONObject(body.trimStart('\uFEFF')) }.getOrNull()
            ?: return StorefrontSearchOutcome(http200 = true)
        val rows = root.optJSONArray("results") ?: return StorefrontSearchOutcome(http200 = true)
        val inputVersions = ttmlVersionTags(key.title)
        val expectedMs = (key.durationSeconds ?: 0.0) * 1000.0
        val searchCore = ttmlCoreTitle(key.title).ifBlank { key.title }
        val queryArtist = key.artist.orEmpty()
        val queryAlbum = key.album.orEmpty()

        val scored = LinkedHashMap<String, Double>()
        var bestScore = 0.0
        var bestTitle: String? = null
        var bestArtist: String? = null
        var bestAlbum: String? = null
        var bestDurationSec: Double? = null
        var bestArt1200: String? = null

        for (idx in 0 until minOf(rows.length(), 20)) {
            val row = rows.optJSONObject(idx) ?: continue
            val kind = row.optNonNullString("kind")
            if (kind.isNotEmpty() && kind != "song") continue
            val trackId = row.optIdString("trackId").takeIf { it.isNotEmpty() && it.all(Char::isDigit) } ?: continue
            val trackName = row.optNonNullString("trackName")
            val artistName = row.optNonNullString("artistName")
            val collectionName = row.optNonNullString("collectionName")
            val trackTimeMs = row.optLong("trackTimeMillis", 0L).toDouble()

            if (ttmlVersionTags(trackName) != inputVersions) continue
            if (expectedMs > 10_000.0 && trackTimeMs > 10_000.0 && abs(expectedMs - trackTimeMs) > 12_000.0) continue
            if (!isCoverOrTributeNoise(key.title, queryAlbum) &&
                isCoverOrTributeNoise(trackName, collectionName, artistName)
            ) continue

            val candCore = ttmlCoreTitle(trackName).ifBlank { trackName }
            val titleSim = maxOf(
                ttmlTextSimilarity(key.title, trackName),
                ttmlTextSimilarity(searchCore, candCore),
            )
            if (titleSim < 0.65) continue

            val artistSim = if (queryArtist.isBlank()) 0.7 else ttmlTextSimilarity(queryArtist, artistName)
            if (queryArtist.isNotBlank() && artistSim < 0.45 && !ttmlArtistsCompatible(queryArtist, artistName)) continue

            val albSim = if (queryAlbum.isNotBlank() && collectionName.isNotBlank()) {
                ttmlTextSimilarity(queryAlbum, collectionName)
            } else 0.0
            val durBonus = ttmlDurationBonus(expectedMs, trackTimeMs)
            val score = titleSim * 50.0 + artistSim * 25.0 + albSim * 15.0 + durBonus + maxOf(0, 8 - idx).toDouble()
            if (score >= 58.0) {
                val prev = scored[trackId]
                if (prev == null || score > prev) scored[trackId] = score
                if (score > bestScore) {
                    bestScore = score
                    bestTitle = trackName
                    bestArtist = artistName
                    bestAlbum = collectionName
                    bestDurationSec = if (trackTimeMs > 0.0) trackTimeMs / 1000.0 else key.durationSeconds
                    bestArt1200 = row.optNonNullString("artworkUrl100")
                        .ifBlank { row.optNonNullString("artworkUrl60") }
                        .takeIf(String::isNotBlank)
                        ?.let(::upgradeHdArtworkUrl)
                }
            }
        }
        return StorefrontSearchOutcome(
            http200 = true,
            scoredIds = scored,
            bestScore = bestScore,
            bestTitle = bestTitle,
            bestArtist = bestArtist,
            bestAlbum = bestAlbum,
            bestStorefront = country,
            bestDurationSec = bestDurationSec,
            bestArtwork1200 = bestArt1200,
        )
    }

    companion object {
        val shared by lazy { ItunesAppleMusicIdLookup() }
    }
}

internal fun pickBestItunesTrackId(body: String, key: OnlineLyricKey): String? {
    val root = runCatching { JSONObject(body.trimStart('\uFEFF')) }.getOrNull() ?: return null
    val rows = root.optJSONArray("results") ?: return null
    val inputVersions = ttmlVersionTags(key.title)
    val expectedMs = (key.durationSeconds ?: 0.0) * 1000.0
    val searchCore = ttmlCoreTitle(key.title).ifBlank { key.title }
    val queryArtist = key.artist.orEmpty()
    val queryAlbum = key.album.orEmpty()
    var bestId: String? = null
    var bestScore = 0.0
    for (i in 0 until minOf(rows.length(), 20)) {
        val row = rows.optJSONObject(i) ?: continue
        val trackId = row.optIdString("trackId").takeIf { it.isNotEmpty() && it.all(Char::isDigit) } ?: continue
        val trackName = row.optNonNullString("trackName")
        val artistName = row.optNonNullString("artistName")
        val collectionName = row.optNonNullString("collectionName")
        val trackTimeMs = row.optLong("trackTimeMillis", 0L).toDouble()
        if (ttmlVersionTags(trackName) != inputVersions) continue
        if (expectedMs > 10_000.0 && trackTimeMs > 10_000.0 && abs(expectedMs - trackTimeMs) > 12_000.0) continue
        if (!isCoverOrTributeNoise(key.title, queryAlbum) &&
            isCoverOrTributeNoise(trackName, collectionName, artistName)
        ) continue
        val candCore = ttmlCoreTitle(trackName).ifBlank { trackName }
        val titleSim = maxOf(ttmlTextSimilarity(key.title, trackName), ttmlTextSimilarity(searchCore, candCore))
        if (titleSim < 0.65) continue
        val artistSim = if (queryArtist.isBlank()) 0.7 else ttmlTextSimilarity(queryArtist, artistName)
        if (queryArtist.isNotBlank() && artistSim < 0.45 && !ttmlArtistsCompatible(queryArtist, artistName)) continue
        val score = titleSim * 50.0 + artistSim * 25.0 + ttmlDurationBonus(expectedMs, trackTimeMs) + maxOf(0, 8 - i).toDouble()
        if (score >= 58.0 && score > bestScore) {
            bestScore = score
            bestId = trackId
        }
    }
    return bestId
}

internal data class TtmlHubEntry(
    val path: String,
    val titles: List<String>,
    val artists: List<String>,
    val albums: List<String> = emptyList(),
    val appleMusicIds: List<String> = emptyList(),
    val durationSeconds: Double? = null,
) {
    val title: String get() = titles.firstOrNull().orEmpty()
    val artist: String get() = artists.joinToString(", ")
}

internal class TtmlHubIndex(
    val entries: List<TtmlHubEntry>,
) {
    private val byAppleId: Map<String, TtmlHubEntry> = buildMap(entries.size) {
        for (entry in this@TtmlHubIndex.entries) {
            for (aid in entry.appleMusicIds) {
                if (aid.isNotBlank() && !containsKey(aid)) put(aid, entry)
            }
        }
    }

    private val byNormTitle: Map<String, List<Int>> = buildMap(entries.size) {
        val buckets = HashMap<String, MutableList<Int>>(this@TtmlHubIndex.entries.size)
        for ((idx, entry) in this@TtmlHubIndex.entries.withIndex()) {
            val seenKeys = HashSet<String>(4)
            for (rawTitle in entry.titles) {
                val n1 = ttmlNormalizedFull(rawTitle)
                if (n1.isNotEmpty() && seenKeys.add(n1)) {
                    buckets.getOrPut(n1) { ArrayList(2) }.add(idx)
                }
                val n2 = ttmlNormalizedKey(rawTitle)
                if (n2.isNotEmpty() && seenKeys.add(n2)) {
                    buckets.getOrPut(n2) { ArrayList(2) }.add(idx)
                }
            }
        }
        putAll(buckets)
    }

    fun findMatch(
        key: OnlineLyricKey,
        appleMusicIds: List<String> = emptyList(),
        altKeys: List<OnlineLyricKey> = emptyList(),
    ): TtmlHubEntry? {
        for (aid in appleMusicIds) {
            if (aid.isNotBlank()) byAppleId[aid]?.let { return it }
        }
        val variants = buildList {
            add(key)
            addAll(altKeys)
        }
        val candidateIndices = LinkedHashSet<Int>()
        for (q in variants) {
            val n1 = ttmlNormalizedFull(q.title)
            if (n1.isNotEmpty()) byNormTitle[n1]?.let(candidateIndices::addAll)
            val n2 = ttmlNormalizedKey(q.title)
            if (n2.isNotEmpty() && n2 != n1) byNormTitle[n2]?.let(candidateIndices::addAll)
        }
        if (candidateIndices.isEmpty()) return null
        var bestEntry: TtmlHubEntry? = null
        var bestScore = 0.0
        for (idx in candidateIndices) {
            val entry = entries[idx]
            if (!isCoverOrTributeNoise(key.title, key.album.orEmpty()) &&
                isCoverOrTributeNoise(entry.title, entry.albums.joinToString(" "), entry.artist)
            ) continue
            for (q in variants) {
                val score = scoreTtmlCatalogEntry(q, entry.titles, entry.artists, entry.albums, entry.durationSeconds)
                if (score >= 92.0 && score > bestScore) {
                    bestScore = score
                    bestEntry = entry
                }
            }
        }
        return bestEntry
    }
}

private fun extractStringArray(obj: JSONObject, vararg fields: String): List<String> {
    val out = ArrayList<String>()
    for (field in fields) {
        val raw = obj.opt(field) ?: continue
        when (raw) {
            is String -> raw.trim().takeIf(String::isNotEmpty)?.let(out::add)
            is JSONArray -> {
                for (i in 0 until minOf(raw.length(), 16)) {
                    raw.optNonNullString(i).trim().takeIf(String::isNotEmpty)?.let(out::add)
                }
            }
        }
    }
    return out.distinct()
}

private fun extractNumericIdList(raw: Any?): List<String> {
    val out = ArrayList<String>()
    fun addIfNumeric(v: Any?) {
        val text = when (v) {
            is Number -> v.toLong().takeIf { it > 0L }?.toString()
            is String -> v.trim().takeIf { it.isNotEmpty() && it.all(Char::isDigit) }
            else -> null
        }
        if (text != null) out += text
    }
    when (raw) {
        is JSONArray -> for (i in 0 until minOf(raw.length(), 16)) addIfNumeric(raw.opt(i))
        else -> addIfNumeric(raw)
    }
    return out
}

internal fun parseTtmlHubIndex(rawJson: String): TtmlHubIndex {
    val trimmed = rawJson.trimStart('\uFEFF').trim()
    val entries = ArrayList<TtmlHubEntry>()
    fun isSafeRelativeOrAllowedPath(rawPath: String): Boolean {
        if (rawPath.startsWith("https://", ignoreCase = true)) {
            val host = runCatching { URI(rawPath).host?.lowercase(Locale.ROOT) }.getOrNull()
            return host != null && host in AllowedTtmlHosts
        }
        val segments = rawPath.trimStart('/').split('/').filter(String::isNotEmpty)
        return segments.isNotEmpty() && segments.none { it == "." || it == ".." || '\\' in it }
    }
    fun parseObjectEntry(obj: JSONObject, fallbackPath: String? = null) {
        if (obj.has("enabled") && !obj.optBoolean("enabled", true)) return
        val path = listOf("path", "file", "ttml", "url", "rawPath", "lyricPath")
            .firstNotNullOfOrNull { field -> obj.optNonNullString(field).takeIf(String::isNotBlank) }
            ?: fallbackPath
            ?: return
        if (!isSafeRelativeOrAllowedPath(path)) return

        val stem = path.substringAfterLast('/').removeSuffix(".ttml")
        val titles = extractStringArray(obj, "title", "titles", "name", "musicName", "trackName", "songName")
            .ifEmpty { listOf(stem.substringAfter(" - ")).filter(String::isNotBlank) }
        val artists = extractStringArray(obj, "artist", "artists", "artistName", "singer")
            .ifEmpty {
                val inferred = stem.substringBefore(" - ", "")
                if (inferred.isNotBlank()) listOf(inferred) else emptyList()
            }
        val albums = extractStringArray(obj, "album", "albums", "albumName")

        val appleIds = LinkedHashSet<String>()
        for (field in listOf("appleMusicId", "apple_music_id", "appleId", "amId", "alternateIds", "id")) {
            appleIds.addAll(extractNumericIdList(obj.opt(field)))
        }
        // LunaBeat nested sourceIds.appleMusicId array
        obj.optJSONObject("sourceIds")?.let { sourceIds ->
            appleIds.addAll(extractNumericIdList(sourceIds.opt("appleMusicId")))
            appleIds.addAll(extractNumericIdList(sourceIds.opt("appleMusicIds")))
        }

        val durationSec = obj.optDouble("duration", Double.NaN).takeIf { it.isFinite() && it > 0.0 }
            ?.let { if (it > 3600.0) it / 1000.0 else it }
            ?: obj.optLong("durationMs", 0L).takeIf { it > 0L }?.div(1000.0)

        entries += TtmlHubEntry(
            path = path.trimStart('/'),
            titles = titles,
            artists = artists,
            albums = albums,
            appleMusicIds = appleIds.toList(),
            durationSeconds = durationSec,
        )
    }
    fun parseStringEntry(item: String) {
        if (!item.endsWith(".ttml", ignoreCase = true) || !isSafeRelativeOrAllowedPath(item)) return
        val stem = item.substringAfterLast('/').removeSuffix(".ttml")
        val parts = stem.split(" - ", limit = 2)
        val artist = if (parts.size == 2) listOf(parts[0]) else emptyList()
        val title = if (parts.size == 2) listOf(parts[1]) else listOf(stem)
        val appleIds = stem.takeIf { it.all(Char::isDigit) }?.let(::listOf).orEmpty()
        entries += TtmlHubEntry(item.trimStart('/'), title, artist, appleMusicIds = appleIds)
    }
    if (trimmed.startsWith('[')) {
        val arr = runCatching { JSONArray(trimmed) }.getOrNull() ?: return TtmlHubIndex(emptyList())
        for (i in 0 until arr.length()) {
            when (val item = arr.opt(i)) {
                is JSONObject -> parseObjectEntry(item)
                is String -> parseStringEntry(item)
            }
        }
    } else if (trimmed.startsWith('{')) {
        val root = runCatching { JSONObject(trimmed) }.getOrNull() ?: return TtmlHubIndex(emptyList())
        // Check Zennmn live "entries" and LunaBeat live "songs" first!
        val arrayField = listOf("entries", "songs", "items", "tracks", "lyrics", "files", "data")
            .firstNotNullOfOrNull { root.optJSONArray(it) }
        if (arrayField != null) {
            for (i in 0 until arrayField.length()) {
                when (val item = arrayField.opt(i)) {
                    is JSONObject -> parseObjectEntry(item)
                    is String -> parseStringEntry(item)
                }
            }
        } else {
            val keys = root.keys()
            while (keys.hasNext()) {
                val mapKey = keys.next()
                when (val value = root.opt(mapKey)) {
                    is JSONObject -> parseObjectEntry(value, fallbackPath = mapKey.takeIf { it.endsWith(".ttml", true) })
                    is String -> if (value.endsWith(".ttml", ignoreCase = true) && isSafeRelativeOrAllowedPath(value)) {
                        val appleIds = mapKey.takeIf { it.all(Char::isDigit) }?.let(::listOf).orEmpty()
                        val stem = value.substringAfterLast('/').removeSuffix(".ttml")
                        val parts = stem.split(" - ", limit = 2)
                        entries += TtmlHubEntry(
                            path = value.trimStart('/'),
                            titles = listOf(if (parts.size == 2) parts[1] else stem),
                            artists = if (parts.size == 2) listOf(parts[0]) else emptyList(),
                            appleMusicIds = appleIds,
                        )
                    }
                }
            }
        }
    }
    return TtmlHubIndex(entries)
}

private fun encodeRelativePathSegments(path: String): String? {
    val segments = path.trimStart('/').split('/').filter(String::isNotEmpty)
    if (segments.isEmpty() || segments.any { it == "." || it == ".." || '\\' in it }) return null
    return segments.joinToString("/") { segment ->
        URLEncoder.encode(segment, "UTF-8").replace("+", "%20")
    }
}

private suspend fun readDiskIndexCache(
    cacheDir: File?,
    fileName: String,
    clockMs: () -> Long,
    allowExpired: Boolean = false,
): String? = withContext(Dispatchers.IO) {
    val dir = cacheDir ?: return@withContext null
    val target = File(dir, fileName)
    if (!target.isFile) return@withContext null
    val length = target.length()
    if (length <= 0L || length > IndexMaxBytes) return@withContext null
    if (!allowExpired && clockMs() - target.lastModified() > IndexMaxAgeMs) return@withContext null
    runCatching { target.readText(Charsets.UTF_8) }.getOrNull()
}

private suspend fun writeDiskIndexCache(cacheDir: File?, fileName: String, body: String) =
    withContext(Dispatchers.IO) {
        val dir = cacheDir ?: return@withContext
        val bytes = body.toByteArray(Charsets.UTF_8)
        if (bytes.isEmpty() || bytes.size > IndexMaxBytes) return@withContext
        runCatching {
            if (!dir.exists()) dir.mkdirs()
            val tmp = File(dir, "$fileName.tmp.${System.nanoTime()}")
            val target = File(dir, fileName)
            tmp.writeBytes(bytes)
            if (!tmp.renameTo(target)) {
                target.writeBytes(bytes)
                tmp.delete()
            }
        }
    }

private fun ttmlResultFromXml(
    xml: String,
    key: OnlineLyricKey,
    credit: OnlineLyricCredit,
): OnlineLyricResult {
    val parsed = parseAmllTtml(xml) ?: return OnlineLyricResult.Unavailable(OnlineLyricIssue.INVALID_RESPONSE)
    val expectedMs = key.durationSeconds?.times(1000.0)?.toLong()
    if (expectedMs != null && parsed.lines.last().startMs > expectedMs + 15_000L) {
        return OnlineLyricResult.Unavailable(OnlineLyricIssue.MISMATCH)
    }
    return OnlineLyricResult.Found(parsed.lines, credit = credit)
}

/**
 * Tier-1 Word-Synced TTML: LunaBeat TTML Hub (`2755337087.github.io/ttml-hub`) with 7-day + stale disk fallback,
 * decoupled background index loader, nested `sourceIds.appleMusicId` indexing, and 180s host cooldown.
 */
internal class LunaBeatTtmlLyrics(
    private val cacheDirProvider: () -> File? = { null },
    private val transport: suspend (String, Int) -> TtmlHttpReply = { url, maxBytes ->
        val isIndex = maxBytes > TtmlMaxBytes
        requestTtmlText(
            urlString = url,
            maxBytes = maxBytes,
            readTimeoutMs = if (isIndex) 7_000 else 3_500,
            wallTimeoutMs = if (isIndex) 14_000L else 6_000L,
        )
    },
    private val appleIdLookup: ItunesAppleMusicIdLookup = ItunesAppleMusicIdLookup.shared,
    private val cooldown: HostCooldownGuard = HostCooldownGuard(),
    private val clockMs: () -> Long = { System.currentTimeMillis() },
) {
    @Volatile
    private var memoryIndex: Pair<Long, Pair<String, TtmlHubIndex>>? = null
    private val indexLoadInFlight = AtomicReference<Deferred<Pair<String, TtmlHubIndex>?>?>(null)

    fun clear() {
        memoryIndex = null
        indexLoadInFlight.getAndSet(null)?.cancel()
        cooldown.clear()
    }

    fun resetCooldown() {
        cooldown.clear()
    }

    fun cancelInFlightIndexLoad() {
        indexLoadInFlight.getAndSet(null)?.cancel()
    }

    fun prewarm() {
        ttmlIndexScope.launch { runCatching { loadIndex() } }
    }

    suspend fun get(key: OnlineLyricKey): OnlineLyricResult = withContext(Dispatchers.IO) {
        val loaded = loadIndex() ?: return@withContext OnlineLyricResult.Unavailable(
            if (cooldown.isDegraded(LUNABEAT_HOST)) OnlineLyricIssue.TIMEOUT else OnlineLyricIssue.NOT_FOUND,
        )
        val (baseUrl, index) = loaded
        val identity = appleIdLookup.lookupIdentity(key)
        val appleIds = identity?.appleMusicIds.orEmpty()
        val altKeys = listOfNotNull(identity?.localizedAltKey(key))
        val match = index.findMatch(key, appleIds, altKeys)
            ?: return@withContext OnlineLyricResult.Unavailable(OnlineLyricIssue.NOT_FOUND)
        if (cooldown.isDegraded(LUNABEAT_HOST)) {
            return@withContext OnlineLyricResult.Unavailable(OnlineLyricIssue.TIMEOUT)
        }
        val ttmlUrl = if (match.path.startsWith("https://", ignoreCase = true)) {
            val host = runCatching { URI(match.path).host?.lowercase(Locale.ROOT) }.getOrNull()
            if (host == null || host !in AllowedTtmlHosts) {
                return@withContext OnlineLyricResult.Unavailable(OnlineLyricIssue.INVALID_RESPONSE)
            }
            match.path
        } else {
            val encoded = encodeRelativePathSegments(match.path)
                ?: return@withContext OnlineLyricResult.Unavailable(OnlineLyricIssue.INVALID_RESPONSE)
            "${baseUrl.trimEnd('/')}/$encoded"
        }
        val reply = try {
            transport(ttmlUrl, TtmlMaxBytes)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: SocketTimeoutException) {
            cooldown.recordTransportFailure(LUNABEAT_HOST)
            return@withContext OnlineLyricResult.Unavailable(OnlineLyricIssue.TIMEOUT)
        } catch (_: IOException) {
            cooldown.recordTransportFailure(LUNABEAT_HOST)
            return@withContext OnlineLyricResult.Unavailable(OnlineLyricIssue.NETWORK)
        }
        when (reply.status) {
            200 -> {
                cooldown.recordSuccess(LUNABEAT_HOST)
                ttmlResultFromXml(
                    reply.body,
                    key,
                    OnlineLyricCredit(
                        sourceUrl = "https://2755337087.github.io/ttml-hub/",
                        contributor = "LunaBeat TTML Hub",
                        contributorUrl = "https://2755337087.github.io/ttml-hub/",
                        sourceName = "LunaBeat",
                    ),
                )
            }
            404 -> OnlineLyricResult.Unavailable(OnlineLyricIssue.NOT_FOUND)
            429 -> OnlineLyricResult.Unavailable(OnlineLyricIssue.THROTTLED)
            else -> OnlineLyricResult.Unavailable(OnlineLyricIssue.PROVIDER)
        }
    }

    private suspend fun loadIndex(): Pair<String, TtmlHubIndex>? {
        repeat(2) {
            val now = clockMs()
            memoryIndex?.takeIf { now - it.first < IndexMaxAgeMs }?.let { return it.second }
            val existing = indexLoadInFlight.get()
            val target = if (existing != null) {
                existing
            } else {
                // Lazy start prevents duplicate eager work before CAS; decoupled scope survives track skips.
                val created = ttmlIndexScope.async(start = CoroutineStart.LAZY) { fetchOrLoadIndex() }
                if (indexLoadInFlight.compareAndSet(null, created)) {
                    created.invokeOnCompletion { indexLoadInFlight.compareAndSet(created, null) }
                    created.start()
                    created
                } else {
                    created.cancel()
                    indexLoadInFlight.get() ?: run {
                        memoryIndex?.takeIf { clockMs() - it.first < IndexMaxAgeMs }?.let { return it.second }
                        return@repeat
                    }
                }
            }
            try {
                return target.await()
            } catch (_: CancellationException) {
                currentCoroutineContext().ensureActive()
            } catch (_: Exception) {
                return null
            }
        }
        return memoryIndex?.takeIf { clockMs() - it.first < IndexMaxAgeMs }?.second
    }

    private suspend fun fetchOrLoadIndex(): Pair<String, TtmlHubIndex>? {
        val dir = cacheDirProvider()
        readDiskIndexCache(dir, "lunabeat-songs.json", clockMs, allowExpired = false)?.let { cached ->
            val parsed = parseTtmlHubIndex(cached)
            if (parsed.entries.isNotEmpty()) {
                val pair = LUNABEAT_BASE to parsed
                memoryIndex = clockMs() to pair
                return pair
            }
        }
        suspend fun fallbackStale(): Pair<String, TtmlHubIndex>? {
            val stale = readDiskIndexCache(dir, "lunabeat-songs.json", clockMs, allowExpired = true) ?: return null
            val parsed = parseTtmlHubIndex(stale)
            if (parsed.entries.isEmpty()) return null
            val pair = LUNABEAT_BASE to parsed
            memoryIndex = clockMs() to pair
            return pair
        }
        if (cooldown.isDegraded(LUNABEAT_HOST)) return fallbackStale()
        var indexUrl = "$LUNABEAT_API_V1/songs.json"
        var contentBase = LUNABEAT_BASE
        val manifestReply = try {
            transport("$LUNABEAT_API_V1/manifest.json", 512 * 1024)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            cooldown.recordTransportFailure(LUNABEAT_HOST)
            return fallbackStale()
        }
        if (manifestReply.status == 200 && manifestReply.body.isNotBlank()) {
            cooldown.recordSuccess(LUNABEAT_HOST)
            val manifest = runCatching { JSONObject(manifestReply.body.trimStart('\uFEFF')) }.getOrNull()
            if (manifest != null) {
                val baseOverride = manifest.optNonNullString("baseUrl").ifBlank { manifest.optNonNullString("base") }
                val parsedBase = baseOverride.takeIf(String::isNotBlank)?.let { runCatching { URI(it) }.getOrNull() }
                if (parsedBase != null &&
                    parsedBase.scheme == "https" &&
                    parsedBase.host.equals(LUNABEAT_HOST, ignoreCase = true) &&
                    parsedBase.userInfo == null &&
                    parsedBase.port in setOf(-1, 443)
                ) {
                    contentBase = baseOverride.trimEnd('/')
                }
                val songsPath = manifest.optNonNullString("index")
                    .ifBlank { manifest.optNonNullString("songsUrl") }
                    .ifBlank { manifest.optNonNullString("songs") }
                if (songsPath.isNotBlank()) {
                    if (songsPath.startsWith("https://", ignoreCase = true)) {
                        val host = runCatching { URI(songsPath).host?.lowercase(Locale.ROOT) }.getOrNull()
                        if (host != null && host in AllowedTtmlHosts) indexUrl = songsPath
                    } else {
                        val cleanRel = songsPath.trimStart('/')
                        encodeRelativePathSegments(cleanRel)?.let { encoded ->
                            // Live manifest.json returns {"index":"songs.json"} relative to /api/v1/,
                            // while legacy/fixture manifests may pass "api/v1/lunabeat-songs.json".
                            indexUrl = if (cleanRel.startsWith("api/v1/", ignoreCase = true)) {
                                "$contentBase/$encoded"
                            } else {
                                "$LUNABEAT_API_V1/$encoded"
                            }
                        }
                    }
                }
            }
        }
        val indexReply = try {
            transport(indexUrl, IndexMaxBytes)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            cooldown.recordTransportFailure(LUNABEAT_HOST)
            return fallbackStale()
        }
        if (indexReply.status != 200 || indexReply.body.isBlank()) return fallbackStale()
        cooldown.recordSuccess(LUNABEAT_HOST)
        val parsed = parseTtmlHubIndex(indexReply.body)
        if (parsed.entries.isEmpty()) return fallbackStale()
        writeDiskIndexCache(dir, "lunabeat-songs.json", indexReply.body)
        val pair = contentBase to parsed
        memoryIndex = clockMs() to pair
        return pair
    }

    companion object {
        private const val LUNABEAT_HOST = "2755337087.github.io"
        private const val LUNABEAT_BASE = "https://2755337087.github.io/ttml-hub"
        private const val LUNABEAT_API_V1 = "$LUNABEAT_BASE/api/v1"
        @Volatile private var cacheDir: File? = null
        fun configureCacheDir(context: Context) {
            cacheDir = File(context.applicationContext.cacheDir, IndexCacheDirName)
        }
        val shared by lazy { LunaBeatTtmlLyrics(cacheDirProvider = { cacheDir }) }
    }
}

/**
 * Tier-1 Word-Synced TTML: Zennmn `am-lyrics` multi-mirror hub (`fastly.jsdelivr.net`,
 * `cdn.jsdelivr.net`, `raw.githubusercontent.com`) with parallel mirror racing, live `"entries"` schema,
 * 7-day + stale disk fallback, and 180s per-host cooldown.
 */
internal class ZennmnTtmlLyrics(
    private val cacheDirProvider: () -> File? = { null },
    private val transport: suspend (String, Int) -> TtmlHttpReply = { url, maxBytes ->
        val isIndex = maxBytes > TtmlMaxBytes
        requestTtmlText(
            urlString = url,
            maxBytes = maxBytes,
            readTimeoutMs = if (isIndex) 7_000 else 3_500,
            wallTimeoutMs = if (isIndex) 14_000L else 6_000L,
        )
    },
    private val appleIdLookup: ItunesAppleMusicIdLookup = ItunesAppleMusicIdLookup.shared,
    private val cooldown: HostCooldownGuard = HostCooldownGuard(),
    private val clockMs: () -> Long = { System.currentTimeMillis() },
) {
    @Volatile
    private var memoryIndex: Pair<Long, TtmlHubIndex>? = null
    private val indexLoadInFlight = AtomicReference<Deferred<TtmlHubIndex?>?>(null)

    fun clear() {
        memoryIndex = null
        indexLoadInFlight.getAndSet(null)?.cancel()
        cooldown.clear()
    }

    fun resetCooldown() {
        cooldown.clear()
    }

    fun cancelInFlightIndexLoad() {
        indexLoadInFlight.getAndSet(null)?.cancel()
    }

    fun prewarm() {
        ttmlIndexScope.launch { runCatching { loadIndex() } }
    }

    suspend fun get(key: OnlineLyricKey): OnlineLyricResult = withContext(Dispatchers.IO) {
        val index = loadIndex() ?: return@withContext OnlineLyricResult.Unavailable(OnlineLyricIssue.NOT_FOUND)
        val identity = appleIdLookup.lookupIdentity(key)
        val appleIds = identity?.appleMusicIds.orEmpty()
        val altKeys = listOfNotNull(identity?.localizedAltKey(key))
        val match = index.findMatch(key, appleIds, altKeys)
            ?: return@withContext OnlineLyricResult.Unavailable(OnlineLyricIssue.NOT_FOUND)
        val encodedPath = encodeRelativePathSegments(match.path)
            ?: return@withContext OnlineLyricResult.Unavailable(OnlineLyricIssue.INVALID_RESPONSE)
        var lastIssue: OnlineLyricIssue = OnlineLyricIssue.NOT_FOUND
        for ((host, base) in MIRRORS) {
            currentCoroutineContext().ensureActive()
            if (cooldown.isDegraded(host)) {
                lastIssue = OnlineLyricIssue.TIMEOUT
                continue
            }
            val url = "$base/$encodedPath"
            val reply = try {
                transport(url, TtmlMaxBytes)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: SocketTimeoutException) {
                cooldown.recordTransportFailure(host)
                lastIssue = OnlineLyricIssue.TIMEOUT
                continue
            } catch (_: IOException) {
                cooldown.recordTransportFailure(host)
                lastIssue = OnlineLyricIssue.NETWORK
                continue
            }
            when (reply.status) {
                200 -> {
                    cooldown.recordSuccess(host)
                    return@withContext ttmlResultFromXml(
                        reply.body,
                        key,
                        OnlineLyricCredit(
                            sourceUrl = "https://github.com/Zennmn/am-lyrics",
                            contributor = "Zennmn am-lyrics",
                            contributorUrl = "https://github.com/Zennmn/am-lyrics",
                            sourceName = "Zennmn",
                        ),
                    )
                }
                404 -> {
                    cooldown.recordSuccess(host)
                    return@withContext OnlineLyricResult.Unavailable(OnlineLyricIssue.NOT_FOUND)
                }
                429 -> lastIssue = OnlineLyricIssue.THROTTLED
                else -> lastIssue = OnlineLyricIssue.PROVIDER
            }
        }
        OnlineLyricResult.Unavailable(lastIssue)
    }

    private suspend fun loadIndex(): TtmlHubIndex? {
        repeat(2) {
            val now = clockMs()
            memoryIndex?.takeIf { now - it.first < IndexMaxAgeMs }?.let { return it.second }
            val existing = indexLoadInFlight.get()
            val target = if (existing != null) {
                existing
            } else {
                val created = ttmlIndexScope.async(start = CoroutineStart.LAZY) { fetchOrLoadIndex() }
                if (indexLoadInFlight.compareAndSet(null, created)) {
                    created.invokeOnCompletion { indexLoadInFlight.compareAndSet(created, null) }
                    created.start()
                    created
                } else {
                    created.cancel()
                    indexLoadInFlight.get() ?: run {
                        memoryIndex?.takeIf { clockMs() - it.first < IndexMaxAgeMs }?.let { return it.second }
                        return@repeat
                    }
                }
            }
            try {
                return target.await()
            } catch (_: CancellationException) {
                currentCoroutineContext().ensureActive()
            } catch (_: Exception) {
                return null
            }
        }
        return memoryIndex?.takeIf { clockMs() - it.first < IndexMaxAgeMs }?.second
    }

    private suspend fun fetchOrLoadIndex(): TtmlHubIndex? {
        val dir = cacheDirProvider()
        readDiskIndexCache(dir, "zennmn-index.json", clockMs, allowExpired = false)?.let { cached ->
            val parsed = parseTtmlHubIndex(cached)
            if (parsed.entries.isNotEmpty()) {
                memoryIndex = clockMs() to parsed
                return parsed
            }
        }
        suspend fun fallbackStale(): TtmlHubIndex? {
            val stale = readDiskIndexCache(dir, "zennmn-index.json", clockMs, allowExpired = true) ?: return null
            val parsed = parseTtmlHubIndex(stale)
            if (parsed.entries.isEmpty()) return null
            memoryIndex = clockMs() to parsed
            return parsed
        }
        val activeMirrors = MIRRORS.filterNot { (host, _) -> cooldown.isDegraded(host) }
        if (activeMirrors.isEmpty()) return fallbackStale()
        // Race all healthy Zennmn mirrors concurrently: first valid index wins and cancels remaining mirrors.
        val raced: Pair<String, TtmlHubIndex>? = coroutineScope {
            val channel = Channel<Pair<String, TtmlHubIndex>?>(activeMirrors.size)
            val jobs = activeMirrors.map { (host, base) ->
                launch {
                    val outcome = try {
                        val reply = transport("$base/index.json", IndexMaxBytes)
                        if (reply.status == 200 && reply.body.isNotBlank()) {
                            cooldown.recordSuccess(host)
                            val parsed = parseTtmlHubIndex(reply.body)
                            if (parsed.entries.isNotEmpty()) reply.body to parsed else null
                        } else null
                    } catch (cancelled: CancellationException) {
                        throw cancelled
                    } catch (_: Exception) {
                        cooldown.recordTransportFailure(host)
                        null
                    }
                    channel.trySend(outcome)
                }
            }
            try {
                repeat(activeMirrors.size) {
                    val hit = channel.receive()
                    if (hit != null) return@coroutineScope hit
                }
                null
            } finally {
                jobs.forEach { it.cancel() }
                channel.close()
            }
        }
        if (raced != null) {
            writeDiskIndexCache(dir, "zennmn-index.json", raced.first)
            memoryIndex = clockMs() to raced.second
            return raced.second
        }
        return fallbackStale()
    }

    companion object {
        private val MIRRORS = listOf(
            "fastly.jsdelivr.net" to "https://fastly.jsdelivr.net/gh/Zennmn/am-lyrics@main",
            "cdn.jsdelivr.net" to "https://cdn.jsdelivr.net/gh/Zennmn/am-lyrics@main",
            "raw.githubusercontent.com" to "https://raw.githubusercontent.com/Zennmn/am-lyrics/main",
        )
        @Volatile private var cacheDir: File? = null
        fun configureCacheDir(context: Context) {
            cacheDir = File(context.applicationContext.cacheDir, IndexCacheDirName)
        }
        val shared by lazy { ZennmnTtmlLyrics(cacheDirProvider = { cacheDir }) }
    }
}

/**
 * Tier-1 Word-Synced TTML: AMLL Static jsDelivr (`amll-dev/amll-ttml-db@main`) covering ALL 3 live HTTP-200 paths:
 * - `ncm-lyrics/{ncmId}.ttml` (0ms China NetEase fast path without waiting for iTunes)
 * - `qq-lyrics/{qqMid}.ttml` (0ms China QQ fast path without waiting for iTunes)
 * - `am-lyrics/{appleMusicId}.ttml` (top 3 scored multi-storefront Apple Music IDs)
 * HTTP 404 skips sibling CDN mirror immediately and NEVER trips the 180s host cooldown.
 */
internal class AmllStaticTtmlLyrics(
    private val transport: suspend (String, Int) -> TtmlHttpReply = { url, maxBytes ->
        requestTtmlText(url, maxBytes, readTimeoutMs = 3_500, wallTimeoutMs = 6_000L)
    },
    private val appleIdLookup: ItunesAppleMusicIdLookup = ItunesAppleMusicIdLookup.shared,
    private val cooldown: HostCooldownGuard = HostCooldownGuard(),
) {
    fun clear() = cooldown.clear()

    fun resetCooldown() = cooldown.clear()

    private suspend fun fetchSingleRelativePath(relPath: String, key: OnlineLyricKey): OnlineLyricResult {
        var lastIssue: OnlineLyricIssue = OnlineLyricIssue.NOT_FOUND
        for ((host, base) in AMLL_STATIC_MIRRORS) {
            currentCoroutineContext().ensureActive()
            if (cooldown.isDegraded(host)) {
                lastIssue = OnlineLyricIssue.TIMEOUT
                continue
            }
            val reply = try {
                transport("$base/$relPath", TtmlMaxBytes)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: SocketTimeoutException) {
                cooldown.recordTransportFailure(host)
                lastIssue = OnlineLyricIssue.TIMEOUT
                continue
            } catch (_: IOException) {
                cooldown.recordTransportFailure(host)
                lastIssue = OnlineLyricIssue.NETWORK
                continue
            }
            when (reply.status) {
                200 -> {
                    cooldown.recordSuccess(host)
                    return ttmlResultFromXml(
                        reply.body,
                        key,
                        OnlineLyricCredit(
                            sourceUrl = "https://github.com/amll-dev/amll-ttml-db",
                            contributor = "AMLL",
                            contributorUrl = "https://github.com/amll-dev/amll-ttml-db/graphs/contributors",
                            sourceName = "AMLL",
                        ),
                    )
                }
                404 -> {
                    // Never trip cooldown on 404; skip sibling jsDelivr mirror for same repo+path.
                    cooldown.recordSuccess(host)
                    return OnlineLyricResult.Unavailable(OnlineLyricIssue.NOT_FOUND)
                }
                429 -> lastIssue = OnlineLyricIssue.THROTTLED
                else -> lastIssue = OnlineLyricIssue.PROVIDER
            }
        }
        return OnlineLyricResult.Unavailable(lastIssue)
    }

    suspend fun get(key: OnlineLyricKey, ids: AmllIds = AmllIds()): OnlineLyricResult = withContext(Dispatchers.IO) {
        var lastIssue: OnlineLyricIssue = OnlineLyricIssue.NOT_FOUND
        // 1. 0ms China fast paths (ncm-lyrics & qq-lyrics) without waiting on iTunes.
        val directPaths = buildList {
            ids.ncm?.takeIf { it.matches(Regex("[1-9][0-9]{0,19}")) }?.let { add("ncm-lyrics/$it.ttml") }
            ids.qqMid?.takeIf { it.matches(Regex("[A-Za-z0-9]{14}")) }?.let { add("qq-lyrics/$it.ttml") }
            ids.appleMusicIds.filter { it.matches(Regex("[1-9][0-9]{0,19}")) }.take(3).forEach { add("am-lyrics/$it.ttml") }
        }
        for (relPath in directPaths) {
            currentCoroutineContext().ensureActive()
            val res = fetchSingleRelativePath(relPath, key)
            if (res is OnlineLyricResult.Found) return@withContext res
            val issue = (res as? OnlineLyricResult.Unavailable)?.issue
            if (issue != null && issue != OnlineLyricIssue.NOT_FOUND) lastIssue = issue
        }

        // 2. Multi-storefront iTunes Apple Music IDs (top 3 scored editions).
        val lookedUpIds = appleIdLookup.lookupIdentity(key)?.appleMusicIds.orEmpty()
            .filter { it.matches(Regex("[1-9][0-9]{0,19}")) && it !in ids.appleMusicIds }
            .take(3)
        for (aid in lookedUpIds) {
            currentCoroutineContext().ensureActive()
            val res = fetchSingleRelativePath("am-lyrics/$aid.ttml", key)
            if (res is OnlineLyricResult.Found) return@withContext res
            val issue = (res as? OnlineLyricResult.Unavailable)?.issue
            if (issue != null && issue != OnlineLyricIssue.NOT_FOUND) lastIssue = issue
        }
        OnlineLyricResult.Unavailable(lastIssue)
    }

    companion object {
        private val AMLL_STATIC_MIRRORS = listOf(
            "fastly.jsdelivr.net" to "https://fastly.jsdelivr.net/gh/amll-dev/amll-ttml-db@main",
            "cdn.jsdelivr.net" to "https://cdn.jsdelivr.net/gh/amll-dev/amll-ttml-db@main",
        )
        val shared by lazy { AmllStaticTtmlLyrics() }
    }
}
