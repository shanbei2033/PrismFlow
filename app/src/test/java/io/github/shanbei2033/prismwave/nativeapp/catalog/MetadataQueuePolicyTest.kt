package io.github.shanbei2033.prismwave.nativeapp.catalog

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class MetadataQueuePolicyTest {
    @Test fun currentAndVisibleTracksPrecedeTheRemainingCatalog() {
        val catalog = listOf("a", "b", "c", "d")
        val due = catalog.toSet()

        assertEquals("c", nextAutomaticMetadataTrack(catalog, "c", listOf("b"), due))
        assertEquals("b", nextAutomaticMetadataTrack(catalog, null, listOf("b", "a"), due))
        assertEquals("a", nextAutomaticMetadataTrack(catalog, null, emptyList(), due))
    }

    @Test fun staleIdsAndDeferredTracksAreSkipped() {
        assertEquals(
            "b",
            nextAutomaticMetadataTrack(
                catalogOrder = listOf("a", "b", "c"),
                currentId = "missing",
                visibleIds = listOf("stale", "a"),
                dueIds = setOf("b", "stale"),
            ),
        )
        assertNull(nextAutomaticMetadataTrack(listOf("a", "b"), "old", emptyList(), emptySet()))
    }

    @Test fun excludesInFlightTracksAndReturnsBoundedPriorityBatch() {
        val catalog = listOf("a", "b", "c", "d")
        val due = catalog.toSet()
        assertEquals("b", nextAutomaticMetadataTrack(catalog, "c", listOf("b"), due, excluded = setOf("c")))
        assertEquals(
            listOf("c", "b", "a"),
            nextAutomaticMetadataTracks(catalog, "c", listOf("b"), due, limit = 3),
        )
        assertEquals(
            listOf("b", "d"),
            nextAutomaticMetadataTracks(catalog, "c", listOf("b"), due, limit = 3, excluded = setOf("c", "a")),
        )
    }
}
