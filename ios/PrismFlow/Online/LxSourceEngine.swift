import Foundation
import JavaScriptCore

// MARK: - LX Music (落雪音源) JavaScriptCore Engine

public enum LxSourceError: Error, LocalizedError, Equatable, Sendable {
    case invalidScript(String)
    case unsupportedPlatforms
    case timeout
    case executionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidScript(let msg): return "无效的落雪音源脚本：\(msg)"
        case .unsupportedPlatforms: return "该脚本未声明支持的音乐平台"
        case .timeout: return "音源脚本执行超时"
        case .executionFailed(let msg): return "音源脚本执行失败：\(msg)"
        }
    }
}

public struct LxHttpRequest: Sendable {
    public let url: String
    public let method: String
    public let headers: [String: String]
    public let body: String?
    public let timeoutMs: Int
}

public struct LxHttpResponse: Sendable {
    public let statusCode: Int
    public let headers: [String: String]
    public let body: String

    public init(statusCode: Int, headers: [String: String] = [:], body: String) {
        self.statusCode = statusCode
        self.headers = headers
        self.body = body
    }
}

public typealias LxHttpTransport = @Sendable (LxHttpRequest) async -> LxHttpResponse?

/// Sandboxed JavaScriptCore runner matching desktop PrismWave `LxSource.cs`.
/// Scripts communicate strictly via JSON queues — no native host objects or cookies leak into JS.
public enum LxSourceEngine {
    public static let maxScriptBytes = 1_048_576

    public static let platformMap: [String: String] = [
        "tx": "qq",
        "wy": "netease",
        "kw": "kuwo",
        "kg": "kugou",
        "mg": "migu"
    ]

    private static let nameRegex = try! NSRegularExpression(pattern: #"(?m)^[\t *]*@name[ \t]+([^\r\n]+)"#)

    private static let bridgeScript = """
    globalThis.window = globalThis;
    globalThis.console = {log(){},warn(){},error(){},info(){},debug(){}};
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
      globalThis.setTimeout = (fn, ms, ...args) => enqueue(() => fn(...args), { delay: Math.max(0, Math.floor(+ms || 0)) });
      globalThis.clearTimeout = cancel;
      globalThis.lx = {
        version: '2.0.0',
        env: 'desktop',
        EVENT_NAMES: { request: 'request', inited: 'inited', updateAlert: 'updateAlert', showConfigView: 'showConfigView' },
        on(key, fn) { handlers[key] = fn; },
        send(key, data) {
          if (key === 'inited' && data && data.status !== false) sources = data.sources || {};
          return Promise.resolve();
        },
        request(url, options, cb) {
          if (typeof options === 'function') { cb = options; options = {}; }
          const o = options || {};
          const id = enqueue(r => cb(r ? null : new Error('request failed'), r, r ? r.body : undefined), {
            url,
            method: o.method || 'GET',
            headers: o.headers || {},
            body: o.body,
            timeout: o.timeout
          });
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
          v => { result = typeof v === 'string' ? v : (v && v.url ? v.url : null); done = true; },
          err => { expired = /timeout|timed out|超时|超过/i.test(String((err && err.message) || err)); done = true; }
        );
      };
      globalThis.__drain = () => JSON.stringify({ done, expired, result, jobs: queue.splice(0) });
      globalThis.__reply = (id, data) => {
        const fn = callbacks.get(id);
        callbacks.delete(id);
        if (fn) fn(JSON.parse(data));
      };
    })();
    """

    /// Inspects a raw LX Music `.js` script header (`@name`) and declared `lx.send('inited', ...)` platforms.
    public static func inspect(script text: String, subscription: String? = nil) throws -> SourceGroup {
        guard !text.isEmpty, text.utf8.count <= maxScriptBytes else {
            throw LxSourceError.invalidScript("脚本体积超出限制")
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let nameMatch = nameRegex.firstMatch(in: text, range: range),
              nameMatch.numberOfRanges > 1,
              let nameRange = Range(nameMatch.range(at: 1), in: text) else {
            throw LxSourceError.invalidScript("缺少 @name 注释头")
        }
        let name = String(text[nameRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...64).contains(name.count) else {
            throw LxSourceError.invalidScript("@name 长度无效")
        }

        guard let context = makeContext(script: text) else {
            throw LxSourceError.executionFailed("无法初始化 JS 运行时")
        }
        guard let platformsJSON = context.evaluateScript("__platforms()")?.toString(),
              let data = platformsJSON.data(using: .utf8),
              let keys = try? JSONSerialization.jsonObject(with: data) as? [String] else {
            throw LxSourceError.unsupportedPlatforms
        }

        var routes: [MusicSource] = []
        var seen = Set<String>()
        for key in keys {
            guard let provider = platformMap[key], seen.insert(key).inserted else { continue }
            routes.append(MusicSource(name: key, provider: provider, url: ""))
        }
        guard !routes.isEmpty else {
            throw LxSourceError.unsupportedPlatforms
        }

        return SourceGroup(
            name: name,
            sources: routes,
            enabled: false,
            subscription: subscription,
            builtIn: false,
            script: text
        )
    }

    /// Executes an LX Music script to resolve a playable audio URL for a track.
    public static func resolve(
        script: String,
        sourceKey: String,
        track: CatalogTrack,
        trackId: String,
        quality: OnlineQualityPreference = .high320,
        transport: LxHttpTransport? = nil,
        timeoutMs: Int64 = 10_000
    ) async throws -> String? {
        guard let context = makeContext(script: script) else {
            throw LxSourceError.executionFailed("无法初始化 JS 运行时")
        }

        let effectiveTransport = transport ?? defaultTransport
        let durationSeconds = Double(track.durationMs) / 1000.0
        let totalSecs = Int(durationSeconds)
        let interval = String(format: "%02d:%02d", totalSecs / 60, totalSecs % 60)

        var musicInfo: [String: Any] = [
            "id": trackId,
            "songmid": trackId,
            "copyrightId": trackId,
            "source": sourceKey,
            "name": track.title,
            "singer": track.artist,
            "albumName": track.album,
            "interval": interval,
            "duration": durationSeconds,
            "meta": ["mid": trackId, "songId": trackId]
        ]
        if sourceKey == "kg" { musicInfo["hash"] = trackId }

        let payloadObj: [String: Any] = [
            "source": sourceKey,
            "action": "musicUrl",
            "info": [
                "type": quality.lxQualityCode,
                "musicInfo": musicInfo
            ]
        ]
        guard let payloadData = try? JSONSerialization.data(withJSONObject: payloadObj),
              let payloadString = String(data: payloadData, encoding: .utf8) else {
            return nil
        }

        _ = context.objectForKeyedSubscript("__start")?.call(withArguments: [payloadString])

        let deadline = monotonicMillis() + max(1_000, timeoutMs)
        var totalJobs = 0
        var totalRequests = 0
        var timedOut = false
        var pendingTasks: [Int: Task<Void, Never>] = [:]

        let (completionStream, continuation) = AsyncStream<(Int, String, Bool)>.makeStream()
        var iterator = completionStream.makeAsyncIterator()

        defer {
            for (_, task) in pendingTasks {
                task.cancel()
            }
            pendingTasks.removeAll()
            continuation.finish()
        }

        while true {
            try Task.checkCancellation()
            if monotonicMillis() >= deadline {
                throw LxSourceError.timeout
            }

            guard let drainStr = context.evaluateScript("__drain()")?.toString(),
                  let drainData = drainStr.data(using: .utf8),
                  let state = try? JSONSerialization.jsonObject(with: drainData) as? [String: Any] else {
                return nil
            }

            let done = jsonBool(state["done"])
            let expired = jsonBool(state["expired"])
            let result = (state["result"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

            if done {
                if (timedOut || expired) && (result == nil || result!.isEmpty) {
                    throw LxSourceError.timeout
                }
                return (result?.isEmpty == false) ? result : nil
            }

            let jobs = (state["jobs"] as? [[String: Any]]) ?? []
            for job in jobs {
                let jobId = jsonInt(job["id"])
                if jsonBool(job["cancel"]) {
                    pendingTasks.removeValue(forKey: jobId)?.cancel()
                    continue
                }
                totalJobs += 1
                if totalJobs > 80 { return nil }
                if job["delay"] == nil {
                    totalRequests += 1
                    if totalRequests > 16 { return nil }
                }
                if pendingTasks[jobId] != nil { continue }

                let remaining = remainingOperationTimeout(deadlineElapsedMs: deadline, nowElapsedMs: monotonicMillis()) ?? 0
                if remaining <= 0 {
                    timedOut = true
                    throw LxSourceError.timeout
                }

                if let delayMs = job["delay"] as? NSNumber {
                    let clamped = min(max(delayMs.int64Value, 1), min(10_000, remaining))
                    pendingTasks[jobId] = Task {
                        do {
                            try await Task.sleep(nanoseconds: UInt64(clamped) * 1_000_000)
                            continuation.yield((jobId, "null", false))
                        } catch {
                            // Cancelled via clearTimeout or outer cancellation
                        }
                    }
                } else {
                    // Snapshot Sendable job fields before hopping onto a concurrent Task.
                    let requestSpec = parseJobRequest(job: job, remainingMs: remaining)
                    pendingTasks[jobId] = Task {
                        let (reply, wasTimeout) = await runJobRequest(spec: requestSpec, transport: effectiveTransport)
                        if !Task.isCancelled {
                            continuation.yield((jobId, reply, wasTimeout))
                        }
                    }
                }
            }

            if pendingTasks.isEmpty {
                // Allow JavaScriptCore microtasks (Promises) to settle via a tiny yield.
                try await Task.sleep(nanoseconds: 10_000_000)
                if let recheckStr = context.evaluateScript("__drain()")?.toString(),
                   let recheckData = recheckStr.data(using: .utf8),
                   let recheck = try? JSONSerialization.jsonObject(with: recheckData) as? [String: Any] {
                    if jsonBool(recheck["done"]) {
                        let res = (recheck["result"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                        if (timedOut || jsonBool(recheck["expired"])) && (res == nil || res!.isEmpty) {
                            throw LxSourceError.timeout
                        }
                        return (res?.isEmpty == false) ? res : nil
                    }
                    if ((recheck["jobs"] as? [[String: Any]]) ?? []).isEmpty {
                        return nil
                    }
                }
                continue
            }

            // Wait for the FIRST pending job (request or timer) to complete, respecting the overall deadline.
            let remainingNs = UInt64(max(1, remainingOperationTimeout(deadlineElapsedMs: deadline, nowElapsedMs: monotonicMillis()) ?? 1)) * 1_000_000
            let deadlineWatchdog = Task {
                try? await Task.sleep(nanoseconds: remainingNs)
                if !Task.isCancelled {
                    continuation.yield((-1, "null", true))
                }
            }
            let nextEvent = await iterator.next()
            deadlineWatchdog.cancel()

            guard let (finishedId, replyJSON, didTimeOut) = nextEvent else { return nil }
            if finishedId == -1 {
                timedOut = true
                throw LxSourceError.timeout
            }
            // Ignore late events for already-cancelled jobs.
            guard pendingTasks.removeValue(forKey: finishedId) != nil else { continue }
            if didTimeOut { timedOut = true }
            _ = context.objectForKeyedSubscript("__reply")?.call(withArguments: [finishedId, replyJSON])
        }
    }

    private static func makeContext(script: String) -> JSContext? {
        guard let vm = JSVirtualMachine(), let ctx = JSContext(virtualMachine: vm) else { return nil }
        var hadException = false
        ctx.exceptionHandler = { _, _ in
            hadException = true
        }
        ctx.evaluateScript(bridgeScript)
        if hadException { return nil }
        ctx.evaluateScript(script)
        if hadException { return nil }
        return ctx
    }

    private static func parseJobRequest(job: [String: Any], remainingMs: Int64) -> LxHttpRequest? {
        let urlStr = jsonString(job["url"])
        let method = jsonString(job["method"]).uppercased()
        guard isPublicHTTPSURL(urlStr),
              method == "GET" || method == "POST" || method == "HEAD" else {
            return nil
        }

        var safeHeaders: [String: String] = [:]
        if let rawHeaders = job["headers"] as? [String: Any] {
            for (k, v) in rawHeaders {
                let lower = k.lowercased()
                if Set(["accept", "user-agent", "referer", "origin", "content-type"]).contains(lower),
                   let strVal = v as? String {
                    safeHeaders[k] = strVal
                }
            }
        }

        var bodyStr: String?
        if method == "POST", let rawBody = job["body"] {
            if let s = rawBody as? String {
                bodyStr = s
            } else if JSONSerialization.isValidJSONObject(rawBody),
                      let d = try? JSONSerialization.data(withJSONObject: rawBody) {
                bodyStr = String(data: d, encoding: .utf8)
            }
            if let b = bodyStr, b.utf8.count > 32_768 { return nil }
        }

        let requestedTimeout = jsonInt(job["timeout"], default: 8_000)
        let clampedTimeout = Int(min(Int64(min(max(requestedTimeout, 500), 8_000)), remainingMs))
        return LxHttpRequest(
            url: urlStr,
            method: method,
            headers: safeHeaders,
            body: bodyStr,
            timeoutMs: max(100, clampedTimeout)
        )
    }

    private static func runJobRequest(
        spec: LxHttpRequest?,
        transport: @escaping LxHttpTransport
    ) async -> (String, Bool) {
        guard let req = spec else { return ("null", false) }
        guard let response = await transport(req) else { return ("null", false) }

        var finalBody = response.body
        // Compatibility shim matching desktop LxSource.cs: OIAPI moved data[] -> data.items[].
        if let parsedURL = URL(string: req.url),
           parsedURL.host?.lowercased() == "oiapi.net",
           parsedURL.path == "/api/Music_163",
           (200...299).contains(response.statusCode),
           let bodyData = finalBody.data(using: .utf8),
           var root = (try? JSONSerialization.jsonObject(with: bodyData)) as? [String: Any],
           let dataObj = root["data"] as? [String: Any],
           let items = dataObj["items"] as? [Any] {
            root["data"] = items
            if let rewritten = try? JSONSerialization.data(withJSONObject: root),
               let rewrittenStr = String(data: rewritten, encoding: .utf8) {
                finalBody = rewrittenStr
            }
        }

        let replyObj: [String: Any] = [
            "statusCode": response.statusCode,
            "headers": response.headers,
            "body": finalBody
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: replyObj),
              let json = String(data: data, encoding: .utf8) else {
            return ("null", false)
        }
        return (json, false)
    }

    public static let defaultTransport: LxHttpTransport = { request in
        guard let url = URL(string: request.url) else { return nil }
        let budget = NetworkTimeoutBudget(
            connectMillis: min(request.timeoutMs, 4_000),
            readMillis: request.timeoutMs,
            totalMillis: request.timeoutMs
        )
        do {
            let res = try await ChinaWeakNetworkClient.shared.send(
                method: request.method,
                url: url,
                headers: request.headers,
                body: request.body?.data(using: .utf8),
                timeout: budget,
                maxBytes: 262_144,
                maxRetries: 0
            )
            let bodyText = request.method == "HEAD" ? "" : (String(data: res.data, encoding: .utf8) ?? "")
            var headers: [String: String] = [:]
            if let ct = res.contentType { headers["content-type"] = ct }
            if let cl = res.contentLength { headers["content-length"] = String(cl) }
            return LxHttpResponse(statusCode: res.status, headers: headers, body: bodyText)
        } catch {
            return nil
        }
    }
}
