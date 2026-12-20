package io.github.shanbei2033.prismwave.nativeapp.ui

import android.graphics.Bitmap
import androidx.compose.foundation.Image
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CancellationException

/** Activity-owned callbacks, composed under the same theme as the player.
 * A replacement is a new destination: an old sheet finishing dismissal cannot close it.
 */
internal class PrismPanelHost {
    private class Page(val render: @Composable (dismiss: () -> Unit) -> Unit)
    private var current by mutableStateOf<Page?>(null)
    val visible get() = current != null

    fun show(content: @Composable (dismiss: () -> Unit) -> Unit) {
        current = Page(content)
    }

    fun confirm(title: String, message: String, label: String, onConfirm: () -> Unit) {
        show { dismiss ->
            PrismConfirmSheet(title, message, label, dismiss) {
                dismiss()
                onConfirm()
            }
        }
    }

    @Composable
    fun Render() {
        val page = current ?: return
        key(page) {
            page.render { if (current === page) current = null }
        }
    }
}

@Composable
internal fun PanelDescription(text: String) {
    Text(text, modifier = Modifier.padding(horizontal = 22.dp, vertical = 6.dp),
        style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
}

@Composable
internal fun PanelActions(label: String, dismiss: () -> Unit, enabled: Boolean = true, submit: () -> Unit) {
    Row(Modifier.fillMaxWidth().padding(horizontal = 22.dp, vertical = 10.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        FilledTonalButton(onClick = dismiss, modifier = Modifier.weight(1f).heightIn(min = 48.dp)) {
            Text(tr("取消", "Cancel"))
        }
        Button(onClick = submit, enabled = enabled, modifier = Modifier.weight(1.35f).heightIn(min = 48.dp)) {
            Text(label)
        }
    }
}

@Composable
internal fun PrismConfirmSheet(title: String, detail: String, label: String, dismiss: () -> Unit, confirm: () -> Unit) {
    PrismSimpleSheet(title, dismiss) {
        PanelDescription(detail)
        PanelActions(label, dismiss, submit = confirm)
    }
}

@Composable
internal fun PrismTextEditor(
    title: String, label: String, initial: String, limit: Int, dismiss: () -> Unit, submit: (String) -> Unit,
) {
    var text by rememberSaveable(initial) { mutableStateOf(initial) }
    val trimmed = text.trim()
    val valid = trimmed.isNotEmpty() && trimmed.length <= limit && trimmed.none { it.isISOControl() }
    var saved by remember { mutableStateOf(false) }
    val save: () -> Unit = {
        if (valid && !saved) {
            saved = true
            submit(trimmed)
        }
    }
    PrismSimpleSheet(title, dismiss) {
        OutlinedTextField(
            value = text, onValueChange = { text = it.take(limit) }, singleLine = true,
            label = { Text(label) }, shape = RoundedCornerShape(16.dp),
            modifier = Modifier.fillMaxWidth().padding(horizontal = 22.dp, vertical = 6.dp),
            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done),
            keyboardActions = KeyboardActions(onDone = { save() }),
        )
        PanelActions(tr("保存", "Save"), dismiss, valid, save)
    }
}

internal data class CoverPreview(
    val album: String,
    val credit: String,
    val path: String,
    val image: Bitmap,
    val artistName: String = "",
    val albumName: String = "",
)

/** This sheet owns the lookup job. A dismissed picker never reappears after an HTTP callback. */
@Composable
internal fun PrismOnlineCovers(
    title: String,
    dismiss: () -> Unit,
    fetch: suspend (publish: (CoverPreview) -> Unit) -> Boolean,
    choose: (CoverPreview) -> Unit,
) {
    var attempt by remember { mutableIntStateOf(0) }
    val previews = remember(attempt) { mutableStateListOf<CoverPreview>() }
    DisposableEffect(previews) {
        onDispose {
            previews.forEach { if (!it.image.isRecycled) it.image.recycle() }
        }
    }
    var loading by remember(attempt) { mutableStateOf(true) }
    var available by remember(attempt) { mutableStateOf(false) }
    var selected by remember { mutableStateOf(false) }
    LaunchedEffect(attempt) {
        available = try {
            fetch { previews.add(it) }
        } catch (cancel: CancellationException) {
            throw cancel
        } catch (_: Exception) {
            false
        }
        loading = false
    }
    PrismSimpleSheet(tr("选择在线封面", "Choose online artwork"), dismiss) {
        PanelDescription(title)
        previews.forEach { item ->
            Row(Modifier.fillMaxWidth().padding(horizontal = 14.dp).clip(RoundedCornerShape(16.dp))
                .clickable(enabled = !selected, role = Role.Button) {
                    if (!selected) {
                        selected = true
                        dismiss()
                        choose(item)
                    }
                }.padding(8.dp), verticalAlignment = Alignment.CenterVertically) {
                val bitmap = remember(item.image) { item.image.asImageBitmap() }
                Image(bitmap, contentDescription = null,
                    modifier = Modifier.size(84.dp).clip(RoundedCornerShape(13.dp)), contentScale = ContentScale.Crop)
                Column(Modifier.weight(1f).padding(horizontal = 12.dp)) {
                    Text(item.album, style = MaterialTheme.typography.titleMedium, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    Text(item.credit, style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 2, overflow = TextOverflow.Ellipsis)
                }
                PrismGlyph(Glyph.Arrow, Modifier.size(18.dp), MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        if (loading) {
            Row(Modifier.padding(horizontal = 22.dp, vertical = 14.dp), verticalAlignment = Alignment.CenterVertically) {
                CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                Spacer(Modifier.width(12.dp))
                Text(tr("正在查找封面…", "Finding artwork…"))
            }
        } else {
            if (previews.isEmpty()) {
                PanelDescription(if (available) tr("没有找到匹配的封面。", "No matching artwork.")
                    else tr("暂时无法加载封面，请检查网络后重试。", "Artwork unavailable. Check your connection and try again."))
            }
            OptionRow(Glyph.Refresh, tr("重新查找", "Search again")) { attempt++ }
        }
    }
}
