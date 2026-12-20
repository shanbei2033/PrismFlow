package io.github.shanbei2033.prismwave.nativeapp.ui

import java.io.File
import java.nio.file.Files
import org.junit.Assert.*
import org.junit.Test

class ArtworkStoragePolicyTest {
    @Test fun highResolutionRequestsNeverMutateLocalSignedOrUnknownResources() {
        val deezer = "https://api.deezer.com/album/12345/image"
        val apple = "https://is1-ssl.mzstatic.com/image/thumb/Music/v4/abc/"
        assertEquals("$deezer?size=xl",fullQualityArtwork(deezer))
        assertEquals(apple+"1200x1200bb.jpg",fullQualityArtwork(apple+"170x170bb.png"))
        listOf("$deezer?signature=do-not-touch", "file:///tmp/image", "content://covers/1",
            "https://api.deezer.com.evil.example/album/123/image",
            apple+"170x170bb.png?ticket=abc").forEach { assertEquals(it,fullQualityArtwork(it)) }
    }

    @Test fun clearScopeIncludesOnlyDownloadedImagesAndAbandonedAtomicWrites() {
        val root = Files.createTempDirectory("prism-art-fixture").toFile()
        try {
            val key = "b".repeat(64)+".jpg"
            fun make(bucket: String, name: String = key) =
                File(File(root,bucket).apply{mkdirs()},name).apply { writeText("sample") }
            val allowed = setOf(make("artist-portraits-v1"),make("album-art-enrichment-v1"),
                make("online-cover-fallback-v1"),
                make("album-art-enrichment-v1","$key.bak"),make("artist-portraits-v1","$key.new"))
            make("artist-portraits-manual"); make("metadata-overrides"); make("catalog-cover-v1")
            make("lyrics"); make("audio-cache"); make("artist-portraits-v1","untouched.jpg")
            make("album-art-enrichment-v1","metadata-enrichment-v1.json")
            assertEquals(allowed,automaticImageFiles(root).toSet())
        } finally {root.deleteRecursively()}
    }
}
