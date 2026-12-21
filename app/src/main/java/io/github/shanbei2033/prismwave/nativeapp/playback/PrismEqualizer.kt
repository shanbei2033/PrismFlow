package io.github.shanbei2033.prismwave.nativeapp.playback

import android.content.Context
import io.github.shanbei2033.prismwave.nativeapp.catalog.optNonNullString
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import org.json.JSONArray
import org.json.JSONObject

/**
 * 10-band parametric/graphic equalizer model & persistent store with 100% parity
 * to Windows PrismWave (`Equalizer.cs`) and iOS PrismFlow (`EqualizerModels.swift`).
 */
internal data class EqualizerPreset(
    val name: String,
    val gains: List<Int>,
) {
    fun isValid(): Boolean =
        name.length in 1..MAX_NAME_LENGTH &&
            name.trim() == name &&
            name.none { it.isISOControl() } &&
            validGains(gains)

    /** Desktop-compatible `PW-EQ1:{"Name":"...","Gains":[...]}` share code. */
    fun share(): String {
        val obj = JSONObject()
            .put("Name", name)
            .put("Gains", JSONArray(gains))
        return SHARE_PREFIX + obj.toString()
    }

    companion object {
        const val SHARE_PREFIX = "PW-EQ1:"
        const val MAX_NAME_LENGTH = 24
        const val GAIN_LIMIT = 12

        val Frequencies: List<Int> = listOf(31, 63, 125, 250, 500, 1000, 2000, 4000, 8000, 16000)

        val FlatGains: List<Int> = List(Frequencies.size) { 0 }

        val BuiltIns: List<EqualizerPreset> = listOf(
            EqualizerPreset("平直", listOf(0, 0, 0, 0, 0, 0, 0, 0, 0, 0)),
            EqualizerPreset("低音增强", listOf(6, 5, 3, 1, 0, 0, 0, 0, 0, 0)),
            EqualizerPreset("清晰人声", listOf(-3, -2, -1, 0, 2, 3, 4, 2, 0, -1)),
            EqualizerPreset("流行", listOf(-1, 1, 2, 2, 1, 0, 2, 3, 2, 1)),
            EqualizerPreset("摇滚", listOf(4, 3, 2, 0, -2, -1, 1, 3, 4, 3)),
            EqualizerPreset("古典", listOf(3, 2, 1, 0, -1, -1, 0, 1, 2, 3)),
        )

        fun validGains(gains: List<Int>): Boolean =
            gains.size == Frequencies.size && gains.all { it in -GAIN_LIMIT..GAIN_LIMIT }

        fun clampedGains(gains: List<Int>): List<Int> =
            List(Frequencies.size) { i -> (gains.getOrNull(i) ?: 0).coerceIn(-GAIN_LIMIT, GAIN_LIMIT) }

        fun headroomDb(enabled: Boolean, gains: List<Int>): Int {
            if (!enabled) return 0
            val peak = gains.maxOrNull() ?: 0
            return if (peak > 0) -peak else 0
        }

        fun parse(code: String?): EqualizerPreset? {
            if (code == null || code.length > 512) return null
            val trimmed = code.trim()
            if (!trimmed.startsWith(SHARE_PREFIX)) return null
            val jsonPart = trimmed.substring(SHARE_PREFIX.length)
            return runCatching {
                val obj = JSONObject(jsonPart)
                val name = obj.optNonNullString("Name").ifEmpty { obj.optNonNullString("name") }
                val arr = obj.optJSONArray("Gains") ?: obj.optJSONArray("gains") ?: return null
                if (arr.length() != Frequencies.size) return null
                val gains = List(Frequencies.size) { i ->
                    val raw = arr.opt(i)
                    if (raw !is Number) return null
                    val d = raw.toDouble()
                    if (!d.isFinite() || d != d.toInt().toDouble()) return null
                    d.toInt()
                }
                EqualizerPreset(name, gains).takeIf { it.isValid() }
            }.getOrNull()
        }
    }
}

internal data class EqualizerConfig(
    val enabled: Boolean = false,
    val gains: List<Int> = EqualizerPreset.FlatGains,
    val saved: List<EqualizerPreset> = emptyList(),
) {
    val headroomDb: Int get() = EqualizerPreset.headroomDb(enabled, gains)
}

/**
 * Lock-free process-wide bridge between UI/store and the Media3 AudioProcessor render thread.
 */
internal object PrismEqualizerBridge {
    internal class Snapshot(
        val enabled: Boolean,
        val gains: IntArray,
        val generation: Long,
    )

    @Volatile
    private var current = Snapshot(false, IntArray(EqualizerPreset.Frequencies.size), 0L)

    fun snapshot(): Snapshot = current

    fun update(enabled: Boolean, gains: List<Int>) {
        val normalized = IntArray(EqualizerPreset.Frequencies.size) { i ->
            (gains.getOrNull(i) ?: 0).coerceIn(-EqualizerPreset.GAIN_LIMIT, EqualizerPreset.GAIN_LIMIT)
        }
        val prev = current
        if (prev.enabled == enabled && prev.gains.contentEquals(normalized)) return
        current = Snapshot(enabled, normalized, prev.generation + 1L)
    }
}

/**
 * Atomic JSON equalizer settings repository (pure java.io/nio so JVM tests work without Android mocks).
 */
internal class PrismEqualizerStore(
    private val storageFile: File? = null,
    private val bridgeSync: (Boolean, List<Int>) -> Unit = { enabled, gains ->
        PrismEqualizerBridge.update(enabled, gains)
    },
) {
    constructor(context: Context) : this(
        storageFile = File(context.applicationContext.filesDir, FILE_NAME),
    )

    private val gate = Any()
    private val _config = MutableStateFlow(loadInitial())
    val config: StateFlow<EqualizerConfig> = _config.asStateFlow()

    init {
        val initial = _config.value
        bridgeSync(initial.enabled, initial.gains)
    }

    fun apply(enabled: Boolean, gains: List<Int>): EqualizerConfig {
        require(EqualizerPreset.validGains(gains)) { "Equalizer gains must be 10 integers in -12..12 dB." }
        return commit { current ->
            if (current.enabled == enabled && current.gains == gains) current
            else current.copy(enabled = enabled, gains = gains.toList())
        }
    }

    fun setEnabled(enabled: Boolean): EqualizerConfig =
        commit { current ->
            if (current.enabled == enabled) current else current.copy(enabled = enabled)
        }

    fun setGains(gains: List<Int>): EqualizerConfig {
        val clamped = EqualizerPreset.clampedGains(gains)
        return commit { current ->
            if (current.gains == clamped) current else current.copy(gains = clamped)
        }
    }

    fun savePreset(preset: EqualizerPreset): EqualizerConfig {
        val trimmed = preset.copy(name = preset.name.trim())
        if (!trimmed.isValid()) throw IllegalArgumentException("请填写有效的预设名称（1-24 个字符）。")
        return commit { current ->
            val exists = (EqualizerPreset.BuiltIns + current.saved).any {
                it.name.equals(trimmed.name, ignoreCase = true)
            }
            if (exists) throw IllegalArgumentException("名称已存在，请换一个名称。")
            if (current.saved.size >= MAX_SAVED_PRESETS) {
                throw IllegalArgumentException("最多可保存 $MAX_SAVED_PRESETS 个自定义预设。")
            }
            current.copy(saved = current.saved + trimmed, gains = trimmed.gains)
        }
    }

    fun deletePreset(name: String): EqualizerConfig =
        commit { current ->
            val nextSaved = current.saved.filterNot { it.name.equals(name, ignoreCase = true) }
            if (nextSaved.size == current.saved.size) current else current.copy(saved = nextSaved)
        }

    fun importPresetCode(code: String): Pair<EqualizerPreset, EqualizerConfig> {
        val parsed = EqualizerPreset.parse(code)
            ?: throw IllegalArgumentException("无法识别分享码，请确认以 PW-EQ1: 开头。")
        val updated = commit { current ->
            val existingBuiltIn = EqualizerPreset.BuiltIns.any { it.name.equals(parsed.name, ignoreCase = true) }
            if (existingBuiltIn) {
                current.copy(enabled = true, gains = parsed.gains)
            } else {
                val filtered = current.saved.filterNot { it.name.equals(parsed.name, ignoreCase = true) }
                val capped = if (filtered.size >= MAX_SAVED_PRESETS) filtered.drop(filtered.size - MAX_SAVED_PRESETS + 1) else filtered
                current.copy(enabled = true, gains = parsed.gains, saved = capped + parsed)
            }
        }
        return parsed to updated
    }

    private fun commit(transform: (EqualizerConfig) -> EqualizerConfig): EqualizerConfig {
        val next: EqualizerConfig
        synchronized(gate) {
            val prev = _config.value
            next = transform(prev)
            if (next == prev) return prev
            persist(next)
            _config.value = next
        }
        bridgeSync(next.enabled, next.gains)
        return next
    }

    private fun loadInitial(): EqualizerConfig {
        val file = storageFile ?: return EqualizerConfig()
        if (!file.isFile) return EqualizerConfig()
        return runCatching {
            val root = JSONObject(file.readText(Charsets.UTF_8))
            val enabled = root.optBoolean("Enabled", root.optBoolean("enabled", false))
            val gainsArr = root.optJSONArray("Gains") ?: root.optJSONArray("gains")
                ?: return@runCatching EqualizerConfig()
            if (gainsArr.length() != EqualizerPreset.Frequencies.size) return@runCatching EqualizerConfig()
            val gains = List(EqualizerPreset.Frequencies.size) { i ->
                gainsArr.optInt(i, 0).coerceIn(-EqualizerPreset.GAIN_LIMIT, EqualizerPreset.GAIN_LIMIT)
            }
            val savedArr = root.optJSONArray("Saved") ?: root.optJSONArray("saved") ?: JSONArray()
            val seen = EqualizerPreset.BuiltIns.map { it.name.lowercase() }.toMutableSet()
            val saved = mutableListOf<EqualizerPreset>()
            for (i in 0 until minOf(savedArr.length(), 64)) {
                val item = savedArr.optJSONObject(i) ?: continue
                val name = item.optNonNullString("Name").ifEmpty { item.optNonNullString("name") }
                val gArr = item.optJSONArray("Gains") ?: item.optJSONArray("gains") ?: continue
                if (gArr.length() != EqualizerPreset.Frequencies.size) continue
                val presetGains = List(EqualizerPreset.Frequencies.size) { idx ->
                    gArr.optInt(idx, 0).coerceIn(-EqualizerPreset.GAIN_LIMIT, EqualizerPreset.GAIN_LIMIT)
                }
                val preset = EqualizerPreset(name, presetGains)
                if (preset.isValid() && seen.add(preset.name.lowercase())) {
                    saved += preset
                }
            }
            EqualizerConfig(enabled = enabled, gains = gains, saved = saved)
        }.getOrDefault(EqualizerConfig())
    }

    private fun persist(state: EqualizerConfig) {
        val file = storageFile ?: return
        file.parentFile?.mkdirs()
        val savedArr = JSONArray()
        state.saved.forEach { preset ->
            savedArr.put(JSONObject().put("Name", preset.name).put("Gains", JSONArray(preset.gains)))
        }
        val payload = JSONObject()
            .put("Enabled", state.enabled)
            .put("Gains", JSONArray(state.gains))
            .put("Saved", savedArr)
            .toString()
            .toByteArray(Charsets.UTF_8)
        val temp = File(file.parentFile, "${file.name}.tmp")
        FileOutputStream(temp).use { out ->
            out.write(payload)
            runCatching { out.fd.sync() }
        }
        try {
            Files.move(temp.toPath(), file.toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
        } catch (_: IOException) {
            Files.move(temp.toPath(), file.toPath(), StandardCopyOption.REPLACE_EXISTING)
        }
    }

    companion object {
        const val FILE_NAME = "equalizer-v1.json"
        const val MAX_SAVED_PRESETS = 64

        @Volatile
        private var sharedInstance: PrismEqualizerStore? = null

        fun shared(context: Context): PrismEqualizerStore =
            sharedInstance ?: synchronized(this) {
                sharedInstance ?: PrismEqualizerStore(context.applicationContext).also { sharedInstance = it }
            }
    }
}
