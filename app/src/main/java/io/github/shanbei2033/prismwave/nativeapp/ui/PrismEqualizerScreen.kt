package io.github.shanbei2033.prismwave.nativeapp.ui

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlin.math.abs
import kotlin.math.roundToInt

internal fun prismEqualizerHeadroomDb(gains: List<Int>): Int =
    (gains.maxOrNull() ?: 0).coerceIn(0, EqualizerDefaults.MAX_GAIN_DB)

internal fun prismEqualizerFrequencyLabel(hz: Int): String =
    if (hz >= 1000) "${hz / 1000}k" else hz.toString()

internal fun prismEqualizerFormatGain(db: Int): String = when {
    db > 0 -> "+$db"
    else -> db.toString()
}

internal fun prismEqualizerPresetLabel(name: String, chinese: Boolean): String =
    if (chinese) name
    else when (name) {
        "平直" -> "Flat"
        "低音增强" -> "Bass boost"
        "清晰人声" -> "Vocals"
        "流行" -> "Pop"
        "摇滚" -> "Rock"
        "古典" -> "Classical"
        else -> name
    }

internal fun prismEqualizerMatchingPreset(
    gains: List<Int>,
    builtIn: List<EqualizerPresetUi>,
    custom: List<EqualizerPresetUi>,
): EqualizerPresetUi? {
    val norm = EqualizerDefaults.normalizedGains(gains)
    return (builtIn + custom).firstOrNull { EqualizerDefaults.normalizedGains(it.gains) == norm }
}

internal fun prismEqualizerSliderValueForY(y: Float, height: Float): Int {
    if (height <= 0f) return 0
    val fraction = (1f - (y / height)).coerceIn(0f, 1f)
    val span = EqualizerDefaults.MAX_GAIN_DB - EqualizerDefaults.MIN_GAIN_DB
    return (EqualizerDefaults.MIN_GAIN_DB + fraction * span).roundToInt()
        .coerceIn(EqualizerDefaults.MIN_GAIN_DB, EqualizerDefaults.MAX_GAIN_DB)
}

internal fun prismEqualizerBandIndexForX(x: Float, width: Float, bandCount: Int = EqualizerDefaults.BAND_COUNT): Int {
    if (width <= 0f || bandCount <= 1) return 0
    val normalized = (x / width).coerceIn(0f, 1f)
    return (normalized * (bandCount - 1)).roundToInt().coerceIn(0, bandCount - 1)
}

internal fun prismEqualizerSummarySubtitle(eq: EqualizerState, chinese: Boolean): String {
    if (!eq.enabled) return if (chinese) "已关闭 · 10段EQ" else "Off · 10-band EQ"
    val matched = prismEqualizerMatchingPreset(eq.gains, eq.builtInPresets, eq.customPresets)
    val label = matched?.let { prismEqualizerPresetLabel(it.name, chinese) }
        ?: if (chinese) "自定义" else "Custom"
    val headroom = prismEqualizerHeadroomDb(eq.gains)
    return if (headroom > 0) {
        if (chinese) "已开启 · $label · 防削波 -${headroom} dB" else "On · $label · Headroom -${headroom} dB"
    } else {
        if (chinese) "已开启 · $label" else "On · $label"
    }
}

@Composable
internal fun PrismEqualizerScreen(
    state: PrismUiState,
    bottom: Dp,
    action: (PrismAction) -> Unit,
    back: () -> Unit,
) {
    val eq = state.equalizer
    val normalizedFromState = remember(eq.gains) { EqualizerDefaults.normalizedGains(eq.gains) }
    var draftGains by remember { mutableStateOf(normalizedFromState) }
    var activeDragCount by remember { mutableIntStateOf(0) }
    LaunchedEffect(normalizedFromState, activeDragCount) {
        if (activeDragCount == 0 && draftGains != normalizedFromState) {
            draftGains = normalizedFromState
        }
    }
    val onDragStateChange: (Boolean) -> Unit = { active ->
        activeDragCount = if (active) activeDragCount + 1 else (activeDragCount - 1).coerceAtLeast(0)
    }

    val animationsEnabled = rememberSystemAnimationsEnabled()
    val currentLanguage = LocalPrismLanguage.current
    val isChinese = LocalPrismChinese.current
    val context = LocalContext.current
    val haptics = LocalHapticFeedback.current

    val allPresets = remember(eq.builtInPresets, eq.customPresets) {
        val base = eq.builtInPresets.ifEmpty { EqualizerDefaults.BUILT_IN_PRESETS }
        base + eq.customPresets
    }
    val matchedPreset = remember(draftGains, eq.builtInPresets, eq.customPresets) {
        prismEqualizerMatchingPreset(
            draftGains,
            eq.builtInPresets.ifEmpty { EqualizerDefaults.BUILT_IN_PRESETS },
            eq.customPresets,
        )
    }
    val matchedCustom = matchedPreset?.takeIf { !it.builtIn && eq.customPresets.any { c -> c.name == it.name } }
    val headroomDb = remember(draftGains) { prismEqualizerHeadroomDb(draftGains) }
    val isFlat = remember(draftGains) { draftGains.all { it == 0 } }

    var showSaveDialog by rememberSaveable { mutableStateOf(false) }
    var showImportSheet by rememberSaveable { mutableStateOf(false) }
    var deleteTarget by rememberSaveable { mutableStateOf<String?>(null) }
    var statusMessage by remember { mutableStateOf<String?>(null) }

    val updateBand: (Int, Int) -> Unit = { bandIndex, newDb ->
        val clamped = newDb.coerceIn(EqualizerDefaults.MIN_GAIN_DB, EqualizerDefaults.MAX_GAIN_DB)
        if (bandIndex in 0 until EqualizerDefaults.BAND_COUNT && draftGains[bandIndex] != clamped) {
            if (clamped == 0) {
                haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove)
            }
            val next = draftGains.toMutableList().apply { this[bandIndex] = clamped }
            draftGains = next
            statusMessage = null
            if (!eq.enabled) {
                action(PrismAction.SetEqualizerEnabled(true))
            }
            action(PrismAction.SetEqualizerGains(next))
        }
    }

    val applyPreset: (EqualizerPresetUi) -> Unit = { preset ->
        val next = EqualizerDefaults.normalizedGains(preset.gains)
        draftGains = next
        statusMessage = null
        if (!eq.enabled && next.any { it != 0 }) {
            action(PrismAction.SetEqualizerEnabled(true))
        }
        action(PrismAction.SetEqualizerGains(next))
    }

    val resetFlat: () -> Unit = {
        draftGains = EqualizerDefaults.FLAT_GAINS
        statusMessage = null
        action(PrismAction.SetEqualizerGains(EqualizerDefaults.FLAT_GAINS))
    }

    LazyColumn(
        Modifier.fillMaxSize().testTag("prism_equalizer_screen"),
        contentPadding = PaddingValues(bottom = bottom),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        item("eq-title") {
            PageTitle(
                title = tr("10段EQ", "10-Band EQ"),
                subtitle = matchedPreset?.let {
                    PrismLocalization.localizeZh(prismEqualizerPresetLabel(it.name, isChinese), currentLanguage)
                } ?: tr("自定义曲线", "Custom curve"),
                back = back,
            ) {
                TextButton(
                    onClick = resetFlat,
                    enabled = !isFlat,
                    modifier = Modifier.testTag("prism_eq_reset_button"),
                ) {
                    Text(tr("重置", "Reset"))
                }
            }
        }

        // Master Enable Toggle Card
        item("eq-enable-card") {
            val subtitle = when {
                !eq.enabled -> tr("已关闭 · 原音直通", "Bypassed · Direct audio")
                headroomDb > 0 -> tr("实时生效 · 自动防削波 -${headroomDb} dB", "Active · Auto headroom -${headroomDb} dB")
                else -> tr("实时生效 · 0 dB 平直响应", "Active · 0 dB flat response")
            }
            Row(
                Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 20.dp)
                    .clip(RoundedCornerShape(18.dp))
                    .background(MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.65f))
                    .padding(horizontal = 16.dp, vertical = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(
                        tr("启用 10段EQ", "Enable 10-band EQ"),
                        fontSize = 15.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = MaterialTheme.colorScheme.onSurface,
                    )
                    Text(
                        subtitle,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                Switch(
                    checked = eq.enabled,
                    onCheckedChange = { action(PrismAction.SetEqualizerEnabled(it)) },
                    modifier = Modifier.testTag("prism_eq_enable_switch"),
                )
            }
        }

        // Interactive Smooth Bezier Frequency Response Curve Card
        item("eq-curve-card") {
            Column(
                Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 20.dp)
                    .clip(RoundedCornerShape(20.dp))
                    .background(MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.55f))
                    .padding(horizontal = 14.dp, vertical = 12.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Row(
                    Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Text(
                        tr("频率响应曲线 (31 Hz – 16 kHz)", "Frequency response (31 Hz – 16 kHz)"),
                        style = MaterialTheme.typography.labelMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    Text(
                        if (headroomDb > 0 && eq.enabled) "-${headroomDb} dB" else "0 dB",
                        style = MaterialTheme.typography.labelMedium,
                        fontFamily = FontFamily.Monospace,
                        fontWeight = FontWeight.SemiBold,
                        color = if (eq.enabled) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                EqualizerBezierCurveCanvas(
                    gains = draftGains,
                    enabled = eq.enabled,
                    animationsEnabled = animationsEnabled,
                    onScrubBand = updateBand,
                    onDraggingChanged = onDragStateChange,
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(142.dp)
                        .testTag("prism_eq_bezier_curve"),
                )
                Row(
                    Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Text("+12 dB", fontSize = 10.sp, color = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.72f))
                    Text(
                        tr("拖动曲线或下方滑块实时调音", "Drag curve or sliders to tune live"),
                        fontSize = 10.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.72f),
                    )
                    Text("-12 dB", fontSize = 10.sp, color = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.72f))
                }
            }
        }

        // 10-Band Vertical Sliders Card (responsive: equal-weight >=400dp, horizontalScroll 44dp bands on narrow screens)
        item("eq-sliders-card") {
            BoxWithConstraints(
                Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 20.dp)
                    .clip(RoundedCornerShape(20.dp))
                    .background(MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.55f))
                    .padding(horizontal = 8.dp, vertical = 14.dp)
                    .testTag("prism_eq_sliders"),
            ) {
                val wideEnough = maxWidth >= 400.dp
                val rowModifier = if (wideEnough) Modifier.fillMaxWidth()
                else Modifier.fillMaxWidth().horizontalScroll(rememberScrollState())
                Row(
                    rowModifier,
                    horizontalArrangement = if (wideEnough) Arrangement.SpaceBetween else Arrangement.spacedBy(2.dp),
                ) {
                    EqualizerDefaults.FREQUENCIES_HZ.forEachIndexed { index, hz ->
                        val gain = draftGains[index]
                        val freqLabel = prismEqualizerFrequencyLabel(hz)
                        EqualizerBandSliderColumn(
                            freqLabel = freqLabel,
                            gainDb = gain,
                            enabled = eq.enabled,
                            onGainChanged = { updateBand(index, it) },
                            onDraggingChanged = onDragStateChange,
                            modifier = if (wideEnough) Modifier.weight(1f) else Modifier.width(44.dp),
                        )
                    }
                }
            }
        }

        // Built-in + Custom Presets Section
        item("eq-presets-title") {
            SectionTitle(tr("预设方案", "Presets"))
        }
        item("eq-presets-row") {
            LazyRow(
                Modifier.fillMaxWidth().testTag("prism_eq_presets_row"),
                contentPadding = PaddingValues(horizontal = 20.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                items(allPresets, key = { (if (it.builtIn) "builtin:" else "custom:") + it.name }) { preset ->
                    val selected = matchedPreset?.name == preset.name && matchedPreset.builtIn == preset.builtIn
                    FilterChip(
                        selected = selected,
                        onClick = { applyPreset(preset) },
                        label = {
                            Text(
                                PrismLocalization.localizeZh(
                                    prismEqualizerPresetLabel(preset.name, isChinese),
                                    currentLanguage,
                                ),
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        },
                    )
                }
            }
        }

        // Save / Delete Custom Preset Row
        item("eq-custom-actions") {
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 20.dp),
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                FilledTonalButton(
                    onClick = { showSaveDialog = true },
                    modifier = Modifier.weight(1f).heightIn(min = 48.dp).testTag("prism_eq_save_preset"),
                    shape = RoundedCornerShape(14.dp),
                ) {
                    PrismGlyph(Glyph.Add, Modifier.size(16.dp), MaterialTheme.colorScheme.onSecondaryContainer)
                    Spacer(Modifier.width(6.dp))
                    Text(tr("另存为预设", "Save preset"), fontSize = 13.sp, maxLines = 1)
                }
                OutlinedButton(
                    onClick = { matchedCustom?.let { deleteTarget = it.name } },
                    enabled = matchedCustom != null,
                    modifier = Modifier.weight(1f).heightIn(min = 48.dp).testTag("prism_eq_delete_preset"),
                    shape = RoundedCornerShape(14.dp),
                    colors = ButtonDefaults.outlinedButtonColors(
                        contentColor = if (matchedCustom != null) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant,
                    ),
                ) {
                    PrismGlyph(
                        Glyph.Trash,
                        Modifier.size(15.dp),
                        if (matchedCustom != null) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.5f),
                    )
                    Spacer(Modifier.width(6.dp))
                    Text(tr("删除预设", "Delete preset"), fontSize = 13.sp, maxLines = 1)
                }
            }
        }

        // Desktop-Compatible PW-EQ1 Share Code Section
        item("eq-share-title") {
            SectionTitle(tr("跨端分享码 (PW-EQ1)", "Share code (PW-EQ1)"))
        }
        item("eq-share-card") {
            Column(
                Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 20.dp)
                    .clip(RoundedCornerShape(18.dp))
                    .background(MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.55f))
                    .padding(14.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Text(
                    tr(
                        "与 Windows PrismWave 和 iOS PrismFlow 完全互通，支持一键复制或导入 PW-EQ1 预设分享码。",
                        "100% compatible with Windows PrismWave and iOS PrismFlow PW-EQ1 preset codes.",
                    ),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Row(
                    Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    FilledTonalButton(
                        onClick = {
                            val exportName = matchedPreset?.name
                                ?: PrismLocalization.translate("自定义", "Custom", currentLanguage)
                            val shareCode = EqualizerDefaults.encodeShareCode(exportName, draftGains)
                            val clipboard = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
                            if (clipboard != null) {
                                clipboard.setPrimaryClip(ClipData.newPlainText("PrismWave EQ", shareCode))
                                statusMessage = PrismLocalization.translate(
                                    "分享码已复制到剪贴板。",
                                    "EQ share code copied.",
                                    currentLanguage,
                                )
                            } else {
                                statusMessage = PrismLocalization.translate(
                                    "无法访问剪贴板。",
                                    "Clipboard unavailable.",
                                    currentLanguage,
                                )
                            }
                        },
                        modifier = Modifier.weight(1f).heightIn(min = 48.dp).testTag("prism_eq_copy_code"),
                        shape = RoundedCornerShape(14.dp),
                    ) {
                        Text(tr("复制分享码", "Copy code"), fontSize = 13.sp, maxLines = 1)
                    }
                    Button(
                        onClick = { showImportSheet = true },
                        modifier = Modifier.weight(1f).heightIn(min = 48.dp).testTag("prism_eq_import_code"),
                        shape = RoundedCornerShape(14.dp),
                    ) {
                        Text(tr("导入分享码", "Import code"), fontSize = 13.sp, maxLines = 1)
                    }
                }
                if (!statusMessage.isNullOrBlank()) {
                    Text(
                        PrismLocalization.localizeZh(statusMessage!!, currentLanguage),
                        style = MaterialTheme.typography.labelMedium,
                        color = MaterialTheme.colorScheme.primary,
                    )
                }
            }
        }
    }

    if (showSaveDialog) {
        val existingNames = remember(allPresets) { allPresets.map { it.name.lowercase() }.toSet() }
        SaveEqualizerPresetSheet(
            existingNamesLower = existingNames,
            dismiss = { showSaveDialog = false },
            onSave = { name ->
                showSaveDialog = false
                statusMessage = PrismLocalization.translate(
                    "已保存预设「$name」。",
                    "Saved preset \"$name\".",
                    currentLanguage,
                )
                action(PrismAction.SaveEqualizerPreset(name, draftGains))
            },
        )
    }

    deleteTarget?.let { target ->
        ConfirmDialog(
            title = tr("删除预设「$target」？", "Delete preset \"$target\"?"),
            detail = tr("删除后无法恢复，但当前已应用的频段不会丢失。", "This preset will be removed. Your current slider values stay applied."),
            dismiss = { deleteTarget = null },
        ) {
            deleteTarget = null
            statusMessage = PrismLocalization.translate(
                "已删除预设「$target」。",
                "Deleted preset \"$target\".",
                currentLanguage,
            )
            action(PrismAction.DeleteEqualizerPreset(target))
        }
    }

    if (showImportSheet) {
        ImportEqualizerCodeSheet(
            dismiss = { showImportSheet = false },
            onImport = { code, parsed ->
                showImportSheet = false
                draftGains = EqualizerDefaults.normalizedGains(parsed.gains)
                statusMessage = PrismLocalization.translate(
                    "已导入「${parsed.name}」。",
                    "Imported \"${parsed.name}\".",
                    currentLanguage,
                )
                action(PrismAction.ImportEqualizerPresetCode(code))
            },
        )
    }
}

@Composable
private fun EqualizerBezierCurveCanvas(
    gains: List<Int>,
    enabled: Boolean,
    animationsEnabled: Boolean,
    onScrubBand: (Int, Int) -> Unit,
    onDraggingChanged: (Boolean) -> Unit,
    modifier: Modifier = Modifier,
) {
    val latestScrub by rememberUpdatedState(onScrubBand)
    val latestDragging by rememberUpdatedState(onDraggingChanged)
    // Keep State<Float> references and defer .value reads to draw phase so animations never recompose.
    val animatedBandStates = List(EqualizerDefaults.BAND_COUNT) { idx ->
        animateFloatAsState(
            targetValue = (gains.getOrNull(idx) ?: 0).toFloat(),
            animationSpec = tween(
                durationMillis = if (animationsEnabled) 180 else 0,
                easing = FastOutSlowInEasing,
            ),
            label = "eq_band_$idx",
        )
    }

    val curveColor = if (enabled) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.55f)
    val glowFillTop = curveColor.copy(alpha = if (enabled) 0.30f else 0.12f)
    val glowFillZero = curveColor.copy(alpha = 0.02f)
    val gridColor = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.45f)
    val baselineColor = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.45f)
    val surfaceColor = MaterialTheme.colorScheme.surface
    val dashEffect = remember { PathEffect.dashPathEffect(floatArrayOf(8f, 6f), 0f) }
    val gridLevels = remember { floatArrayOf(12f, 6f, 0f, -6f, -12f) }
    val strokePath = remember { Path() }
    val fillPath = remember { Path() }
    val points = remember { Array(EqualizerDefaults.BAND_COUNT) { Offset.Zero } }

    Canvas(
        modifier
            .clip(RoundedCornerShape(14.dp))
            .background(surfaceColor.copy(alpha = 0.55f))
            .pointerInput(Unit) {
                awaitEachGesture {
                    val down = awaitFirstDown(requireUnconsumed = false)
                    val padX = 12.dp.toPx()
                    val padY = 14.dp.toPx()
                    val slop = viewConfiguration.touchSlop
                    var scrubbing = false
                    var moved = false
                    fun applyPoint(pos: Offset) {
                        val innerW = (size.width - padX * 2).coerceAtLeast(1f)
                        val innerH = (size.height - padY * 2).coerceAtLeast(1f)
                        val band = prismEqualizerBandIndexForX(pos.x - padX, innerW)
                        val db = prismEqualizerSliderValueForY(pos.y - padY, innerH)
                        latestScrub(band, db)
                    }
                    try {
                        while (true) {
                            val event = awaitPointerEvent()
                            val change = event.changes.firstOrNull { it.id == down.id } ?: break
                            if (!change.pressed) {
                                if (!scrubbing && !moved && !change.isConsumed) {
                                    change.consume()
                                    applyPoint(change.position)
                                }
                                break
                            }
                            if (scrubbing) {
                                change.consume()
                                applyPoint(change.position)
                            } else {
                                val delta = change.position - down.position
                                if (abs(delta.x) > slop || abs(delta.y) > slop) {
                                    moved = true
                                    // Yield predominantly vertical scrolls to LazyColumn; capture horizontal/diagonal curve scrubs.
                                    if (abs(delta.x) >= abs(delta.y) * 0.6f) {
                                        scrubbing = true
                                        latestDragging(true)
                                        change.consume()
                                        applyPoint(change.position)
                                    } else {
                                        break
                                    }
                                }
                            }
                        }
                    } finally {
                        if (scrubbing) latestDragging(false)
                    }
                }
            },
    ) {
        val padX = 12.dp.toPx()
        val padY = 14.dp.toPx()
        val innerW = (size.width - padX * 2).coerceAtLeast(1f)
        val innerH = (size.height - padY * 2).coerceAtLeast(1f)
        val zeroY = padY + innerH * 0.5f

        for (db in gridLevels) {
            val y = padY + innerH * (1f - (db + 12f) / 24f)
            drawLine(
                color = if (db == 0f) baselineColor else gridColor,
                start = Offset(padX, y),
                end = Offset(size.width - padX, y),
                strokeWidth = if (db == 0f) 1.4.dp.toPx() else 0.75.dp.toPx(),
                pathEffect = if (db == 0f) null else dashEffect,
            )
        }

        for (i in 0 until EqualizerDefaults.BAND_COUNT) {
            val x = padX + innerW * (i.toFloat() / (EqualizerDefaults.BAND_COUNT - 1))
            val y = padY + innerH * (1f - (animatedBandStates[i].value + 12f) / 24f)
            points[i] = Offset(x, y)
            drawLine(
                color = gridColor.copy(alpha = 0.45f),
                start = Offset(x, padY),
                end = Offset(x, size.height - padY),
                strokeWidth = 0.7.dp.toPx(),
            )
        }

        strokePath.reset()
        strokePath.moveTo(points[0].x, points[0].y)
        for (i in 0 until points.lastIndex) {
            val p0 = points[maxOf(0, i - 1)]
            val p1 = points[i]
            val p2 = points[i + 1]
            val p3 = points[minOf(points.lastIndex, i + 2)]
            val c1x = p1.x + (p2.x - p0.x) / 6f
            val c1y = (p1.y + (p2.y - p0.y) / 6f).coerceIn(padY - 4f, size.height - padY + 4f)
            val c2x = p2.x - (p3.x - p1.x) / 6f
            val c2y = (p2.y - (p3.y - p1.y) / 6f).coerceIn(padY - 4f, size.height - padY + 4f)
            strokePath.cubicTo(c1x, c1y, c2x, c2y, p2.x, p2.y)
        }

        fillPath.reset()
        fillPath.addPath(strokePath)
        fillPath.lineTo(points[points.lastIndex].x, zeroY)
        fillPath.lineTo(points[0].x, zeroY)
        fillPath.close()
        drawPath(
            path = fillPath,
            brush = Brush.verticalGradient(
                0f to glowFillTop,
                0.5f to glowFillZero,
                1f to glowFillTop,
                startY = padY,
                endY = size.height - padY,
            ),
        )

        drawPath(
            path = strokePath,
            color = curveColor,
            style = Stroke(width = 2.6.dp.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round),
        )

        val outerRadius = 4.2.dp.toPx()
        val innerRadius = 2.0.dp.toPx()
        for (pt in points) {
            drawCircle(color = curveColor, radius = outerRadius, center = pt)
            drawCircle(color = surfaceColor, radius = innerRadius, center = pt)
        }
    }
}

@Composable
private fun EqualizerBandSliderColumn(
    freqLabel: String,
    gainDb: Int,
    enabled: Boolean,
    onGainChanged: (Int) -> Unit,
    onDraggingChanged: (Boolean) -> Unit,
    modifier: Modifier = Modifier,
) {
    val latestChange by rememberUpdatedState(onGainChanged)
    val latestDragging by rememberUpdatedState(onDraggingChanged)
    val gainText = prismEqualizerFormatGain(gainDb)
    val activeColor = if (enabled) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.5f)
    val trackColor = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.65f)
    val knobSurface = MaterialTheme.colorScheme.surface
    val semanticLabel = "$freqLabel Hz"

    Column(
        modifier
            .semantics(mergeDescendants = true) {
                contentDescription = semanticLabel
                stateDescription = "$gainText dB"
            },
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Text(
            gainText,
            fontSize = 10.sp,
            fontFamily = FontFamily.Monospace,
            fontWeight = if (gainDb != 0) FontWeight.Bold else FontWeight.Normal,
            color = if (gainDb != 0 && enabled) activeColor else MaterialTheme.colorScheme.onSurfaceVariant,
            maxLines = 1,
            textAlign = TextAlign.Center,
        )

        Canvas(
            Modifier
                .fillMaxWidth()
                .height(156.dp)
                .pointerInput(freqLabel) {
                    val padY = 10.dp.toPx()
                    val slop = viewConfiguration.touchSlop
                    var lastTapUptime = 0L
                    awaitEachGesture {
                        val down = awaitFirstDown(requireUnconsumed = false)
                        var dragging = false
                        var moved = false
                        fun applyY(y: Float) {
                            val trackH = (size.height - padY * 2f).coerceAtLeast(1f)
                            latestChange(prismEqualizerSliderValueForY(y - padY, trackH))
                        }
                        try {
                            while (true) {
                                val event = awaitPointerEvent()
                                val change = event.changes.firstOrNull { it.id == down.id } ?: break
                                if (!change.pressed) {
                                    if (!dragging && !moved && !change.isConsumed) {
                                        change.consume()
                                        val now = change.uptimeMillis
                                        if (lastTapUptime > 0L && now - lastTapUptime <= 280L) {
                                            lastTapUptime = 0L
                                            latestChange(0)
                                        } else {
                                            lastTapUptime = now
                                            applyY(change.position.y)
                                        }
                                    }
                                    break
                                }
                                if (dragging) {
                                    change.consume()
                                    applyY(change.position.y)
                                } else {
                                    val delta = change.position - down.position
                                    if (abs(delta.y) > slop || abs(delta.x) > slop) {
                                        moved = true
                                        if (abs(delta.y) >= abs(delta.x)) {
                                            dragging = true
                                            latestDragging(true)
                                            change.consume()
                                            applyY(change.position.y)
                                        } else {
                                            break
                                        }
                                    }
                                }
                            }
                        } finally {
                            if (dragging) latestDragging(false)
                        }
                    }
                },
        ) {
            val centerX = size.width * 0.5f
            val padY = 10.dp.toPx()
            val trackH = (size.height - padY * 2).coerceAtLeast(1f)
            val trackW = 4.dp.toPx()
            val zeroY = padY + trackH * 0.5f
            val norm = (gainDb - EqualizerDefaults.MIN_GAIN_DB).toFloat() /
                (EqualizerDefaults.MAX_GAIN_DB - EqualizerDefaults.MIN_GAIN_DB)
            val thumbY = padY + trackH * (1f - norm)

            // Full track background
            drawRoundRect(
                color = trackColor,
                topLeft = Offset(centerX - trackW / 2f, padY),
                size = Size(trackW, trackH),
                cornerRadius = CornerRadius(trackW / 2f),
            )

            // Center 0 dB detent mark
            drawLine(
                color = trackColor,
                start = Offset(centerX - 6.dp.toPx(), zeroY),
                end = Offset(centerX + 6.dp.toPx(), zeroY),
                strokeWidth = 1.2.dp.toPx(),
                cap = StrokeCap.Round,
            )

            // Active fill from 0 dB center line to thumb
            val fillTop = minOf(zeroY, thumbY)
            val fillBottom = maxOf(zeroY, thumbY)
            if (fillBottom - fillTop > 0.5f) {
                drawRoundRect(
                    color = activeColor,
                    topLeft = Offset(centerX - trackW / 2f, fillTop),
                    size = Size(trackW, fillBottom - fillTop),
                    cornerRadius = CornerRadius(trackW / 2f),
                )
            }

            // Circular thumb knob
            val thumbRadius = 7.5.dp.toPx()
            drawCircle(color = activeColor, radius = thumbRadius, center = Offset(centerX, thumbY))
            drawCircle(color = knobSurface, radius = thumbRadius * 0.42f, center = Offset(centerX, thumbY))
        }

        Text(
            freqLabel,
            fontSize = 10.sp,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            maxLines = 1,
            textAlign = TextAlign.Center,
        )
    }
}

@Composable
private fun SaveEqualizerPresetSheet(
    existingNamesLower: Set<String>,
    dismiss: () -> Unit,
    onSave: (String) -> Unit,
) {
    var text by rememberSaveable { mutableStateOf("") }
    val trimmed = text.trim()
    val duplicate = trimmed.isNotEmpty() && trimmed.lowercase() in existingNamesLower
    val valid = EqualizerDefaults.isValidPresetName(trimmed) && !duplicate

    PrismSimpleSheet(tr("另存为预设", "Save preset"), dismiss) {
        OutlinedTextField(
            value = text,
            onValueChange = { text = it.take(EqualizerDefaults.MAX_NAME_LENGTH) },
            singleLine = true,
            isError = duplicate,
            label = { Text(tr("预设名称（最多 24 字）", "Preset name (max 24 chars)")) },
            supportingText = if (duplicate) {
                { Text(tr("名称已存在，请换一个名称。", "Name already exists. Choose a unique name.")) }
            } else null,
            shape = RoundedCornerShape(14.dp),
            modifier = Modifier.fillMaxWidth().padding(horizontal = 22.dp, vertical = 6.dp),
        )
        PanelActions(tr("保存", "Save"), dismiss, enabled = valid) {
            if (valid) onSave(trimmed)
        }
    }
}

@Composable
private fun ImportEqualizerCodeSheet(
    dismiss: () -> Unit,
    onImport: (String, EqualizerPresetUi) -> Unit,
) {
    val context = LocalContext.current
    var codeText by rememberSaveable { mutableStateOf("") }
    val parsed = remember(codeText) { EqualizerDefaults.parseShareCode(codeText) }
    val hasInput = codeText.trim().isNotEmpty()

    PrismSimpleSheet(tr("导入 PW-EQ1 分享码", "Import PW-EQ1 code"), dismiss) {
        Column(
            Modifier.fillMaxWidth().padding(horizontal = 22.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Row(
                Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Text(
                    tr("粘贴以 PW-EQ1: 开头的分享码", "Paste code starting with PW-EQ1:"),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                TextButton(
                    onClick = {
                        val clip = runCatching {
                            val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
                            cm?.primaryClip?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.coerceToText(context)?.toString()?.trim()
                        }.getOrNull()
                        if (!clip.isNullOrEmpty()) codeText = clip
                    },
                ) {
                    Text(tr("粘贴剪贴板", "Paste"), fontSize = 13.sp)
                }
            }
            OutlinedTextField(
                value = codeText,
                onValueChange = { codeText = it.take(EqualizerDefaults.MAX_SHARE_CODE_LENGTH) },
                placeholder = {
                    Text(
                        "PW-EQ1:{\"Name\":\"...\",\"Gains\":[0,0,...]}",
                        fontFamily = FontFamily.Monospace,
                        fontSize = 12.sp,
                    )
                },
                textStyle = TextStyle(
                    fontFamily = FontFamily.Monospace,
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurface,
                ),
                isError = hasInput && parsed == null,
                minLines = 3,
                maxLines = 5,
                shape = RoundedCornerShape(14.dp),
                modifier = Modifier.fillMaxWidth(),
            )
            when {
                parsed != null -> Text(
                    tr(
                        "已识别预设「${parsed.name}」· 增益 ${parsed.gains.joinToString(",")}",
                        "Detected \"${parsed.name}\" · Gains ${parsed.gains.joinToString(",")}",
                    ),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.primary,
                )
                hasInput -> Text(
                    tr("分享码格式无效，需符合 PW-EQ1:{\"Name\":\"...\",\"Gains\":[10 个 -12..12 整数]}。", "Invalid EQ code format."),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.error,
                )
            }
        }
        PanelActions(tr("导入并应用", "Import & Apply"), dismiss, enabled = parsed != null) {
            parsed?.let { onImport(codeText.trim(), it) }
        }
    }
}
