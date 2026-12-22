package io.github.shanbei2033.prismwave.nativeapp.ui

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PrismSearchStateTest {

    @Test
    fun autoCollapseTriggersAtThreeOrMoreLocalTracksWhenShowingOnlineOrSearching() {
        assertFalse(
            prismSearchShouldAutoCollapseLocal(
                localCount = 2,
                showingOnline = true,
                onlineCount = 10,
                isSearching = false,
            ),
        )
        assertTrue(
            prismSearchShouldAutoCollapseLocal(
                localCount = 3,
                showingOnline = true,
                onlineCount = 1,
                isSearching = false,
            ),
        )
        assertTrue(
            prismSearchShouldAutoCollapseLocal(
                localCount = 3,
                showingOnline = true,
                onlineCount = 0,
                isSearching = true,
            ),
        )
        assertFalse(
            prismSearchShouldAutoCollapseLocal(
                localCount = 5,
                showingOnline = false,
                onlineCount = 10,
                isSearching = false,
            ),
        )
        assertFalse(
            prismSearchShouldAutoCollapseLocal(
                localCount = 5,
                showingOnline = true,
                onlineCount = 0,
                isSearching = false,
            ),
        )
    }

    @Test
    fun manualExpandAndCollapseToggleRemainsStableAcrossRecompositions() {
        // Default state with 3 local + online results: auto-collapsed.
        var userExpanded: Boolean? = null
        val initialCollapsed = prismSearchIsLocalCollapsed(
            userLocalExpanded = userExpanded,
            localCount = 3,
            showingOnline = true,
            onlineCount = 5,
            isSearching = false,
        )
        assertTrue(initialCollapsed)

        // Repeated reads without a click must NEVER oscillate.
        repeat(10) {
            assertEquals(
                initialCollapsed,
                prismSearchIsLocalCollapsed(
                    userLocalExpanded = userExpanded,
                    localCount = 3,
                    showingOnline = true,
                    onlineCount = 5,
                    isSearching = false,
                ),
            )
        }

        // Single click on Expand -> stays expanded across recompositions.
        userExpanded = prismSearchToggleUserLocalExpanded(initialCollapsed)
        assertEquals(true, userExpanded)
        val afterExpandCollapsed = prismSearchIsLocalCollapsed(
            userLocalExpanded = userExpanded,
            localCount = 3,
            showingOnline = true,
            onlineCount = 5,
            isSearching = false,
        )
        assertFalse(afterExpandCollapsed)

        // Single click on Collapse -> stays collapsed across recompositions.
        userExpanded = prismSearchToggleUserLocalExpanded(afterExpandCollapsed)
        assertEquals(false, userExpanded)
        assertTrue(
            prismSearchIsLocalCollapsed(
                userLocalExpanded = userExpanded,
                localCount = 3,
                showingOnline = true,
                onlineCount = 5,
                isSearching = false,
            ),
        )

        // Even with < 3 local tracks (no auto-collapse), manual collapse & re-expand work cleanly.
        var smallUserExpanded: Boolean? = null
        assertFalse(
            prismSearchIsLocalCollapsed(
                userLocalExpanded = smallUserExpanded,
                localCount = 2,
                showingOnline = false,
                onlineCount = 0,
                isSearching = false,
            ),
        )
        smallUserExpanded = prismSearchToggleUserLocalExpanded(currentlyCollapsed = false)
        assertTrue(
            prismSearchIsLocalCollapsed(
                userLocalExpanded = smallUserExpanded,
                localCount = 2,
                showingOnline = false,
                onlineCount = 0,
                isSearching = false,
            ),
        )
        smallUserExpanded = prismSearchToggleUserLocalExpanded(currentlyCollapsed = true)
        assertFalse(
            prismSearchIsLocalCollapsed(
                userLocalExpanded = smallUserExpanded,
                localCount = 2,
                showingOnline = false,
                onlineCount = 0,
                isSearching = false,
            ),
        )
    }

    @Test
    fun deduplicateTracksEliminatesDuplicateProviderIdsAndGuaranteesUniqueLazyColumnKeys() {
        val raw = listOf(
            PrismTrack(id = "netease:186016", title = "晴天", artist = "周杰伦"),
            PrismTrack(id = "netease:186016", title = "晴天 (Duplicate)", artist = "周杰伦"),
            PrismTrack(id = "qq:0039MnYb0qxYhV", title = "晴天", artist = "周杰伦"),
            PrismTrack(id = "", title = "Empty 1", artist = "Artist"),
            PrismTrack(id = "", title = "Empty 2", artist = "Artist"),
        )
        val deduped = prismSearchDeduplicateTracks(raw)
        assertEquals(3, deduped.size)
        assertEquals(listOf("netease:186016", "qq:0039MnYb0qxYhV", ""), deduped.map(PrismTrack::id))
        assertEquals("晴天", deduped[0].title)

        val localKeys = deduped.map { "local:${it.id}" }
        val onlineKeys = deduped.map { "online:${it.id}" }
        val combinedKeys = localKeys + onlineKeys
        assertEquals("All LazyColumn keys across local and online sections must be unique", combinedKeys.size, combinedKeys.toSet().size)
    }

    @Test
    fun shouldClearSubmittedPreservesSubmittedWhenImeCommitsIdenticalTextOrWhitespace() {
        // Real Chinese Pinyin IME fires onValueChange with the same text right after clearFocus().
        assertFalse(prismSearchShouldClearSubmitted(newQuery = "周杰伦", submitted = "周杰伦"))
        assertFalse(prismSearchShouldClearSubmitted(newQuery = " 周杰伦 ", submitted = "周杰伦"))
        assertFalse(prismSearchShouldClearSubmitted(newQuery = "\t晴天\n", submitted = "晴天"))
        assertFalse(prismSearchShouldClearSubmitted(newQuery = "", submitted = ""))

        // Genuine edits or clearing the field MUST clear submitted so a fresh search can run.
        assertTrue(prismSearchShouldClearSubmitted(newQuery = "周杰伦 晴天", submitted = "周杰伦"))
        assertTrue(prismSearchShouldClearSubmitted(newQuery = "周杰", submitted = "周杰伦"))
        assertTrue(prismSearchShouldClearSubmitted(newQuery = "", submitted = "周杰伦"))
        assertTrue(prismSearchShouldClearSubmitted(newQuery = "   ", submitted = "周杰伦"))
    }

    @Test
    fun scopeFilteringAndAutoCollapseRespectAllLocalAndOnlineScopes() {
        // Scope visibility rules
        assertTrue(prismSearchShowsLocal(PrismSearchScope.All))
        assertTrue(prismSearchShowsOnline(PrismSearchScope.All))

        assertTrue(prismSearchShowsLocal(PrismSearchScope.Local))
        assertFalse(prismSearchShowsOnline(PrismSearchScope.Local))

        assertFalse(prismSearchShowsLocal(PrismSearchScope.Online))
        assertTrue(prismSearchShowsOnline(PrismSearchScope.Online))

        // Auto-collapse only applies in All scope; Local scope stays expanded even with >= 3 local hits
        assertTrue(
            prismSearchShouldAutoCollapseLocal(
                localCount = 5,
                showingOnline = true,
                onlineCount = 12,
                isSearching = false,
                scope = PrismSearchScope.All,
            ),
        )
        assertFalse(
            prismSearchShouldAutoCollapseLocal(
                localCount = 5,
                showingOnline = true,
                onlineCount = 12,
                isSearching = false,
                scope = PrismSearchScope.Local,
            ),
        )
        assertFalse(
            prismSearchShouldAutoCollapseLocal(
                localCount = 5,
                showingOnline = true,
                onlineCount = 12,
                isSearching = false,
                scope = PrismSearchScope.Online,
            ),
        )
        assertFalse(
            prismSearchIsLocalCollapsed(
                userLocalExpanded = false,
                localCount = 6,
                showingOnline = true,
                onlineCount = 12,
                isSearching = false,
                scope = PrismSearchScope.Local,
            ),
        )
    }
}
