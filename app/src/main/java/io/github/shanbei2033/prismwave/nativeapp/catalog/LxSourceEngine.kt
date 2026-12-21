package io.github.shanbei2033.prismwave.nativeapp.catalog

import com.dokar.quickjs.QuickJs
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.net.InetAddress
import java.net.URI
import java.net.URL
import java.util.Locale
import javax.net.ssl.HttpsURLConnection
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.selects.select
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import org.json.JSONArray
import org.json.JSONObject

internal data class LxHttpRequest(
    val url: String,
    val method: String,
    val headers: Map<String, String>,
    val body: String?,
    val timeoutMs: Int,
)

internal data class LxHttpResponse(
    val statusCode: Int,
    val headers: Map<String, String>,
    val body: String,
)

internal fun interface LxHttpClient {
    suspend fun execute(request: LxHttpRequest): LxHttpResponse?
}

/**
 * Sandboxed LX Music (落雪音源) JS script runner powered by QuickJS.
 * Communicates strictly via JSON message queues matching desktop LxSource.cs.
 * No host reflection, filesystem, cookies, or private/loopback network access.
 */
internal object LxSourceEngine {
    private val nameHeaderRegex = Regex("""(?m)^[\t *]*@name[ \t]+([^\r\n]+)""")
    private val platforms = mapOf(
        "tx" to "qq",
        "wy" to "netease",
        "kw" to "kuwo",
        "kg" to "kugou",
        "mg" to "migu",
    )

    private val bridgeScript = """
        globalThis.window = globalThis;
        globalThis.console = { log(){}, warn(){}, error(){}, info(){}, debug(){} };
        (() => {
          const handlers = {}, callbacks = new Map(), queue = [];
          let seq = 0, sources = {}, result = null, done = false, expired = false;
          function enqueue(fn, options) {
            const id = ++seq;
            callbacks.set(id, fn);
            queue.push(Object.assign({}, options, { id }));
            return id;
          }
          function cancel(id) {
            if (callbacks.delete(id)) queue.push({ id, cancel: true });
          }
          globalThis.setTimeout = (fn, ms, ...args) =>
            enqueue(() => fn(...args), { delay: Math.max(0, Math.floor(+ms || 0)) });
          globalThis.clearTimeout = cancel;
          globalThis.lx = {
            version: '2.0.0',
            env: 'desktop',
            EVENT_NAMES: {
              request: 'request',
              inited: 'inited',
              updateAlert: 'updateAlert',
              showConfigView: 'showConfigView'
            },
            on(key, fn) { handlers[key] = fn; },
            send(key, data) {
              if (key === 'inited' && data && data.status !== false) {
                sources = data.sources || {};
              }
              return Promise.resolve();
            },
            request(url, options, cb) {
              if (typeof options === 'function') { cb = options; options = {}; }
              const o = options || {};
              const id = enqueue(
                r => { if (typeof cb === 'function') cb(r ? null : new Error('request failed'), r, r && r.body); },
                { url, method: o.method || 'GET', headers: o.headers, body: o.body, timeout: o.timeout }
              );
              return () => cancel(id);
            }
          };
          globalThis.__platforms = () => JSON.stringify(
            Object.keys(sources).filter(k => handlers.request && sources[k] && Array.isArray(sources[k].actions) && sources[k].actions.includes('musicUrl'))
          );
          globalThis.__start = (payload) => {
            const event = JSON.parse(payload);
            const q = (sources[event.source] && sources[event.source].qualitys) || [];
            if (q.length && !q.includes(event.info.type)) {
              event.info.type = q.includes('320k') ? '320k' : q[0];
            }
            Promise.resolve(handlers.request(event)).then(
              v => { result = typeof v === 'string' ? v : (v && v.url) || null; done = true; },
              err => {
                expired = /timeout|timed out|超时|超过/i.test(String((err && err.message) || err));
                done = true;
              }
            );
          };
          globalThis.__drain = () => JSON.stringify({ done, expired, result, jobs: queue.splice(0) });
          globalThis.__reply = (id, data) => {
            const fn = callbacks.get(id);
            callbacks.delete(id);
            if (fn) fn(JSON.parse(data));
          };
        })();
    """.trimIndent()

    suspend fun inspect(script: String): SourceGroup = withContext(Dispatchers.Default) {
        val text = script.trimStart('\uFEFF').trim()
        if (text.isEmpty() || text.length > 1_048_576) {
            throw IOException("Invalid LX script size")
        }
        val name = nameHeaderRegex.find(text)?.groupValues?.getOrNull(1)?.trim().orEmpty()
        if (name.isEmpty() || name.length > 64) {
            throw IOException("Missing or invalid @name header in LX script")
        }
        val quickJs = QuickJs.create(Dispatchers.Default)
        try {
            quickJs.memoryLimit = 24L * 1024 * 1024
            quickJs.maxStackSize = 512L * 1024
            quickJs.evaluationTimeoutMillis = 2_000L
            quickJs.evaluate<Any?>(bridgeScript, "lx-bridge.js")
            quickJs.evaluate<Any?>(text, "lx-source.js")
            val rawKeys = quickJs.evaluate<String>("globalThis.__platforms()", "lx-platforms.js")
            val array = JSONArray(rawKeys)
            val routes = (0 until array.length()).mapNotNull { i ->
                val key = array.optNonNullString(i)
                val provider = platforms[key] ?: return@mapNotNull null
                MusicSource(name = key, provider = provider, url = "")
            }.distinctBy { it.name }
            if (routes.isEmpty()) throw IOException("LX script exposes no supported musicUrl sources")
            SourceGroup(name = name, sources = routes, enabled = false, builtIn = false, script = text)
        } finally {
            quickJs.close()
        }
    }

    suspend fun resolve(
        script: String,
        sourceKey: String,
        track: CatalogTrack,
        trackId: String,
        quality: OnlineQualityPreference,
        http: LxHttpClient = defaultHttpClient,
    ): String? = withContext(Dispatchers.Default) {
        val quickJs = QuickJs.create(Dispatchers.Default)
        try {
            quickJs.memoryLimit = 24L * 1024 * 1024
            quickJs.maxStackSize = 512L * 1024
            quickJs.evaluationTimeoutMillis = 2_000L
            quickJs.evaluate<Any?>(bridgeScript, "lx-bridge.js")
            quickJs.evaluate<Any?>(script, "lx-source.js")

            val durationSec = track.durationMs.coerceAtLeast(0L) / 1000L
            val interval = "%02d:%02d".format(Locale.ROOT, durationSec / 60L, durationSec % 60L)
            val musicInfo = JSONObject()
                .put("id", trackId)
                .put("songmid", trackId)
                .put("hash", if (sourceKey == "kg") trackId else JSONObject.NULL)
                .put("copyrightId", trackId)
                .put("source", sourceKey)
                .put("name", track.title)
                .put("singer", track.artist)
                .put("albumName", track.album)
                .put("interval", interval)
                .put("duration", track.durationMs / 1000.0)
                .put("meta", JSONObject().put("mid", trackId).put("songId", trackId))
            val payload = JSONObject()
                .put("source", sourceKey)
                .put("action", "musicUrl")
                .put("info", JSONObject().put("type", quality.lxQualityCode).put("musicInfo", musicInfo))
            quickJs.evaluate<Any?>(
                "globalThis.__start(${JSONObject.quote(payload.toString())})",
                "lx-start.js",
            )

            coroutineScope {
                val pending = LinkedHashMap<Int, Deferred<String>>()
                var totalJobs = 0
                var totalRequests = 0
                var timedOut = false
                try {
                    while (true) {
                        currentCoroutineContext().ensureActive()
                        val rawState = quickJs.evaluate<String>("globalThis.__drain()", "lx-drain.js")
                        val state = JSONObject(rawState)
                        val done = state.optBoolean("done", false)
                        val expired = state.optBoolean("expired", false)
                        val result = state.optNonNullString("result").takeIf(String::isNotBlank)
                        if (done) {
                            if ((timedOut || expired) && result == null) {
                                throw java.net.SocketTimeoutException("LX script timed out")
                            }
                            return@coroutineScope result
                        }
                        val jobs = state.optJSONArray("jobs")
                        if (jobs != null) {
                            for (i in 0 until jobs.length()) {
                                val job = jobs.optJSONObject(i) ?: continue
                                val id = job.optInt("id", -1)
                                if (id <= 0) continue
                                if (job.optBoolean("cancel", false)) {
                                    pending.remove(id)?.cancel()
                                    continue
                                }
                                val hasDelay = job.has("delay") && !job.isNull("delay")
                                if (++totalJobs > 80 || (!hasDelay && ++totalRequests > 16) || id in pending) {
                                    return@coroutineScope null
                                }
                                val timeoutMs = job.optInt("timeout", 8_000).coerceIn(1, 8_000)
                                val deferred = async(Dispatchers.IO) {
                                    if (hasDelay) {
                                        val waitMs = job.optLong("delay", 0L).coerceIn(1L, 10_000L)
                                        delay(waitMs)
                                        "null"
                                    } else {
                                        val url = job.optNonNullString("url")
                                        val method = job.optNonNullString("method").ifBlank { "GET" }.uppercase(Locale.ROOT)
                                        if (!isPublicHttpsUrl(url) || method !in setOf("GET", "POST", "HEAD")) {
                                            "null"
                                        } else {
                                            val reqHeaders = LinkedHashMap<String, String>()
                                            job.optJSONObject("headers")?.let { h ->
                                                val keys = h.keys()
                                                while (keys.hasNext()) {
                                                    val k = keys.next()
                                                    val v = h.optNonNullString(k)
                                                    if (v.isNotEmpty()) reqHeaders[k] = v
                                                }
                                            }
                                            val body = if (job.isNull("body")) null else job.opt("body")?.toString()
                                            try {
                                                val reply = withTimeout(timeoutMs.toLong()) {
                                                    http.execute(LxHttpRequest(url, method, reqHeaders, body, timeoutMs))
                                                }
                                                if (reply == null) "null" else serializeLxReply(url, reply)
                                            } catch (_: kotlinx.coroutines.TimeoutCancellationException) {
                                                timedOut = true
                                                "null"
                                            } catch (cancelled: CancellationException) {
                                                throw cancelled
                                            } catch (_: Exception) {
                                                "null"
                                            }
                                        }
                                    }
                                }
                                pending[id] = deferred
                            }
                        }
                        if (pending.isEmpty()) return@coroutineScope null
                        val (completedId, replyJson) = select<Pair<Int, String>> {
                            for ((id, deferred) in pending) {
                                deferred.onAwait { value -> id to value }
                            }
                        }
                        pending.remove(completedId)
                        quickJs.evaluate<Any?>(
                            "globalThis.__reply($completedId, ${JSONObject.quote(replyJson)})",
                            "lx-reply.js",
                        )
                    }
                    @Suppress("UNREACHABLE_CODE")
                    null
                } finally {
                    pending.values.forEach { it.cancel() }
                }
            }
        } finally {
            quickJs.close()
        }
    }

    private fun serializeLxReply(requestUrl: String, reply: LxHttpResponse): String {
        var bodyText = reply.body
        val uri = runCatching { URI(requestUrl) }.getOrNull()
        // OIAPI moved its NetEase result from data[] to data.items[] after older LX releases.
        if (uri?.host.equals("oiapi.net", ignoreCase = true) && uri?.path == "/api/Music_163" &&
            reply.statusCode in 200..299
        ) {
            runCatching {
                val root = JSONObject(bodyText)
                val data = root.optJSONObject("data")
                val items = data?.optJSONArray("items")
                if (items != null) {
                    root.put("data", items)
                    bodyText = root.toString()
                }
            }
        }
        val headersObj = JSONObject()
        reply.headers.forEach { (k, v) -> headersObj.put(k.lowercase(Locale.ROOT), v) }
        return JSONObject()
            .put("statusCode", reply.statusCode)
            .put("headers", headersObj)
            .put("body", bodyText)
            .toString()
    }

    internal val defaultHttpClient = LxHttpClient { req ->
        val uri = runCatching { URI(req.url) }.getOrNull() ?: return@LxHttpClient null
        val host = uri.host ?: return@LxHttpClient null
        // Verify EVERY resolved IP is public (blocks dual-record DNS rebinding SSRF against loopback/LAN).
        val resolved = runCatching { InetAddress.getAllByName(host) }.getOrNull() ?: return@LxHttpClient null
        if (resolved.isEmpty() || !resolved.all(::isPublicIpAddress)) return@LxHttpClient null

        val conn = URL(req.url).openConnection() as HttpsURLConnection
        try {
            conn.requestMethod = req.method
            conn.instanceFollowRedirects = false
            conn.useCaches = false
            conn.connectTimeout = req.timeoutMs.coerceIn(1_000, 8_000)
            conn.readTimeout = req.timeoutMs.coerceIn(1_000, 8_000)
            var contentType: String? = null
            for ((k, v) in req.headers) {
                val lower = k.lowercase(Locale.ROOT)
                if (lower in setOf("accept", "user-agent", "referer", "origin")) {
                    conn.setRequestProperty(k, v)
                } else if (lower == "content-type") {
                    contentType = v
                }
            }
            if (req.method == "POST") {
                val bodyStr = req.body.orEmpty()
                if (bodyStr.length > 32_768) return@LxHttpClient null
                val bytes = bodyStr.toByteArray(Charsets.UTF_8)
                conn.doOutput = true
                conn.setRequestProperty("Content-Type", contentType ?: "application/json; charset=utf-8")
                conn.outputStream.use { it.write(bytes) }
            }
            val status = conn.responseCode
            val headers = LinkedHashMap<String, String>()
            conn.contentType?.let { headers["content-type"] = it }
            if (conn.contentLengthLong >= 0) headers["content-length"] = conn.contentLengthLong.toString()
            val bodyText = if (req.method == "HEAD") {
                ""
            } else {
                val stream = if (status in 200..299) conn.inputStream else conn.errorStream
                stream?.use { input ->
                    val out = ByteArrayOutputStream()
                    val buf = ByteArray(8192)
                    while (true) {
                        currentCoroutineContext().ensureActive()
                        val n = input.read(buf)
                        if (n < 0) break
                        if (out.size() + n > 262_144) break
                        out.write(buf, 0, n)
                    }
                    out.toString(Charsets.UTF_8.name())
                }.orEmpty()
            }
            LxHttpResponse(status, headers, bodyText)
        } finally {
            conn.disconnect()
        }
    }
}
