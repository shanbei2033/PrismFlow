package io.github.shanbei2033.prismwave.nativeapp.catalog

import org.junit.Test

class CatalogMetadataMergeTest {
    @Test fun sparseMiddleRowsPreserveKnownFieldsAndCanRecover() {
        var sparse = 0
        var repaired = 0
        val originals = (1..130).map { i ->
            val ext = listOf("mp3","flac","m4a")[i%3]
            CatalogTrack("fixture:$i", "Title $i", "Artist $i", "Album $i", 10_000,
                "file:///cache/$i.jpg", "content://fixture/manual/$i.$ext")
        }
        val rows = originals.mapIndexed { j, old ->
            val i = j+1
            val sparseRow = i in 54..63
            if (sparseRow) sparse++
            val scan = if (sparseRow) old.copy(artist="未知艺术家", album="未知专辑", durationMs=0, artworkUri=null,
                playbackUri="content://fixture/tree/$i") else old.copy(playbackUri="content://fixture/tree/$i")
            mergeScannedMetadata(old, scan, preserveManualUri = i % 2 == 0)
        }
        check(rows.size == 130 && sparse == 10)
        for ((index, row) in rows.withIndex()) {
            val i = index+1; val prior = originals[index]
            check(row.id==prior.id && row.artist==prior.artist && row.album==prior.album && row.artworkUri==prior.artworkUri && row.durationMs==prior.durationMs)
            if (i%2 == 0) check(row.playbackUri == prior.playbackUri)
            val cold = mergeScannedMetadata(prior.copy(artist="未知艺术家", album="未知专辑", artworkUri=null),
                row.copy(playbackUri="content://fixture/tree/$i"), preserveManualUri = true)
            if (i in 54..63 && cold.artist == prior.artist && cold.artworkUri == prior.artworkUri) repaired++
            val afterEviction = dropMissingCachedCover(cold) { false }
            check(afterEviction.artworkUri == null && afterEviction.artist == prior.artist && afterEviction.id==prior.id)
        }
        check(repaired == 10)
    }
}
