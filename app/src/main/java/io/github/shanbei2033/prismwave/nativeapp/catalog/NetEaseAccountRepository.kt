package io.github.shanbei2033.prismwave.nativeapp.catalog

import android.content.Context
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.net.URL
import java.net.URLEncoder
import java.util.Locale
import java.util.concurrent.atomic.AtomicReference
import javax.net.ssl.HttpsURLConnection
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import org.json.JSONObject

internal enum class NetEaseQrPollStatus { WAITING, SCANNED, AUTHENTICATED, EXPIRED, FAILED }

internal data class NetEaseQrChallenge(
    val unikey: String,
    val qrUrl: String,
    val expiresAtMs: Long,
)

internal data class NetEaseAccountProfile(
    val nickname: String,
    val avatarUrl: String?,
    val isVip: Boolean,
    val vipType: Int,
    val cookies: Map<String, String>,
) {
    val cookieHeader: String
        get() = buildNetEaseCookieHeader(cookies)
}

internal data class NetEaseQrPollResult(
    val status: NetEaseQrPollStatus,
    val profile: NetEaseAccountProfile? = null,
    val message: String? = null,
)

internal data class NetEaseHttpReply(
    val statusCode: Int,
    val body: String,
    val setCookieHeaders: List<String> = emptyList(),
)

internal fun interface NetEaseHttpTransport {
    suspend fun execute(
        method: String,
        url: String,
        headers: Map<String, String>,
        formBody: String?,
    ): NetEaseHttpReply
}

/**
 * Process-wide read-only accessor so OnlinePlaybackResolver, MusicSourcesRepository,
 * and PublicSearchRepository can attach authenticated VIP cookies without coupling to Context.
 */
internal object NetEaseSessionProvider {
    private val active = AtomicReference<NetEaseAccountProfile?>(null)

    fun update(profile: NetEaseAccountProfile?) {
        active.set(profile)
    }

    fun current(): NetEaseAccountProfile? = active.get()
    fun cookieHeader(): String? = active.get()?.cookieHeader?.takeIf(String::isNotBlank)
    fun hasSession(): Boolean = !cookieHeader().isNullOrBlank()
    fun isVip(): Boolean = active.get()?.isVip == true
}

internal val NetEaseAllowedCookieNames: Set<String> = setOf(
    "MUSIC_U", "__csrf", "NMTID", "MUSIC_A_T", "MUSIC_R_T", "os", "appver",
)

private val NetEaseCookieAttributes: Set<String> = setOf(
    "path", "domain", "expires", "max-age", "secure", "httponly", "samesite", "priority", "version",
)

internal fun sanitizeCookieValue(raw: String): String =
    raw.replace("\r", "").replace("\n", "").trim()

internal fun collectNetEaseCookies(
    raw: String?,
    target: MutableMap<String, String>,
) {
    if (raw.isNullOrBlank()) return
    val sanitized = sanitizeCookieValue(raw)
    // Split multi-cookie NetEase payloads cleanly on `;;` first, then track attributes per cookie entry
    // so an expired sibling cookie (`Max-Age=0` / `1970`) never wipes a valid `MUSIC_U` in the same payload.
    val entries = sanitized.split(";;")
    for (entry in entries) {
        var currentKey: String? = null
        var currentVal: String? = null
        var expired = false
        fun flushCurrent() {
            val k = currentKey
            val v = currentVal
            if (k != null && v != null && !expired) {
                target[k] = v
            }
            currentKey = null
            currentVal = null
            expired = false
        }
        for (rawSegment in entry.split(';')) {
            val trimmedSegment = rawSegment.trim()
            if (trimmedSegment.isEmpty()) continue
            val subParts = if (!trimmedSegment.startsWith("expires=", ignoreCase = true) && ',' in trimmedSegment) {
                trimmedSegment.split(',')
            } else {
                listOf(trimmedSegment)
            }
            for (sub in subParts) {
                val part = sub.trim()
                if (part.isEmpty()) continue
                val eq = part.indexOf('=')
                if (eq <= 0) continue
                val rawKey = part.substring(0, eq).trim()
                val rawVal = part.substring(eq + 1).trim()
                val lowerKey = rawKey.lowercase(Locale.ROOT)
                if (lowerKey in NetEaseCookieAttributes) {
                    if ((lowerKey == "max-age" && rawVal == "0") ||
                        (lowerKey == "expires" && rawVal.contains("1970"))
                    ) {
                        expired = true
                    }
                    continue
                }
                // Start of a new cookie pair; flush the preceding one first.
                flushCurrent()
                if (rawVal.isEmpty() || rawVal.equals("deleted", ignoreCase = true) || rawVal.equals("null", ignoreCase = true)) {
                    continue
                }
                val canonical = NetEaseAllowedCookieNames.firstOrNull { it.equals(rawKey, ignoreCase = true) }
                if (canonical != null) {
                    currentKey = canonical
                    currentVal = rawVal
                }
            }
        }
        flushCurrent()
    }
}

internal fun parseManualNetEaseCookieInput(rawInput: String): Map<String, String> {
    val cleaned = sanitizeCookieValue(rawInput)
    if (cleaned.isEmpty()) return emptyMap()
    val parsed = LinkedHashMap<String, String>()
    collectNetEaseCookies(cleaned, parsed)
    if ("MUSIC_U" !in parsed && !cleaned.contains('=') && cleaned.length >= 24 && cleaned.none { it.isWhitespace() }) {
        // User pasted a bare MUSIC_U token directly.
        parsed["MUSIC_U"] = cleaned
    }
    return parsed
}

internal fun buildNetEaseCookieHeader(cookies: Map<String, String>): String {
    if (cookies.isEmpty()) return ""
    val ordered = LinkedHashMap<String, String>()
    for ((k, v) in cookies) {
        val key = sanitizeCookieValue(k)
        val value = sanitizeCookieValue(v)
        if (key.isNotEmpty() && value.isNotEmpty()) ordered[key] = value
    }
    if ("os" !in ordered) ordered["os"] = "pc"
    return ordered.entries.joinToString("; ") { "${it.key}=${it.value}" }
}

/**
 * NetEase Cloud Music QR (`type=3`) & Cookie VIP Account Repository.
 * Matches Windows PrismWave `OnlineAccountService.cs` lines 746-935:
 * - POST `type=3` form-urlencoded to `/api/login/qrcode/unikey` and `/api/login/qrcode/client/login`
 * - Collects `MUSIC_U` / `__csrf` from BOTH JSON `cookie` field AND all `Set-Cookie` headers
 * - Validates profile & VIP status (`account.vipType` / `profile.vipType > 0`) via `/api/nuser/account/get`
 * - Never discards a verified `803` QR login if the profile endpoint hiccups transiently.
 */
internal class NetEaseAccountRepository(
    private val storage: AccountStorage = InMemoryAccountStorage(),
    private val transport: NetEaseHttpTransport = NetEaseHttpTransport(::defaultNetEaseHttp),
    private val clockMs: () -> Long = { System.currentTimeMillis() },
    private val syncGlobalSession: Boolean = true,
) {
    constructor(context: Context) : this(
        storage = PrefsAccountStorage(context.applicationContext),
        syncGlobalSession = true,
    )

    internal interface AccountStorage {
        fun read(): NetEaseAccountProfile?
        fun write(profile: NetEaseAccountProfile?)
    }

    internal class InMemoryAccountStorage : AccountStorage {
        private var saved: NetEaseAccountProfile? = null
        override fun read(): NetEaseAccountProfile? = saved
        override fun write(profile: NetEaseAccountProfile?) { saved = profile }
    }

    private class PrefsAccountStorage(context: Context) : AccountStorage {
        private val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

        override fun read(): NetEaseAccountProfile? {
            val raw = prefs.getString(PROFILE_KEY, null) ?: return null
            return runCatching {
                val obj = JSONObject(raw)
                val cookiesObj = obj.optJSONObject("cookies") ?: return null
                val cookies = LinkedHashMap<String, String>()
                val keys = cookiesObj.keys()
                while (keys.hasNext()) {
                    val k = keys.next()
                    val v = cookiesObj.optNonNullString(k)
                    if (v.isNotEmpty()) cookies[k] = v
                }
                if (cookies["MUSIC_U"].isNullOrBlank()) return null
                val vipType = obj.optInt("vipType", 0)
                NetEaseAccountProfile(
                    nickname = obj.optNonNullString("nickname").ifBlank { "网易云用户" },
                    avatarUrl = obj.optNonNullString("avatarUrl").takeIf(String::isNotBlank),
                    isVip = obj.optBoolean("isVip", vipType > 0),
                    vipType = vipType,
                    cookies = cookies,
                )
            }.getOrNull()
        }

        override fun write(profile: NetEaseAccountProfile?) {
            if (profile == null) {
                prefs.edit().remove(PROFILE_KEY).apply()
                return
            }
            val cookiesObj = JSONObject()
            profile.cookies.forEach { (k, v) -> cookiesObj.put(k, v) }
            val json = JSONObject()
                .put("nickname", profile.nickname)
                .put("avatarUrl", profile.avatarUrl ?: JSONObject.NULL)
                .put("isVip", profile.isVip)
                .put("vipType", profile.vipType)
                .put("cookies", cookiesObj)
                .toString()
            prefs.edit().putString(PROFILE_KEY, json).apply()
        }
    }

    @Volatile
    private var cached: NetEaseAccountProfile? = storage.read().also {
        if (syncGlobalSession) NetEaseSessionProvider.update(it)
    }

    val currentProfile: NetEaseAccountProfile? get() = cached

    private fun saveProfile(profile: NetEaseAccountProfile?) {
        cached = profile
        storage.write(profile)
        if (syncGlobalSession) NetEaseSessionProvider.update(profile)
    }

    suspend fun createQrChallenge(): NetEaseQrChallenge = withContext(Dispatchers.IO) {
        val reply = transport.execute(
            method = "POST",
            url = CREATE_QR_URL,
            headers = baseHeaders(),
            formBody = "type=3",
        )
        if (reply.statusCode !in 200..299) {
            throw IOException("获取二维码失败 (HTTP ${reply.statusCode})")
        }
        val root = JSONObject(reply.body)
        val key = root.optNonNullString("unikey")
            .ifEmpty { root.optJSONObject("data")?.optNonNullString("unikey").orEmpty() }
            .trim()
        if (key.isEmpty()) {
            throw IOException("网易云未返回有效二维码密钥，请重试。")
        }
        val encoded = URLEncoder.encode(key, Charsets.UTF_8.name())
        NetEaseQrChallenge(
            unikey = key,
            qrUrl = "https://music.163.com/login?codekey=$encoded",
            expiresAtMs = clockMs() + 5 * 60_000L,
        )
    }

    suspend fun pollQrChallenge(unikey: String): NetEaseQrPollResult = withContext(Dispatchers.IO) {
        val encodedKey = URLEncoder.encode(unikey.trim(), Charsets.UTF_8.name())
        val reply = transport.execute(
            method = "POST",
            url = POLL_QR_URL,
            headers = baseHeaders(),
            formBody = "key=$encodedKey&type=3",
        )
        if (reply.statusCode !in 200..299) {
            return@withContext NetEaseQrPollResult(
                status = NetEaseQrPollStatus.FAILED,
                message = "轮询扫码状态失败 (HTTP ${reply.statusCode})",
            )
        }
        val root = runCatching { JSONObject(reply.body) }.getOrNull()
            ?: return@withContext NetEaseQrPollResult(NetEaseQrPollStatus.FAILED, message = "网易云返回数据格式异常。")
        when (val code = root.optInt("code", -1)) {
            800 -> NetEaseQrPollResult(NetEaseQrPollStatus.EXPIRED, message = "二维码已过期，请点击刷新")
            801 -> NetEaseQrPollResult(NetEaseQrPollStatus.WAITING, message = "等待网易云音乐 App 扫码")
            802 -> {
                val scannedName = root.optNonNullString("nickname")
                val msg = if (scannedName.isNotEmpty()) "已扫码 ($scannedName)，请在手机上确认登录"
                    else "已扫码，请在手机上确认登录"
                NetEaseQrPollResult(NetEaseQrPollStatus.SCANNED, message = msg)
            }
            803 -> {
                val cookies = LinkedHashMap<String, String>()
                collectNetEaseCookies(root.optNonNullString("cookie"), cookies)
                for (setCookie in reply.setCookieHeaders) {
                    collectNetEaseCookies(setCookie, cookies)
                }
                if (cookies["MUSIC_U"].isNullOrBlank()) {
                    return@withContext NetEaseQrPollResult(
                        status = NetEaseQrPollStatus.FAILED,
                        message = "登录凭证校验失败，请重试或改用 Cookie 登录。",
                    )
                }
                val fallbackNickname = extractProfileString(root, "nickname").ifBlank { "网易云用户" }
                val fallbackAvatar = normalizeAvatarUrl(extractProfileString(root, "avatarUrl"))
                // Fetch full profile & VIP status (with 1 fast 350ms retry on transient hiccup);
                // NEVER discard a verified 803 login if the profile endpoint is unavailable!
                val fetched = try {
                    fetchAccountProfile(cookies)
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: Exception) {
                    null
                } ?: run {
                    delay(350L)
                    try {
                        fetchAccountProfile(cookies)
                    } catch (cancelled: CancellationException) {
                        throw cancelled
                    } catch (_: Exception) {
                        null
                    }
                }
                val profile = fetched ?: NetEaseAccountProfile(
                    nickname = fallbackNickname,
                    avatarUrl = fallbackAvatar,
                    isVip = false,
                    vipType = 0,
                    cookies = cookies,
                )
                saveProfile(profile)
                NetEaseQrPollResult(
                    status = NetEaseQrPollStatus.AUTHENTICATED,
                    profile = profile,
                    message = "登录成功",
                )
            }
            else -> NetEaseQrPollResult(
                status = NetEaseQrPollStatus.FAILED,
                message = root.optNonNullString("message").ifBlank { "登录服务暂时不可用 (code=$code)" },
            )
        }
    }

    suspend fun loginWithCookie(rawCookie: String): NetEaseAccountProfile = withContext(Dispatchers.IO) {
        val cookies = parseManualNetEaseCookieInput(rawCookie)
        if (cookies["MUSIC_U"].isNullOrBlank()) {
            throw IllegalArgumentException("未找到有效的 MUSIC_U Cookie，请粘贴完整 Cookie 或 MUSIC_U 值。")
        }
        val profile = fetchAccountProfile(cookies)
            ?: throw IOException("Cookie 已失效或无法连接网易云，请检查后重试。")
        saveProfile(profile)
        profile
    }

    suspend fun refreshProfile(): NetEaseAccountProfile? = withContext(Dispatchers.IO) {
        val existing = cached ?: return@withContext null
        val activeCookies = LinkedHashMap(existing.cookies)
        // Attempt token refresh silently; merge any returned cookies if valid.
        try {
            val refreshReply = transport.execute(
                method = "POST",
                url = REFRESH_TOKEN_URL,
                headers = baseHeaders(buildNetEaseCookieHeader(activeCookies)),
                formBody = "",
            )
            if (refreshReply.statusCode in 200..299) {
                val refreshed = LinkedHashMap<String, String>()
                for (header in refreshReply.setCookieHeaders) {
                    collectNetEaseCookies(header, refreshed)
                }
                if (!refreshed["MUSIC_U"].isNullOrBlank()) {
                    activeCookies.putAll(refreshed)
                }
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            // Silent refresh is best-effort.
        }
        return@withContext try {
            val reply = transport.execute(
                method = "GET",
                url = ACCOUNT_INFO_URL,
                headers = baseHeaders(buildNetEaseCookieHeader(activeCookies)),
                formBody = null,
            )
            if (reply.statusCode == 401) {
                saveProfile(null)
                return@withContext null
            }
            if (reply.statusCode !in 200..299) {
                // Transient network/server issue: preserve cached VIP profile!
                return@withContext existing
            }
            val parsed = parseAccountProfile(reply.body, activeCookies)
            if (parsed != null) {
                saveProfile(parsed)
                parsed
            } else {
                // Explicit code=301/401 or code=200 with null account & null profile -> session expired.
                val root = runCatching { JSONObject(reply.body) }.getOrNull()
                val code = root?.optInt("code", -1) ?: -1
                if (code == 301 || code == 401 ||
                    (code == 200 && root?.optJSONObject("account") == null && root?.optJSONObject("profile") == null)
                ) {
                    saveProfile(null)
                    null
                } else {
                    existing
                }
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            // Offline or transient timeout: preserve cached session & VIP state!
            existing
        }
    }

    fun signOut() {
        saveProfile(null)
    }

    private suspend fun fetchAccountProfile(cookies: Map<String, String>): NetEaseAccountProfile? {
        val reply = transport.execute(
            method = "GET",
            url = ACCOUNT_INFO_URL,
            headers = baseHeaders(buildNetEaseCookieHeader(cookies)),
            formBody = null,
        )
        if (reply.statusCode !in 200..299) return null
        return parseAccountProfile(reply.body, cookies)
    }

    internal fun parseAccountProfile(body: String, cookies: Map<String, String>): NetEaseAccountProfile? {
        val root = runCatching { JSONObject(body) }.getOrNull() ?: return null
        if (root.optInt("code", -1) != 200) return null
        val account = root.optJSONObject("account")
        val profile = root.optJSONObject("profile")
        if (account == null && profile == null) return null
        val accountVip = account?.optInt("vipType", 0) ?: 0
        val profileVip = profile?.optInt("vipType", 0) ?: 0
        val vipType = maxOf(accountVip, profileVip)
        val nickname = profile?.optNonNullString("nickname")
            ?.takeIf(String::isNotBlank)
            ?: account?.optNonNullString("userName")?.takeIf(String::isNotBlank)
            ?: "网易云用户"
        val avatar = normalizeAvatarUrl(profile?.optNonNullString("avatarUrl"))
        return NetEaseAccountProfile(
            nickname = nickname,
            avatarUrl = avatar,
            isVip = vipType > 0,
            vipType = vipType,
            cookies = LinkedHashMap(cookies),
        )
    }

    private fun extractProfileString(root: JSONObject, key: String): String {
        val container = root.optJSONObject("data") ?: root
        return container.optJSONObject("profile")?.optNonNullString(key)
            ?.takeIf(String::isNotBlank)
            ?: container.optNonNullString(key)
    }

    private fun normalizeAvatarUrl(raw: String?): String? {
        val trimmed = raw?.trim().orEmpty()
        if (trimmed.isEmpty()) return null
        val https = if (trimmed.startsWith("http://", ignoreCase = true)) {
            "https://" + trimmed.substring(7)
        } else trimmed
        return https.takeIf { it.startsWith("https://", ignoreCase = true) }
    }

    private fun baseHeaders(cookieHeader: String? = null): Map<String, String> = buildMap {
        put("User-Agent", NETEASE_USER_AGENT)
        put("Referer", "https://music.163.com/")
        put("Accept", "application/json, text/plain, */*")
        if (!cookieHeader.isNullOrBlank()) put("Cookie", cookieHeader)
    }

    companion object {
        private const val PREFS_NAME = "native-netease-account-v1"
        private const val PROFILE_KEY = "profile-json-v1"
        const val CREATE_QR_URL = "https://interface.music.163.com/api/login/qrcode/unikey"
        const val POLL_QR_URL = "https://interface.music.163.com/api/login/qrcode/client/login"
        const val ACCOUNT_INFO_URL = "https://interface.music.163.com/api/nuser/account/get"
        const val REFRESH_TOKEN_URL = "https://interface.music.163.com/api/login/token/refresh"
        const val NETEASE_USER_AGENT =
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"
    }
}

internal suspend fun defaultNetEaseHttp(
    method: String,
    url: String,
    headers: Map<String, String>,
    formBody: String?,
): NetEaseHttpReply = withContext(Dispatchers.IO) {
    if (!isPublicHttpsUrl(url)) throw IOException("Non-public NetEase endpoint")
    val conn = URL(url).openConnection() as HttpsURLConnection
    try {
        conn.requestMethod = method
        conn.connectTimeout = 5_000
        conn.readTimeout = 7_000
        conn.instanceFollowRedirects = false
        conn.useCaches = false
        headers.forEach { (k, v) -> conn.setRequestProperty(k, v) }
        if (method == "POST") {
            conn.doOutput = true
            conn.setRequestProperty("Content-Type", "application/x-www-form-urlencoded; charset=UTF-8")
            val payload = (formBody ?: "").toByteArray(Charsets.UTF_8)
            conn.setFixedLengthStreamingMode(payload.size)
            conn.outputStream.use { it.write(payload) }
        }
        val status = conn.responseCode
        val setCookies = mutableListOf<String>()
        conn.headerFields?.forEach { (name, values) ->
            if (name != null && name.equals("Set-Cookie", ignoreCase = true) && values != null) {
                setCookies.addAll(values)
            }
        }
        val stream = if (status in 200..299) conn.inputStream else conn.errorStream
        val body = stream?.use { input ->
            val out = ByteArrayOutputStream()
            val buf = ByteArray(4096)
            while (true) {
                currentCoroutineContext().ensureActive()
                val n = input.read(buf)
                if (n < 0) break
                if (out.size() + n > 512 * 1024) throw IOException("NetEase response exceeded 512 KB")
                out.write(buf, 0, n)
            }
            out.toString(Charsets.UTF_8.name())
        }.orEmpty()
        NetEaseHttpReply(status, body, setCookies)
    } finally {
        conn.disconnect()
    }
}
