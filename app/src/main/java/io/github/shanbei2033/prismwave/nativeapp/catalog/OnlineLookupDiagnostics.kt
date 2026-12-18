package io.github.shanbei2033.prismwave.nativeapp.catalog

internal enum class OnlineLookupFailure { NONE, NO_MATCH, PERMISSION, RATE_LIMIT, PARSE, TRANSIENT, OTHER }

internal data class OnlineLookupDiagnostic(
    val provider: String,
    val status: Int? = null,
    val redirectHost: String? = null,
    val parse: String = "n/a",
    val cache: String = "bypass",
    val retry: String = "none",
    val elapsedMs: Long = 0,
    val failure: OnlineLookupFailure = OnlineLookupFailure.NONE,
    val phase: String = "result",
)

internal fun onlineLookupFailure(
    status: Int?,
    parseFailed: Boolean = false,
    transientFailure: Boolean = false,
    noMatch: Boolean = false,
): OnlineLookupFailure = when {
    status == 429 -> OnlineLookupFailure.RATE_LIMIT
    status == 401 || status == 403 -> OnlineLookupFailure.PERMISSION
    noMatch || status == 404 -> OnlineLookupFailure.NO_MATCH
    parseFailed -> OnlineLookupFailure.PARSE
    transientFailure || status != null && status in 500..599 -> OnlineLookupFailure.TRANSIENT
    status != null && status in 200..299 -> OnlineLookupFailure.NONE
    status != null && status in 400..499 -> OnlineLookupFailure.OTHER
    else -> OnlineLookupFailure.TRANSIENT
}

internal fun OnlineLookupDiagnostic.toSanitizedLine(): String {
    val safeProvider = provider.lowercase().takeIf { it.matches(Regex("[a-z0-9_-]{1,32}")) } ?: "unknown"
    val safeHost = redirectHost?.lowercase()?.takeIf {
        it.length <= 253 && it.matches(Regex("[a-z0-9.-]+")) && !it.startsWith('.') && !it.endsWith('.')
    } ?: "none"
    val safeStatus = status?.takeIf { it in 100..599 }?.toString() ?: "none"
    val safeParse = parse.takeIf { it in setOf("valid", "invalid", "n/a") } ?: "n/a"
    val safeCache = cache.takeIf { it in setOf("hit", "miss", "bypass") } ?: "bypass"
    val safeRetry = retry.takeIf { it in setOf("none", "scheduled", "exhausted", "rate-limited") } ?: "none"
    val safePhase = phase.takeIf { it in setOf("transport", "result") } ?: "result"
    return "OnlineLookup phase=$safePhase provider=$safeProvider status=$safeStatus redirectHost=$safeHost parse=$safeParse " +
        "cache=$safeCache retry=$safeRetry elapsedMs=${elapsedMs.coerceIn(0, 300_000)} failure=${failure.name.lowercase()}"
}

internal object OnlineLookupDiagnostics {
    @Volatile var sink: ((OnlineLookupDiagnostic) -> Unit)? = null
    fun record(diagnostic: OnlineLookupDiagnostic) { sink?.invoke(diagnostic) }
}
