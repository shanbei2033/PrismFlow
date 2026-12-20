package io.github.shanbei2033.prismwave.nativeapp.catalog

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class TitleMetadataResponseValidationTest {
    @Test fun malformedNonEmptyProviderPayloadIsRetryableInsteadOfANoMatch() {
        assertNull(titleMetadataRows(
            JSONObject("""{"recordings":[{"id":"","title":""}]}"""),
            MetadataSource.MusicBrainz,
        ))
        assertNull(titleMetadataRows(
            JSONObject("""{"data":[{"id":42,"artist":null}]}"""),
            MetadataSource.Deezer,
        ))
    }

    @Test fun validEmptyProviderPayloadRemainsADefinitiveNoMatch() {
        assertEquals(emptyList<TrackMetadataCandidate>(), titleMetadataRows(
            JSONObject("""{"recordings":[]}"""), MetadataSource.MusicBrainz,
        ))
        assertEquals(emptyList<TrackMetadataCandidate>(), titleMetadataRows(
            JSONObject("""{"data":[]}"""), MetadataSource.Deezer,
        ))
    }
    @Test fun deezerPositiveTotalWithoutRowsIsRetryableMalformedPayload() {
        assertNull(titleMetadataRows(
            JSONObject("""{"total":287,"data":[]}"""), MetadataSource.Deezer,
        ))
    }
}
