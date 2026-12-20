package io.github.shanbei2033.prismwave.nativeapp.ui

import android.animation.ValueAnimator
import android.database.ContentObserver
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.remember
import androidx.compose.ui.platform.LocalContext
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.callbackFlow
import kotlinx.coroutines.flow.distinctUntilChanged

internal fun observeSystemAnimationSetting(
    readEnabled: () -> Boolean,
    registerObserver: (onChange: () -> Unit) -> AutoCloseable,
): Flow<Boolean> = callbackFlow {
    val registration = registerObserver { trySend(readEnabled()) }
    trySend(readEnabled())
    awaitClose { registration.close() }
}.distinctUntilChanged()

@Composable
internal fun rememberSystemAnimationsEnabled(): Boolean {
    val context = LocalContext.current.applicationContext
    val setting = remember(context) {
        observeSystemAnimationSetting(
            readEnabled = { ValueAnimator.areAnimatorsEnabled() },
            registerObserver = { onChange ->
                val resolver = context.contentResolver
                val observer = object : ContentObserver(Handler(Looper.getMainLooper())) {
                    override fun onChange(selfChange: Boolean) = onChange()
                }
                val registered = runCatching {
                    resolver.registerContentObserver(
                        Settings.Global.getUriFor(Settings.Global.ANIMATOR_DURATION_SCALE),
                        false,
                        observer,
                    )
                }.isSuccess
                AutoCloseable {
                    if (registered) runCatching { resolver.unregisterContentObserver(observer) }
                }
            },
        )
    }
    return setting.collectAsState(initial = ValueAnimator.areAnimatorsEnabled()).value
}
