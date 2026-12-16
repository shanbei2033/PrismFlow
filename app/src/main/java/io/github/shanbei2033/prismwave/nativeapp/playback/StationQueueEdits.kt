package io.github.shanbei2033.prismwave.nativeapp.playback

/** Main-thread staging buffer attached to one ordinary playback checkpoint. */
internal class StationQueueEdits<T> {
    private var deferred: MutableList<T>? = null
    val count: Int get() = deferred?.size ?: 0

    fun begin() { deferred = mutableListOf() }

    /** False when the ordinary queue is active and should receive the items directly. */
    fun append(items: List<T>): Boolean {
        val parked = deferred ?: return false
        parked.addAll(items)
        return true
    }

    fun merge(prior: List<T>): List<T> = prior + deferred.orEmpty()
    fun finish() { deferred = null }
}

internal fun shouldResumeAfterStation(itemCount: Int, playWhenReady: Boolean, ended: Boolean): Boolean =
    itemCount > 0 && playWhenReady && !ended
