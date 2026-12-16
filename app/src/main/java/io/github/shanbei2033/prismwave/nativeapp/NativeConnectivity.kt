package io.github.shanbei2033.prismwave.nativeapp

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow

internal class NativeConnectivity(context: Context) : AutoCloseable {
    private val manager = context.getSystemService(ConnectivityManager::class.java)
    private val _available = MutableStateFlow(isValidated())
    val available: StateFlow<Boolean> = _available
    private var registered = false
    private val networkCallback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) = update()
        override fun onLost(network: Network) = update()
        override fun onCapabilitiesChanged(network: Network, networkCapabilities: NetworkCapabilities) = update()
    }
    fun start() {
        if (registered) return
        registered = runCatching { manager?.registerDefaultNetworkCallback(networkCallback) != null }.getOrDefault(false)
        update()
    }

    suspend fun resolveInitialAvailability(): Boolean {
        if (isValidated()) return true
        if (!hasCandidateNetwork()) return false
        repeat(5) {
            delay(180)
            if (isValidated()) return true
            if (!hasCandidateNetwork()) return false
        }
        return isValidated()
    }

    private fun update() { _available.value = isValidated() }
    private fun hasCandidateNetwork(): Boolean = currentCapabilities()
        ?.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) == true
    private fun isValidated(): Boolean = currentCapabilities()?.let {
        it.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) &&
            it.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) &&
            !it.hasCapability(NetworkCapabilities.NET_CAPABILITY_CAPTIVE_PORTAL)
    } == true

    private fun currentCapabilities() = manager?.activeNetwork?.let { manager.getNetworkCapabilities(it) }
    override fun close() {
        if (registered) runCatching { manager?.unregisterNetworkCallback(networkCallback) }
        registered = false
    }
}
