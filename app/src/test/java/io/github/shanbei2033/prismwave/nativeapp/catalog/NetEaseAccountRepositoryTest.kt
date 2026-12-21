package io.github.shanbei2033.prismwave.nativeapp.catalog

import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test

class NetEaseAccountRepositoryTest {

    @Test fun qrLoginUsesType3MergesJsonAndSetCookiesAndSurvivesProfileHiccup() = runBlocking {
        val requests = mutableListOf<Triple<String, String, String?>>()
        var pollCode = 801
        var profileStatus = 200
        val repo = NetEaseAccountRepository(
            storage = NetEaseAccountRepository.InMemoryAccountStorage(),
            transport = NetEaseHttpTransport { method, url, headers, formBody ->
                requests += Triple(method, url, formBody)
                when {
                    url == NetEaseAccountRepository.CREATE_QR_URL -> {
                        assertEquals("POST", method)
                        assertEquals("type=3", formBody)
                        NetEaseHttpReply(200, """{"code":200,"unikey":"uk_test_123"}""")
                    }
                    url == NetEaseAccountRepository.POLL_QR_URL -> {
                        assertEquals("POST", method)
                        assertEquals("key=uk_test_123&type=3", formBody)
                        when (pollCode) {
                            800 -> NetEaseHttpReply(200, """{"code":800}""")
                            801 -> NetEaseHttpReply(200, """{"code":801}""")
                            802 -> NetEaseHttpReply(200, """{"code":802,"nickname":"黑胶听众"}""")
                            803 -> NetEaseHttpReply(
                                statusCode = 200,
                                body = """{"code":803,"cookie":"MUSIC_U=token_from_json_abc; Max-Age=1296000; Path=/"}""",
                                setCookieHeaders = listOf("__csrf=csrf_from_header_xyz; Path=/; HttpOnly"),
                            )
                            else -> NetEaseHttpReply(500, "")
                        }
                    }
                    url == NetEaseAccountRepository.ACCOUNT_INFO_URL -> {
                        assertTrue(headers["Cookie"]?.contains("MUSIC_U=token_from_json_abc") == true)
                        assertTrue(headers["Cookie"]?.contains("__csrf=csrf_from_header_xyz") == true)
                        if (profileStatus != 200) {
                            NetEaseHttpReply(profileStatus, "")
                        } else {
                            NetEaseHttpReply(
                                200,
                                """{"code":200,"account":{"id":1001,"vipType":11},"profile":{"nickname":"黑胶听众","avatarUrl":"http://p1.music.126.net/av.jpg","vipType":11}}""",
                            )
                        }
                    }
                    else -> NetEaseHttpReply(404, "")
                }
            },
            syncGlobalSession = false,
        )

        val challenge = repo.createQrChallenge()
        assertEquals("uk_test_123", challenge.unikey)
        assertEquals("https://music.163.com/login?codekey=uk_test_123", challenge.qrUrl)

        assertEquals(NetEaseQrPollStatus.WAITING, repo.pollQrChallenge(challenge.unikey).status)

        pollCode = 802
        val scanned = repo.pollQrChallenge(challenge.unikey)
        assertEquals(NetEaseQrPollStatus.SCANNED, scanned.status)
        assertTrue(scanned.message!!.contains("黑胶听众"))

        pollCode = 800
        assertEquals(NetEaseQrPollStatus.EXPIRED, repo.pollQrChallenge(challenge.unikey).status)

        // 803 with profile endpoint returning HTTP 503 MUST NOT discard verified QR login!
        pollCode = 803
        profileStatus = 503
        val okWithoutProfile = repo.pollQrChallenge(challenge.unikey)
        assertEquals(NetEaseQrPollStatus.AUTHENTICATED, okWithoutProfile.status)
        val loggedInProfile = okWithoutProfile.profile!!
        assertEquals("token_from_json_abc", loggedInProfile.cookies["MUSIC_U"])
        assertEquals("csrf_from_header_xyz", loggedInProfile.cookies["__csrf"])

        // Subsequent profile refresh succeeds and upgrades VIP badge + HTTPS avatar
        profileStatus = 200
        val refreshed = repo.refreshProfile()
        assertNotNull(refreshed)
        assertTrue(refreshed!!.isVip)
        assertEquals(11, refreshed.vipType)
        assertEquals("黑胶听众", refreshed.nickname)
        assertEquals("https://p1.music.126.net/av.jpg", refreshed.avatarUrl)

        // Transient offline/500 refresh preserves cached VIP state!
        profileStatus = 500
        val preserved = repo.refreshProfile()
        assertNotNull(preserved)
        assertTrue(preserved!!.isVip)

        repo.signOut()
        assertNull(repo.currentProfile)
    }

    @Test fun manualCookieLoginAcceptsBareMusicUAndSanitizesCrlf() = runBlocking {
        val bareToken = "0123456789abcdef0123456789abcdef"
        val parsedBare = parseManualNetEaseCookieInput("$bareToken\r\n")
        assertEquals(bareToken, parsedBare["MUSIC_U"])

        val parsedFull = parseManualNetEaseCookieInput("MUSIC_U=abc123456789; __csrf=deadbeef; Path=/")
        assertEquals("abc123456789", parsedFull["MUSIC_U"])
        assertEquals("deadbeef", parsedFull["__csrf"])
        assertFalse("Path" in parsedFull)

        val repo = NetEaseAccountRepository(
            storage = NetEaseAccountRepository.InMemoryAccountStorage(),
            transport = NetEaseHttpTransport { _, url, headers, _ ->
                if (url == NetEaseAccountRepository.ACCOUNT_INFO_URL &&
                    headers["Cookie"]?.contains("MUSIC_U=$bareToken") == true
                ) {
                    NetEaseHttpReply(
                        200,
                        """{"code":200,"account":{"id":2002,"vipType":0},"profile":{"nickname":"普通用户","vipType":0}}""",
                    )
                } else NetEaseHttpReply(403, "")
            },
            syncGlobalSession = false,
        )
        val profile = repo.loginWithCookie(bareToken)
        assertEquals("普通用户", profile.nickname)
        assertFalse(profile.isVip)
        assertTrue(runCatching { repo.loginWithCookie("short") }.isFailure)
    }

    @Test fun cookieCollectorPreservesValidMusicUAlongsideExpiredSiblingAndHandles301Expiry() = runBlocking {
        val merged = LinkedHashMap<String, String>()
        collectNetEaseCookies(
            "OLD_TOKEN=gone; Max-Age=0; Expires=Thu, 01 Jan 1970 00:00:00 GMT; MUSIC_U=valid_vip_cookie_999; Path=/; __csrf=csrf_ok",
            merged,
        )
        assertEquals("valid_vip_cookie_999", merged["MUSIC_U"])
        assertEquals("csrf_ok", merged["__csrf"])

        val expired = LinkedHashMap<String, String>()
        collectNetEaseCookies("MUSIC_U=stale_dead; Max-Age=0; Path=/", expired)
        assertFalse("MUSIC_U" in expired)

        val commaJoined = LinkedHashMap<String, String>()
        collectNetEaseCookies("NMTID=x; Max-Age=0; Path=/, MUSIC_U=valid_token; HttpOnly, __csrf=ok", commaJoined)
        assertFalse("NMTID" in commaJoined)
        assertEquals("valid_token", commaJoined["MUSIC_U"])
        assertEquals("ok", commaJoined["__csrf"])

        val storage = NetEaseAccountRepository.InMemoryAccountStorage().apply {
            write(NetEaseAccountProfile("VIP", null, true, 11, mapOf("MUSIC_U" to "valid_vip_cookie_999")))
        }
        val repo = NetEaseAccountRepository(
            storage = storage,
            transport = NetEaseHttpTransport { _, url, _, _ ->
                if (url == NetEaseAccountRepository.ACCOUNT_INFO_URL) NetEaseHttpReply(200, """{"code":301,"msg":"Need login"}""")
                else NetEaseHttpReply(404, "")
            },
            syncGlobalSession = false,
        )
        assertNull(repo.refreshProfile())
        assertNull(repo.currentProfile)
    }
}
