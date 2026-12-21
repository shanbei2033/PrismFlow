package io.github.shanbei2033.prismwave.nativeapp.hits

import java.time.Instant
import java.time.LocalDate
import java.time.ZoneOffset

data class HitsWindow(val start: Instant, val end: Instant) {
    operator fun contains(now: Instant) = !now.isBefore(start) && now.isBefore(end)
}

data class HitsProgram(
    val id: String, val title: String, val artist: String, val album: String,
    val provider: String, val audioUrl: String?, val coverUrl: String?,
    val window: HitsWindow, val durationMs: Long,
    val providerTrackId: String? = null
)

enum class HitsStatus { LIVE, SOURCE_UNAVAILABLE, STANDBY, OFF_AIR, SCHEDULE_EXPIRED, PLAYBACK_FAILED }

data class HitsPosition(
    val status: HitsStatus, val current: HitsProgram? = null,
    val next: HitsProgram? = null, val elapsedMs: Long = 0
)

data class HitsSchedule(
    val date: LocalDate,
    val programs: List<HitsProgram>,
    val offAir: List<HitsWindow> = emptyList(),
    val zoneOffset: ZoneOffset = ZoneOffset.UTC,
) {
    fun position(now: Instant): HitsPosition {
        if (now.atZone(zoneOffset).toLocalDate().isAfter(date)) return HitsPosition(HitsStatus.SCHEDULE_EXPIRED)
        val current = programs.firstOrNull { now in it.window }
        val next = programs.filter { it.window.start.isAfter(now) }.minByOrNull { it.window.start }
        val status = when {
            current != null -> if (current.audioUrl != null) HitsStatus.LIVE else HitsStatus.SOURCE_UNAVAILABLE
            offAir.any { now in it } -> HitsStatus.OFF_AIR
            else -> HitsStatus.STANDBY
        }
        return HitsPosition(status, current, next,
            current?.let { (now.toEpochMilli() - it.window.start.toEpochMilli()).coerceAtLeast(0) } ?: 0)
    }
}

/** Main-thread coordinator. Prior state should include queue, index, position, playing, repeat and shuffle. */
class HitsSession<P>(
    private val snapshot: () -> P,
    private val playAtOffset: (HitsProgram, Long) -> Unit,
    private val pauseStation: () -> Unit,
    private val restorePrior: (P) -> Unit
) {
    private data class Prior<P>(val value: P)
    private var saved: Prior<P>? = null
    private var currentSlot: String? = null
    private var playingSlot: String? = null
    private var failedSlot: String? = null
    val active: Boolean get() = saved != null

    fun start(schedule: HitsSchedule, now: Instant): HitsPosition {
        if (!active) saved = Prior(snapshot())
        return tick(schedule, now)
    }

    fun tick(schedule: HitsSchedule, now: Instant): HitsPosition {
        val position = schedule.position(now)
        if (!active) return position
        val program = position.current
        val slot = program?.let { "${it.id}:${it.window.start}" }
        if (slot != currentSlot) {
            failedSlot = null
            currentSlot = slot
        }
        if (program != null && slot != null && slot == failedSlot)
            return position.copy(status = HitsStatus.PLAYBACK_FAILED)
        if (program != null && slot != null && position.status == HitsStatus.LIVE) {
            if (playingSlot != slot) {
                playingSlot = slot
                playAtOffset(program, position.elapsedMs)
            }
        } else if (playingSlot != null) {
            playingSlot = null
            pauseStation()
        }
        return position
    }

    // Call only for the active station item, never for a stale player callback.
    fun playbackFailed() {
        if (active && playingSlot != null) {
            failedSlot = playingSlot
            playingSlot = null
            pauseStation()
        }
    }

    fun retry(schedule: HitsSchedule, now: Instant): HitsPosition {
        failedSlot = null
        return tick(schedule, now)
    }

    /** Clears slot tracking on channel switch without dropping the saved prior queue. */
    internal fun resetActiveSlot() {
        currentSlot = null
        playingSlot = null
        failedSlot = null
    }

    fun stop() {
        val prior = saved ?: return
        saved = null
        currentSlot = null
        playingSlot = null
        failedSlot = null
        restorePrior(prior.value)
    }
}

const val PRISM_RADIO_SCHEMA_VERSION = 1
const val PRISM_RADIO_ALGORITHM = "prism-radio-v1"
const val PRISM_RADIO_TIMEZONE = "Asia/Shanghai"
const val PRISM_RADIO_DEFAULT_CHANNEL_ID = "curated-fm"
const val PRISM_FM_PROVIDER = "PRISM-FM"
const val PRISM_RADIO_MIN_DURATION_MS = 180_000L
const val PRISM_RADIO_ARTIST_SPACING = 3
val PRISM_RADIO_BEIJING_OFFSET: ZoneOffset = ZoneOffset.ofHours(8)

enum class PrismRadioDaypart(val key: String) {
    MORNING("morning"),
    AFTERNOON("afternoon"),
    EVENING("evening"),
    LATENIGHT("latenight");

    companion object {
        /**
         * Beijing (UTC+8) daypart boundaries:
         * - 00:00–06:00 -> latenight
         * - 06:00–11:30 -> morning
         * - 11:30–18:00 -> afternoon
         * - 18:00–22:30 -> evening
         * - 22:30–24:00 -> latenight
         */
        fun forBeijingMinutesOfDay(minutesOfDay: Int): PrismRadioDaypart {
            val normalized = ((minutesOfDay % 1440) + 1440) % 1440
            return when {
                normalized < 360 -> LATENIGHT
                normalized < 690 -> MORNING
                normalized < 1080 -> AFTERNOON
                normalized < 1350 -> EVENING
                else -> LATENIGHT
            }
        }

        fun forInstant(now: Instant): PrismRadioDaypart {
            val zoned = now.atOffset(PRISM_RADIO_BEIJING_OFFSET)
            return forBeijingMinutesOfDay(zoned.hour * 60 + zoned.minute)
        }

        fun fromKey(raw: String?): PrismRadioDaypart? =
            entries.firstOrNull { it.key.equals(raw?.trim(), ignoreCase = true) }
    }
}

data class PrismRadioChannel(
    val id: String,
    val nameZhHans: String,
    val nameZhHant: String,
    val nameEn: String,
    val taglineZhHans: String,
    val taglineZhHant: String,
    val taglineEn: String,
    val usesDayparts: Boolean,
)

data class PrismRadioCatalogTrack(
    val id: String,
    val title: String,
    val artist: String,
    val album: String,
    val durationMs: Long,
    val channels: List<String>,
    val dayparts: List<String>,
)

data class PrismRadioCatalog(
    val schemaVersion: Int,
    val scheduleAlgorithm: String,
    val timezone: String,
    val channels: List<PrismRadioChannel>,
    val tracks: List<PrismRadioCatalogTrack>,
)

/** Standard FNV-1a 64-bit hash over UTF-8 bytes (cross-platform seed for prism-radio-v1). */
internal fun prismRadioFnv1a64(input: String): ULong {
    var hash = 0xcbf29ce484222325uL
    val prime = 0x100000001b3uL
    for (byte in input.toByteArray(Charsets.UTF_8)) {
        hash = hash xor (byte.toInt() and 0xFF).toULong()
        hash *= prime
    }
    return hash
}

/** Deterministic SplitMix64 PRNG matching Swift / Kotlin / C# 64-bit unsigned arithmetic bit-for-bit. */
internal class PrismRadioSplitMix64(private var state: ULong) {
    fun nextULong(): ULong {
        state += 0x9E3779B97F4A7C15uL
        var z = state
        z = (z xor (z shr 30)) * 0xBF58476D1CE4E5B9uL
        z = (z xor (z shr 27)) * 0x94D049BB133111EBuL
        return z xor (z shr 31)
    }

    fun nextInt(bound: Int): Int {
        require(bound > 0)
        return (nextULong() % bound.toULong()).toInt()
    }
}

private fun normalizeRadioArtistKey(artist: String): String =
    artist.trim().lowercase(java.util.Locale.ROOT)

internal fun <T> prismRadioShuffle(items: List<T>, rng: PrismRadioSplitMix64): MutableList<T> {
    val result = items.toMutableList()
    for (i in result.lastIndex downTo 1) {
        val j = rng.nextInt(i + 1)
        val tmp = result[i]
        result[i] = result[j]
        result[j] = tmp
    }
    return result
}

private const val PRISM_RADIO_DAY_MS = 86_400_000L

/**
 * Generates a bit-exact 24-hour Beijing (UTC+8) broadcast schedule for [channelId] on [beijingDate]
 * matching `shared/radio/PRISM-RADIO-V1-SPEC.md` §3 across iOS (Swift), Android (Kotlin), and Desktop (C#).
 */
internal fun generatePrismRadioSchedule(
    catalog: PrismRadioCatalog,
    channelId: String,
    beijingDate: LocalDate,
): HitsSchedule {
    val channel = catalog.channels.firstOrNull { it.id == channelId }
        ?: catalog.channels.firstOrNull { it.id == PRISM_RADIO_DEFAULT_CHANNEL_ID }
        ?: catalog.channels.firstOrNull()
        ?: return HitsSchedule(beijingDate, emptyList(), zoneOffset = PRISM_RADIO_BEIJING_OFFSET)

    val resolvedChannelId = channel.id
    val channelPool = catalog.tracks.filter { resolvedChannelId in it.channels }
        .ifEmpty { catalog.tracks }
    if (channelPool.isEmpty()) {
        return HitsSchedule(beijingDate, emptyList(), zoneOffset = PRISM_RADIO_BEIJING_OFFSET)
    }

    val daypartPools = PrismRadioDaypart.entries.associateWith { dp ->
        channelPool.filter { dp.key in it.dayparts }.ifEmpty { channelPool }
    }

    val dayStart = beijingDate.atStartOfDay().toInstant(PRISM_RADIO_BEIJING_OFFSET)
    val rng = PrismRadioSplitMix64(prismRadioFnv1a64("$resolvedChannelId:$beijingDate"))
    // Lazy queue initialization strictly matches PRISM-RADIO-V1-SPEC.md §3.6 (first entry to each poolKey).
    val queues = HashMap<String, MutableList<PrismRadioCatalogTrack>>(4)
    val recentArtists = ArrayList<String>(PRISM_RADIO_ARTIST_SPACING + 1)
    var lastTrackId: String? = null

    fun pickNextTrack(
        queue: MutableList<PrismRadioCatalogTrack>,
        pool: List<PrismRadioCatalogTrack>,
    ): PrismRadioCatalogTrack {
        if (queue.isEmpty()) {
            queue.addAll(prismRadioShuffle(pool, rng))
        }

        fun findMatch(windowLen: Int): Int {
            val start = if (windowLen > 0) (recentArtists.size - windowLen).coerceAtLeast(0) else recentArtists.size
            for (idx in queue.indices) {
                val candidate = queue[idx]
                if (candidate.id == lastTrackId) continue
                val artistKey = normalizeRadioArtistKey(candidate.artist)
                var collision = false
                for (r in start until recentArtists.size) {
                    if (recentArtists[r] == artistKey) {
                        collision = true
                        break
                    }
                }
                if (!collision) return idx
            }
            return -1
        }

        var match = findMatch(PRISM_RADIO_ARTIST_SPACING)
        if (match < 0 && queue.size < pool.size) {
            queue.addAll(prismRadioShuffle(pool, rng))
            match = findMatch(PRISM_RADIO_ARTIST_SPACING)
        }
        if (match >= 0) return queue.removeAt(match)

        for (w in (PRISM_RADIO_ARTIST_SPACING - 1) downTo 0) {
            match = findMatch(w)
            if (match >= 0) return queue.removeAt(match)
        }
        return queue.removeAt(0)
    }

    val programs = ArrayList<HitsProgram>(360)
    var cursorMs = 0L

    while (cursorMs < PRISM_RADIO_DAY_MS) {
        val dp = PrismRadioDaypart.forBeijingMinutesOfDay((cursorMs / 60_000L).toInt())
        val poolKey = if (channel.usesDayparts) dp.key else "all"
        val pool = if (channel.usesDayparts) daypartPools.getValue(dp) else channelPool
        val queue = queues.getOrPut(poolKey) { prismRadioShuffle(pool, rng) }

        val track = pickNextTrack(queue, pool)
        val durationMs = maxOf(track.durationMs, PRISM_RADIO_MIN_DURATION_MS)
        val endMs = minOf(cursorMs + durationMs, PRISM_RADIO_DAY_MS)
        val startAt = dayStart.plusMillis(cursorMs)
        val endAt = dayStart.plusMillis(endMs)
        programs += HitsProgram(
            id = track.id,
            title = track.title,
            artist = track.artist,
            album = track.album,
            provider = PRISM_FM_PROVIDER,
            audioUrl = "online://radio/$resolvedChannelId/${track.id}",
            coverUrl = null,
            window = HitsWindow(startAt, endAt),
            durationMs = durationMs,
            providerTrackId = track.id,
        )

        recentArtists.add(normalizeRadioArtistKey(track.artist))
        if (recentArtists.size > PRISM_RADIO_ARTIST_SPACING) {
            recentArtists.removeAt(0)
        }
        lastTrackId = track.id
        cursorMs = endMs
    }

    return HitsSchedule(
        date = beijingDate,
        programs = programs,
        offAir = emptyList(),
        zoneOffset = PRISM_RADIO_BEIJING_OFFSET,
    )
}
