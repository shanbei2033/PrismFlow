package io.github.shanbei2033.prismwave.nativeapp.ui

import android.content.ClipboardManager
import android.content.Context
import android.graphics.Bitmap
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

private val NetEaseBrandRed = Color(0xFFE62E2D)
private val VipGoldBg = Color(0xFFF6C967)
private val VipGoldInk = Color(0xFF3D2600)
private val StatusGreen = Color(0xFF34C759)
private val StatusAmber = Color(0xFFFF9F0A)

internal fun prismNetEaseStatusText(account: NetEaseAccountUiState, chinese: Boolean): String {
    val custom = account.qrStatusText?.trim().orEmpty()
    val err = account.errorMessage?.trim().orEmpty()
    return when (account.status) {
        NetEaseAccountStatus.QrLoading -> if (chinese) "正在生成二维码…" else "Generating QR code…"
        NetEaseAccountStatus.WaitingForScan ->
            custom.ifEmpty { if (chinese) "等待扫码" else "Waiting for scan" }
        NetEaseAccountStatus.Scanned ->
            custom.ifEmpty { if (chinese) "已扫码请确认" else "Scanned — confirm in NetEase app" }
        NetEaseAccountStatus.Expired ->
            custom.ifEmpty { if (chinese) "已过期点击刷新" else "Expired — tap Refresh" }
        NetEaseAccountStatus.Authenticated ->
            if (chinese) "登录成功" else "Signed in"
        NetEaseAccountStatus.Error ->
            err.ifEmpty { custom.ifEmpty { if (chinese) "连接失败，请重试" else "Connection failed — retry" } }
        NetEaseAccountStatus.SignedOut ->
            if (chinese) "等待扫码" else "Waiting for scan"
    }
}

@Composable
internal fun NetEaseAccountSettingsCard(
    account: NetEaseAccountUiState,
    action: (PrismAction) -> Unit,
    onOpenLogin: () -> Unit,
    modifier: Modifier = Modifier,
) {
    var confirmSignOut by remember { mutableStateOf(false) }
    val surfaceFill = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.65f)
    Column(
        modifier
            .fillMaxWidth()
            .padding(horizontal = 20.dp)
            .clip(RoundedCornerShape(18.dp))
            .background(surfaceFill)
            .testTag("prism_netease_settings_card"),
    ) {
        if (account.isAuthenticated) {
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 14.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                PrismArtwork(
                    uri = account.avatarUrl,
                    modifier = Modifier.size(46.dp),
                    radius = 23.dp,
                    variant = account.nickname.hashCode(),
                )
                Spacer(Modifier.width(12.dp))
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        Text(
                            account.nickname.ifBlank { tr("网易云用户", "NetEase User") },
                            fontSize = 15.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = MaterialTheme.colorScheme.onSurface,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f, fill = false),
                        )
                        if (account.isVip) {
                            Box(
                                Modifier
                                    .clip(RoundedCornerShape(50))
                                    .background(VipGoldBg)
                                    .padding(horizontal = 8.dp, vertical = 2.dp),
                            ) {
                                Text(
                                    tr("黑胶 VIP · 优先直连", "VIP · Priority"),
                                    fontSize = 11.sp,
                                    fontWeight = FontWeight.Bold,
                                    color = VipGoldInk,
                                    maxLines = 1,
                                )
                            }
                        } else {
                            Box(
                                Modifier
                                    .clip(RoundedCornerShape(50))
                                    .background(MaterialTheme.colorScheme.primaryContainer)
                                    .padding(horizontal = 8.dp, vertical = 2.dp),
                            ) {
                                Text(
                                    tr("已连接", "Connected"),
                                    fontSize = 11.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    color = MaterialTheme.colorScheme.onPrimaryContainer,
                                    maxLines = 1,
                                )
                            }
                        }
                    }
                    Text(
                        if (account.isVip) {
                            tr("已启用网易云黑胶 VIP 官方完整音源优先直连", "Official NetEase VIP lossless & high-bitrate streaming active")
                        } else {
                            tr("已登录普通网易云账号，付费曲目将自动切往多平台完整音源", "Connected — VIP tracks automatically fall back to full multi-platform streams")
                        },
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
            HorizontalDivider(
                Modifier.padding(horizontal = 16.dp),
                color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.55f),
            )
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 10.dp),
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                FilledTonalButton(
                    onClick = { action(PrismAction.RefreshNetEaseAccount) },
                    enabled = !account.refreshing,
                    modifier = Modifier.weight(1f).heightIn(min = 48.dp),
                    shape = RoundedCornerShape(12.dp),
                ) {
                    if (account.refreshing) {
                        CircularProgressIndicator(Modifier.size(15.dp), strokeWidth = 2.dp)
                        Spacer(Modifier.width(6.dp))
                        Text(tr("刷新中…", "Refreshing…"), fontSize = 13.sp, maxLines = 1)
                    } else {
                        PrismGlyph(Glyph.Refresh, Modifier.size(15.dp), MaterialTheme.colorScheme.onSecondaryContainer)
                        Spacer(Modifier.width(6.dp))
                        Text(tr("刷新状态", "Refresh"), fontSize = 13.sp, maxLines = 1)
                    }
                }
                OutlinedButton(
                    onClick = { confirmSignOut = true },
                    modifier = Modifier.weight(1f).heightIn(min = 48.dp),
                    shape = RoundedCornerShape(12.dp),
                    colors = ButtonDefaults.outlinedButtonColors(contentColor = MaterialTheme.colorScheme.error),
                ) {
                    Text(tr("退出登录", "Sign Out"), fontSize = 13.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
                }
            }
        } else {
            Row(
                Modifier
                    .fillMaxWidth()
                    .clickable(role = Role.Button, onClick = onOpenLogin)
                    .padding(horizontal = 16.dp, vertical = 14.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Box(
                    Modifier
                        .size(42.dp)
                        .clip(RoundedCornerShape(12.dp))
                        .background(NetEaseBrandRed.copy(alpha = 0.14f)),
                    contentAlignment = Alignment.Center,
                ) {
                    PrismGlyph(Glyph.QrCode, Modifier.size(21.dp), NetEaseBrandRed)
                }
                Spacer(Modifier.width(12.dp))
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(
                        tr("登录网易云音乐账号", "Sign in to NetEase Cloud Music"),
                        fontSize = 15.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = MaterialTheme.colorScheme.onSurface,
                    )
                    Text(
                        tr("支持扫码 / Cookie 绑定，黑胶 VIP 优先直连官方完整无损音源", "QR code or Cookie sign-in — unlocks official VIP priority streaming"),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                Spacer(Modifier.width(6.dp))
                PrismGlyph(Glyph.Arrow, Modifier.size(17.dp), MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
    if (confirmSignOut) {
        ConfirmDialog(
            title = tr("退出网易云音乐账号？", "Sign out of NetEase Cloud Music?"),
            detail = tr("退出后将清除本机保存的登录凭证，仍可使用公开多平台音源。", "Removes saved local credentials. Public multi-platform sources remain available."),
            dismiss = { confirmSignOut = false },
        ) {
            confirmSignOut = false
            action(PrismAction.SignOutNetEase)
        }
    }
}

@Composable
internal fun PrismNetEaseLoginSheet(
    account: NetEaseAccountUiState,
    action: (PrismAction) -> Unit,
    dismiss: () -> Unit,
) {
    var selectedTab by rememberSaveable { mutableIntStateOf(0) } // 0 = QR, 1 = Cookie
    var cookieInput by rememberSaveable { mutableStateOf("") }
    val context = LocalContext.current
    val latestAction by rememberUpdatedState(action)
    val latestDismiss by rememberUpdatedState(dismiss)
    val latestAuthenticated by rememberUpdatedState(account.isAuthenticated)
    val currentLanguage = LocalPrismLanguage.current
    val isChinese = LocalPrismChinese.current

    // Auto-dismiss as soon as authentication succeeds.
    LaunchedEffect(account.isAuthenticated) {
        if (account.isAuthenticated) {
            latestDismiss()
        }
    }

    // Start/stop QR polling cleanly on tab changes.
    LaunchedEffect(selectedTab) {
        if (selectedTab == 0 && !latestAuthenticated) {
            latestAction(PrismAction.StartNetEaseQrLogin)
        } else if (selectedTab == 1) {
            latestAction(PrismAction.CancelNetEaseQrLogin)
        }
    }

    // Always stop QR polling when the sheet leaves composition (unless authenticated).
    DisposableEffect(Unit) {
        onDispose {
            if (!latestAuthenticated) {
                latestAction(PrismAction.CancelNetEaseQrLogin)
            }
        }
    }

    // Render crisp QR bitmap off the main thread whenever qrUrl updates; retain last bitmap for Expired dim state.
    var lastQrBitmap by remember { mutableStateOf<Bitmap?>(null) }
    val qrBitmap by produceState<Bitmap?>(initialValue = null, key1 = account.qrUrl) {
        val url = account.qrUrl?.takeIf { it.isNotBlank() }
        val rendered = if (url == null) null else withContext(Dispatchers.Default) {
            PrismQrCodeEncoder.renderBitmap(url, targetSizePx = 560, quietZoneModules = 4)
        }
        if (rendered != null) lastQrBitmap = rendered
        value = rendered
    }
    LaunchedEffect(account.status) {
        if (account.status == NetEaseAccountStatus.SignedOut) lastQrBitmap = null
    }

    PrismSimpleSheet(
        title = tr("网易云音乐登录", "NetEase Sign In"),
        dismiss = dismiss,
    ) {
        Column(
            Modifier
                .fillMaxWidth()
                .padding(horizontal = 20.dp)
                .testTag("prism_netease_login_sheet"),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            // Header hero
            Row(
                Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Box(
                    Modifier
                        .size(46.dp)
                        .clip(RoundedCornerShape(14.dp))
                        .background(NetEaseBrandRed.copy(alpha = 0.14f)),
                    contentAlignment = Alignment.Center,
                ) {
                    PrismGlyph(Glyph.Music, Modifier.size(22.dp), NetEaseBrandRed)
                }
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(
                        tr("连接网易云音乐账号", "Connect NetEase Cloud Music"),
                        fontSize = 16.sp,
                        fontWeight = FontWeight.Bold,
                        color = MaterialTheme.colorScheme.onSurface,
                    )
                    Text(
                        tr("黑胶 VIP 账号优先直连官方无损 / 极高音质完整曲目", "VIP accounts stream full official lossless & high-bitrate tracks first"),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }

            // Segmented mode switcher: QR Code vs Cookie / MUSIC_U
            Row(
                Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(14.dp))
                    .background(MaterialTheme.colorScheme.surfaceVariant)
                    .padding(4.dp),
                horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                listOf(
                    0 to tr("扫码登录", "QR Code"),
                    1 to tr("Cookie / MUSIC_U", "Cookie / MUSIC_U"),
                ).forEach { (tabIdx, label) ->
                    val active = selectedTab == tabIdx
                    Box(
                        Modifier
                            .weight(1f)
                            .heightIn(min = 48.dp)
                            .clip(RoundedCornerShape(11.dp))
                            .background(if (active) MaterialTheme.colorScheme.surface else Color.Transparent)
                            .clickable(role = Role.Tab) { selectedTab = tabIdx }
                            .padding(vertical = 10.dp)
                            .testTag(if (tabIdx == 0) "prism_netease_tab_qr" else "prism_netease_tab_cookie"),
                        contentAlignment = Alignment.Center,
                    ) {
                        Text(
                            label,
                            fontSize = 13.sp,
                            fontWeight = if (active) FontWeight.SemiBold else FontWeight.Medium,
                            color = if (active) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 1,
                        )
                    }
                }
            }

            if (selectedTab == 0) {
                // QR Code Login Tab
                Column(
                    Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(20.dp))
                        .background(MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.55f))
                        .padding(18.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    val expired = account.status == NetEaseAccountStatus.Expired
                    val displayBitmap = qrBitmap ?: if (expired) lastQrBitmap else null
                    val loading = account.status == NetEaseAccountStatus.QrLoading ||
                        (displayBitmap == null && account.status != NetEaseAccountStatus.Error && !expired)
                    Box(
                        Modifier
                            .size(220.dp)
                            .clip(RoundedCornerShape(20.dp))
                            .background(Color.White)
                            .border(1.dp, MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.45f), RoundedCornerShape(20.dp))
                            .testTag("prism_netease_qr_box"),
                        contentAlignment = Alignment.Center,
                    ) {
                        when {
                            displayBitmap != null -> {
                                Image(
                                    bitmap = remember(displayBitmap) { displayBitmap.asImageBitmap() },
                                    contentDescription = tr("网易云音乐登录二维码", "NetEase login QR code"),
                                    modifier = Modifier
                                        .fillMaxSize()
                                        .padding(10.dp)
                                        .alpha(if (expired) 0.22f else 1f),
                                    contentScale = ContentScale.Fit,
                                    filterQuality = FilterQuality.None,
                                )
                            }
                            loading -> {
                                CircularProgressIndicator(
                                    Modifier.size(28.dp),
                                    strokeWidth = 2.5.dp,
                                    color = MaterialTheme.colorScheme.primary,
                                )
                            }
                            !expired -> {
                                Column(
                                    Modifier.padding(16.dp),
                                    horizontalAlignment = Alignment.CenterHorizontally,
                                    verticalArrangement = Arrangement.spacedBy(8.dp),
                                ) {
                                    PrismGlyph(Glyph.QrCode, Modifier.size(36.dp), Color(0xFF7A7D8C))
                                    Text(
                                        account.errorMessage?.takeIf { it.isNotBlank() }
                                            ?: tr("二维码加载失败", "Couldn't load QR code"),
                                        fontSize = 12.sp,
                                        color = Color(0xFF555866),
                                        textAlign = TextAlign.Center,
                                    )
                                }
                            }
                        }

                        if (expired) {
                            FilledTonalButton(
                                onClick = { action(PrismAction.StartNetEaseQrLogin) },
                                colors = ButtonDefaults.filledTonalButtonColors(
                                    containerColor = Color(0xDD14161F),
                                    contentColor = Color.White,
                                ),
                                shape = RoundedCornerShape(50),
                            ) {
                                PrismGlyph(Glyph.Refresh, Modifier.size(15.dp), Color.White)
                                Spacer(Modifier.width(6.dp))
                                Text(tr("刷新二维码", "Refresh QR"), fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
                            }
                        }
                    }

                    // Live poll status pill
                    val statusColor = when (account.status) {
                        NetEaseAccountStatus.Scanned, NetEaseAccountStatus.Authenticated -> StatusGreen
                        NetEaseAccountStatus.Expired, NetEaseAccountStatus.Error -> StatusAmber
                        else -> MaterialTheme.colorScheme.primary
                    }
                    Row(
                        Modifier
                            .clip(RoundedCornerShape(50))
                            .background(MaterialTheme.colorScheme.surface)
                            .padding(horizontal = 14.dp, vertical = 7.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Box(Modifier.size(8.dp).clip(CircleShape).background(statusColor))
                        Text(
                            PrismLocalization.localizeZh(
                                prismNetEaseStatusText(account, isChinese),
                                currentLanguage,
                            ),
                            fontSize = 13.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = MaterialTheme.colorScheme.onSurface,
                            maxLines = 2,
                        )
                    }

                    Text(
                        tr("打开网易云音乐 App 扫一扫上方二维码并确认登录。", "Open the NetEase Cloud Music app and scan the QR code above to sign in."),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        textAlign = TextAlign.Center,
                    )

                    FilledTonalButton(
                        onClick = { action(PrismAction.StartNetEaseQrLogin) },
                        enabled = account.status != NetEaseAccountStatus.QrLoading,
                        modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp).testTag("prism_netease_qr_refresh"),
                        shape = RoundedCornerShape(14.dp),
                    ) {
                        PrismGlyph(Glyph.Refresh, Modifier.size(16.dp), MaterialTheme.colorScheme.onSecondaryContainer)
                        Spacer(Modifier.width(8.dp))
                        Text(tr("刷新二维码", "Refresh QR code"), fontWeight = FontWeight.SemiBold)
                    }
                }
            } else {
                // Cookie / MUSIC_U Paste Tab
                Column(
                    Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(20.dp))
                        .background(MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.55f))
                        .padding(16.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Row(
                        Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        Text(
                            tr("粘贴完整 Cookie 或 MUSIC_U", "Paste Cookie header or MUSIC_U"),
                            fontSize = 14.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = MaterialTheme.colorScheme.onSurface,
                        )
                        TextButton(
                            onClick = {
                                val pasted = runCatching {
                                    val clipboard = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
                                    clipboard?.primaryClip?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.coerceToText(context)?.toString()?.trim()
                                }.getOrNull()
                                if (!pasted.isNullOrEmpty()) cookieInput = pasted
                            },
                        ) {
                            Text(tr("从剪贴板粘贴", "Paste"), fontSize = 13.sp)
                        }
                    }

                    OutlinedTextField(
                        value = cookieInput,
                        onValueChange = { cookieInput = it },
                        placeholder = {
                            Text(
                                "MUSIC_U=...",
                                fontFamily = FontFamily.Monospace,
                                fontSize = 13.sp,
                            )
                        },
                        textStyle = TextStyle(
                            fontFamily = FontFamily.Monospace,
                            fontSize = 13.sp,
                            color = MaterialTheme.colorScheme.onSurface,
                        ),
                        minLines = 4,
                        maxLines = 6,
                        shape = RoundedCornerShape(14.dp),
                        modifier = Modifier.fillMaxWidth().testTag("prism_netease_cookie_input"),
                        colors = OutlinedTextFieldDefaults.colors(
                            focusedContainerColor = MaterialTheme.colorScheme.surface,
                            unfocusedContainerColor = MaterialTheme.colorScheme.surface,
                            focusedBorderColor = MaterialTheme.colorScheme.primary,
                            unfocusedBorderColor = MaterialTheme.colorScheme.outlineVariant,
                        ),
                    )

                    if (!account.errorMessage.isNullOrBlank()) {
                        Text(
                            account.errorMessage,
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.error,
                        )
                    }

                    val trimmedCookie = cookieInput.trim()
                    Button(
                        onClick = {
                            if (trimmedCookie.isNotEmpty()) {
                                action(PrismAction.LoginNetEaseCookie(trimmedCookie))
                            }
                        },
                        enabled = trimmedCookie.isNotEmpty() && !account.submittingCookie,
                        modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp).testTag("prism_netease_cookie_submit"),
                        shape = RoundedCornerShape(14.dp),
                    ) {
                        if (account.submittingCookie) {
                            CircularProgressIndicator(
                                Modifier.size(16.dp),
                                strokeWidth = 2.dp,
                                color = MaterialTheme.colorScheme.onPrimary,
                            )
                            Spacer(Modifier.width(8.dp))
                            Text(tr("正在验证…", "Verifying…"), fontWeight = FontWeight.SemiBold)
                        } else {
                            Text(tr("验证并绑定账号", "Verify & Connect"), fontWeight = FontWeight.SemiBold)
                        }
                    }
                }
            }

            // Local privacy note
            Box(
                Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(14.dp))
                    .background(MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.45f))
                    .padding(12.dp),
            ) {
                Text(
                    tr(
                        "登录凭证仅保存在本机应用私有存储中，仅用于直连网易云官方接口获取完整音源，不会上传至任何第三方服务器。",
                        "Credentials are stored solely in private app storage on this device and sent only to NetEase's official API.",
                    ),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
    }
}
