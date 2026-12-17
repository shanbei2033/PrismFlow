package io.github.shanbei2033.prismwave.nativeapp.ui

import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.async
import kotlinx.coroutines.flow.take
import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class PrismAnimationSettingsTest {
    @Test fun runningObserverEmitsRuntimeAnimationPreferenceChanges() = runBlocking {
        var animationsEnabled = true
        val observerRegistered = CompletableDeferred<() -> Unit>()
        var observerClosed = false
        val values = async(start = CoroutineStart.UNDISPATCHED) {
            observeSystemAnimationSetting(
                readEnabled = { animationsEnabled },
                registerObserver = { onChange ->
                    observerRegistered.complete(onChange)
                    AutoCloseable { observerClosed = true }
                },
            ).take(3).toList()
        }

        val notifyChanged = observerRegistered.await()
        animationsEnabled = false
        notifyChanged()
        animationsEnabled = true
        notifyChanged()

        assertEquals(listOf(true, false, true), values.await())
        assertTrue(observerClosed)
    }
}
