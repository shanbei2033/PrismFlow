# GlowMusic Song Sources & Lyrics Architecture Research Report

> **Target Audience**: PrismFlow **iOS (Swift)**, **Android (Kotlin)**, and **Desktop PrismWave (C# / .NET WinUI)** developers.  
> **Scope**: Complete forensic reverse-engineering of GlowMusic (`ios/GlowMusic/` + `server/`) with 100% `file:line` citations, cross-referenced against current PrismFlow iOS, PrismFlow Android, Desktop PrismWave (`PrismWave.Core`), and real-device diagnostic logs (`1.txt`).  
> **Policy Baseline**: Aligned with [`docs/QQ-LYRICS.md`](./QQ-LYRICS.md) and [`docs/DESKTOP-LYRICS.md`](./DESKTOP-LYRICS.md) — **Mobile builds (iOS + Android) adopt strictly Tier 1 (public, keyless, App Store & sideload safe) sources**. Proprietary decryption keys and spoofed client identities (Tier 2) are documented for Desktop / Opt-In reference only.

---

## 1. Executive Summary & Architectural Verdict

### 1.1 The Truth About Apple Music in GlowMusic

A common assumption is that GlowMusic streams or decrypts Apple Music audio directly. **Forensic code inspection disproves this completely.**

| Question | Verified Truth in GlowMusic | Exact Evidence | Implication for PrismFlow |
| :--- | :--- | :--- | :--- |
| Does GlowMusic use Apple's `MusicKit` Swift framework? | **No — zero `MusicKit` Swift code exists anywhere in `ios/GlowMusic/`.** Deliberately avoided because `com.apple.developer.musickit` requires a paid $99/yr Apple Developer Program account, whereas GlowMusic targets free Apple ID sideloading. | Repo-wide grep; `IOS_MIGRATION_GUIDE.md:423-430,480-484` | PrismFlow does **not** need a paid MusicKit entitlement to leverage public Apple/iTunes metadata. |
| Can GlowMusic stream, cache, or run DSP/EQ on Apple Music audio? | **No.** FairPlay DRM prevents extracting audio buffers. On iOS, GlowMusic attaches to Apple's system daemon via `MPMusicPlayerController.systemMusicPlayer` (requiring the user's own Apple Music subscription/library), which **bypasses `AVPlayer`, `MTAudioProcessingTap`, beat/EQ DSP, and disk audio cache**. | `ios/GlowMusic/Services/AudioEngine.swift:152,366-395,793-1222`; `Info.plist:36-37` | **PrismFlow cannot feed Apple Music audio into `AVPlayer`, Media3, 10-Band EQ, or `AudioCacheManager`/`NativeAudioCache`.** |
| How does GlowMusic play Apple Music / iTunes catalog tracks when `systemMusicPlayer` is unavailable (or on Desktop/Web)? | **Cross-platform audio substitution**: searches **NetEase -> QQ -> Kugou** by `(title, artist, duration)` and streams from Chinese platforms, falling back to the public 30s iTunes `previewUrl` as a last resort. | `NativeMusicHub.swift:311-325`; `PlayerStore.swift:653-721`; `server/bridge.mjs:1303-1335` | PrismFlow's existing China playback resolver already solves this cleanly without Apple DRM. |
| What public Apple APIs does GlowMusic use without login? | **`itunes.apple.com/search` & `itunes.apple.com/lookup`** (`hk -> tw -> us` search cascade + `lookup?id=...&country=cn&lang=zh_cn` for Simplified Chinese localization), yielding universal `appleMusicId` keys, `600x600bb` covers, durations, and Chinese artist/track names. | `NativeMusicHub.swift:43-158`; `NativeLyricsService.swift:1203-1480`; `server/bridge.mjs:561-681` | **Adopt immediately (Tier 1)** on iOS, Android, and Desktop PrismWave to index community TTML hubs and localize overseas tracks! |
| How does GlowMusic link to Apple Music on Windows & macOS? | Windows: WinRT SMTC (`GlobalSystemMediaTransportControlsSessionManager`) + CoreAudio `ISimpleAudioVolume` + COM UIA3 (`CUIAutomation8`) targeting `AppleMusic.exe` + `music://` deep links. macOS: `osascript` controlling `Music.app`. | `server/smtc-worker.ps1:9-800+`; `server/macosMusicWorker.mjs:8-407`; `server/bridge.mjs:401-415,696-717,1143-1235` | Optional future **Companion Lyric Mode** for Desktop PrismWave (WinRT SMTC) or iOS (`MPMusicPlayerController`), strictly separated from PrismFlow's EQ/cache playback pipeline. |

### 1.2 Tiered Integration Verdict for PrismFlow (Desktop PrismWave / Android / iOS)

| Tier | Policy & Safety | Song & Metadata Sources | Lyrics Sources & Engine Capabilities | PrismFlow Target |
| :--- | :--- | :--- | :--- | :--- |
| **Tier 1 (Immediate)** | **Zero proprietary keys, zero login, App Store & sideload safe** | • **QQ Public Search Upgrade** (`shc6.y.qq.com` / `shc.y.qq.com`, replacing broken HTTP-500 `c.y.qq.com/soso`) + `media_mid` + batched `POST u.y.qq.com/cgi-bin/musicu.fcg` dual `comm`<br>• **NetEase `POST player/url/v1` + `freeTrialInfo` guard** + iOS 17+ `AVURLAssetOverrideMIMETypeKey: "audio/flac"` FLAC seek fix<br>• **iTunes `hk->tw->us` + `cn` Lookup** (covers, `appleMusicId`, CN localization) | • **LunaBeat TTML Hub** (P3 word-sync TTML)<br>• **Zennmn `am-lyrics`** (P3 word-sync TTML, 3 CDN mirrors)<br>• **AMLL Static jsDelivr** (`amll-dev` / `Steve-xmh` fallback behind `api.amll.dev`)<br>• **Dual TTML Translation Parser** (`ttm:role="x-translation"` + `<itunes:translations>`)<br>• **NetEase Direct Plaintext YRC/LRC + `ytlrc`/`tlyric`** (`/api/song/lyric?os=pc` + JSON-credit / empty-result fixes)<br>• **QQ Public Plain LRC** (`shc6`/`shc` + `fcg_query_lyric_new.fcg?nobase64=1&trans=1` with `Referer: https://y.qq.com/`)<br>• **Kugou Public Plain LRC** (`fmt=lrc&charset=utf8`)<br>• **LRCLIB** + **GDStudio** (demoted strictly to fallback-only)<br>• **37-Tag Word-Boundary Matcher**, **O(L+T) Monotonic Chinese Translation Backfill (`±1.35s`)**, **`180s` Per-Host Cooldown** | **iOS (Round 9)**<br>**Android (Round 9)**<br>**Desktop PrismWave (Next Release)** |
| **Tier 2 (Policy-Gated)** | **Embedded vendor keys or spoofed client IDs — Desktop / Opt-In Reference ONLY** | • None recommended for mobile; Desktop may keep existing official/LX paths | • **QQ Encrypted QRC** (custom non-standard 3DES key `!@#)(*$%123ZXC!@!@#)(NHL`, modified S-boxes — **already in Desktop PrismWave, currently bugged in `QqQrcDecoder.cs`!**)<br>• **Kugou Encrypted KRC** (`"krc1"` + 16-byte XOR + zlib)<br>• **NetEase EAPI** (AES-128-ECB `e82ckenh8dichen8`)<br>• **Soda / 汽水音乐** (fragile spoofed Android `aid`/`iid`/`device_id`) | **Desktop PrismWave ONLY** (fix `QqQrcDecoder.cs` bug; evaluate KRC/EAPI per desktop policy). **DO NOT ship in mobile IPAs/APKs.** |
| **Tier 3 (Companion / Do-Not-Embed)** | **DRM, App Store review risk, or proprietary client signing salts** | • **Apple Music System Linkage** (`MPMusicPlayerController` / WinRT SMTC — companion only, no EQ/cache)<br>• **QQ QR OAuth Login** (App Store risk on iOS)<br>• **Kugou Concept Edition (`appid=3116` + 3 proprietary MD5 salts)** — **DO NOT embed in core**; delegate to user-supplied `LxSource` / `LxSourceEngine` scripts | • N/A | **Do NOT embed Kugou Concept in any PrismFlow core.** Companion mode optional for future roadmap only. |

---

## 2. GlowMusic Song Sources & Playback Architecture Deep Dive

GlowMusic has two parallel implementations: a native iOS Swift stack (`ios/GlowMusic/Services/NativeMusic/`) and a Node.js desktop companion server (`server/`).

### 2.1 Apple Music (4 Touchpoints)

1. **iOS System Playback Linkage (`MPMusicPlayerController.systemMusicPlayer`)**:
   - **Files**: `ios/GlowMusic/Services/AudioEngine.swift:152,366-386,793-1222`, `ios/GlowMusic/Info.plist:36-37`.
   - **Permissions**: Declares `NSAppleMusicUsageDescription` (`Info.plist:36-37`), requests `MPMediaLibrary.requestAuthorization()` (`AudioEngine.swift:830-865`), zero `MusicKit` import or entitlement.
   - **Observation & Clock Sync**: Listens to `MPMusicPlayerControllerNowPlayingItemDidChange` and `MPMusicPlayerControllerPlaybackStateDidChange`, paired with adaptive polling (`0.75s` high-frequency window / `1.0s` playing / `3.0s` paused) and a `+20ms` XPC read latency compensation anchored to `CACurrentMediaTime()` (`AudioEngine.swift:880-910,1070-1190`).
   - **Control & Enqueue**: Dispatches `play()`, `pause()`, `skipToNextItem()`, `skipToPreviousItem()`, repeat/shuffle, and `currentPlaybackTime` seeks onto a dedicated serial `systemMusicXPCQueue` to avoid main-thread XPC stalls. Can queue local library `MPMediaItem` (`MPMediaQuery.songs()`) or Apple Music catalog `storeId` via `player.setQueue(with: [id])` (`AudioEngine.swift:914-1063`).
   - **Hard Limitation**: Audio plays exclusively inside Apple's system Music daemon (`AudioEngine.swift:395,882,946` explicitly disables `AudioBeatAnalyzer`'s `MTAudioProcessingTap`). Neither `AVAudioEngine`, 10-band EQ, visualizer FFT, nor disk audio caching can touch the audio stream.

2. **Public iTunes Search & Lookup API (Zero Auth)**:
   - **Files**: `ios/GlowMusic/Services/NativeMusic/NativeMusicHub.swift:43-158`, `ios/GlowMusic/Services/NativeLyrics/NativeLyricsService.swift:1203-1480`, `server/bridge.mjs:561-681`.
   - **Endpoints**:
     - `GET https://itunes.apple.com/search?term={q}&media=music&entity=song&limit={n}&country={cc}&lang={lang}`
     - `GET https://itunes.apple.com/lookup?id={trackId}&country=cn&lang=zh_cn`
     - `GET https://itunes.apple.com/search?term={artist}&media=music&entity=musicArtist&country=cn&lang=zh_cn` (resolves localized Chinese artist names, `NativeLyricsService.swift:1360-1410`).
   - **Critical China Storefront Finding (`server/bridge.mjs:614-620`)**: Apple retired/degraded `itunes.apple.com/search?country=cn` (frequently returning empty/incomplete results). GlowMusic therefore cascades search across **`hk -> tw -> us`** and then calls **`/lookup?id={trackId}&country=cn&lang=zh_cn`** to recover Simplified Chinese titles & artists!
   - **Artwork**: Rewrites `artworkUrl100` (`100x100bb`) to `600x600bb` (`NativeMusicHub.swift:138-145`).
   - **Audio Fallback**: `previewUrl` (30s AAC preview) is kept strictly as a last-resort fallback (`PlayerStore.swift:719-721`).

3. **Cross-Platform Audio Substitution**:
   - When playing an iTunes/Apple Music track and `systemMusicPlayer` fails (or on Desktop/Web), GlowMusic runs cross-platform search across **NetEase -> QQ -> Kugou** (`NativeMusicHub.swift:311-325`, `PlayerStore.swift:668-716`, `server/bridge.mjs:1303-1335`).

4. **Desktop System Linkage (Windows & macOS)**:
   - **Windows** (`server/smtc-worker.ps1:9-800+`, `server/bridge.mjs:401-415,696-717,1143-1235`): Long-lived PowerShell worker subscribing to WinRT `GlobalSystemMediaTransportControlsSessionManager` (SMTC) for `AppleMusic.exe`, reading/controlling volume via Core Audio `ISimpleAudioVolume`, reading timeline position via COM UIA3 (`CUIAutomation8`), and triggering catalog tracks via `rundll32.exe url.dll,FileProtocolHandler music://...`.
   - **macOS** (`server/macosMusicWorker.mjs:8-407`): Runs `osascript` (AppleScript/JXA) against `Music.app` and launches catalog URLs via `open music://...`.

---

### 2.2 NetEase Cloud Music

- **Files**: `ios/GlowMusic/Services/NativeMusic/NativeNeteaseService.swift:1-766`, `server/neteaseService.mjs:1-804`, `ios/GlowMusic/Services/AudioEngine.swift:481-489`, `server/bridge.mjs:1453-1469`.
- **Auth & Persistence**:
  - QR Login: `GET https://music.163.com/api/login/qrcode/unikey?type=1` -> encode `https://music.163.com/login?codekey={unikey}` -> poll `GET https://music.163.com/api/login/qrcode/client/login?key={unikey}&type=1`.
  - Manual Cookie Paste: `MUSIC_U` (+ optional `__csrf`); stored in iOS Keychain (`netease.cookie.v1`, `KeychainStore.swift`).
  - Account & VIP Verification: `POST /api/nuser/account/get` + `GET /api/music-vip-membership/front/vip/info` (detects `黑胶 SVIP`, `黑胶 VIP`, `音乐包`).
- **Transport & Crypto**: **No `weapi`/`eapi` encryption required** for catalog or playback streams — uses plain HTTP `application/x-www-form-urlencoded` with:
  - `Cookie: os=pc; appver=3.0.18.203152; channel=netease; MUSIC_U=...`
  - `Referer: https://music.163.com/`
- **Public vs VIP Endpoints**:
  - *Public (no login)*: `/api/personalized/playlist`, `/api/toplist`, `/api/personalized/newsong`, `/api/album/new`, `/api/playlist/list`, `/api/v1/album/{id}`, `/api/v1/artist/{id}`, `/api/v6/playlist/detail` + `/api/v3/song/detail`, `/api/cloudsearch/pc`.
  - *Auth / VIP required*: `/api/v3/discovery/recommend/songs`, user playlists, liked songs, full VIP/lossless/Hi-Res streams.
- **Stream Resolution & Trial Detection**:
  - `POST https://interface3.music.163.com/api/song/enhance/player/url/v1` (fallback `https://music.163.com/api/song/enhance/player/url/v1`)
  - Form body: `ids=[{songId}]&level={level}&encodeType={flac|mp3}`
  - Quality cascade: `hires -> lossless -> exhigh -> standard`.
  - **VIP 30s Trial Guard**: Inspects `data[0].freeTrialInfo != null` (`isTrial = true`) so trial clips are never treated as full tracks!
- **Critical iOS `AVPlayer` FLAC Seek Fix (`AudioEngine.swift:481-489`, `bridge.mjs:1453-1469`)**:
  - NetEase CDN frequently serves `.flac` files with `Content-Type: audio/mpeg`, which breaks `AVPlayer` duration parsing and seeking on iOS.
  - GlowMusic passes Apple's **public iOS 17+ `AVFoundation` options** to `AVURLAsset(url:options:)`:
    ```swift
    options[AVURLAssetPreferPreciseDurationAndTimingKey] = true
    if isFlacURL {
        options[AVURLAssetOverrideMIMETypeKey] = "audio/flac"
    }
    ```
  - On its Node server Range proxy (`server/bridge.mjs:1453-1469`), GlowMusic similarly overrides the HTTP response `Content-Type` to `audio/flac` based on URL extension/magic bytes.

---

### 2.3 QQ Music

- **Files**: `ios/GlowMusic/Services/NativeMusic/NativeQqService.swift:1-1154`, `server/qqService.mjs:1-1254`.
- **Auth & Persistence** (Keychain `qq.cookie.v1`: `uin`/`musicid` + `qm_keyst`/`qqmusic_key` + `tmeLoginType`, inferred as `1` if key starts with `W_X_` else `2`):
  - *WeChat QR*: Scrapes `uuid` from `open.weixin.qq.com/connect/qrconnect?appid=wx48db31d50e334801...` -> QR image `/connect/qrcode/{uuid}` -> long-poll `lp.open.weixin.qq.com/connect/l/qrconnect` -> exchange `wx_code` via `u.y.qq.com/cgi-bin/musicu.fcg` (`music.login.LoginServer.Login`).
  - *QQ App QR*: `ssl.ptlogin2.qq.com/ptqrshow?appid=716027609&daid=383&pt_3rd_aid=100497308` -> poll `ptqrlogin` (`calcPtQrToken(qrsig)`) -> manual-redirect `check_sig` (extracts `p_skey`) -> manual-redirect `POST graph.qq.com/oauth2.0/authorize` using **whitelisted `wx_redirect.html?login_type=1`** (NOT retired `qq_redirect.html` which returns `error=100010`) with `g_tk = calcGtk(p_skey)` -> exchange `code` via `musicu.fcg` (`QQConnectLogin.LoginServer.QQLogin`).
  - *Verification*: `c.y.qq.com/rsc/fcgi-bin/fcg_get_profile_homepage.fcg` (requires checking `!keyst.isEmpty` because homepage nickname is readable publicly).
- **Public Search — CRITICAL DISCOVERY (`NativeQqService.swift:595-720`, `server/qqService.mjs:470-620`)**:
  - GlowMusic explicitly documents that **`c.y.qq.com/soso/fcgi-bin/client_search_cp` returns HTTP 500** and **`musicu.fcg` `DoSearchForQQMusicDesktop` returns empty lists for guests** (`NativeQqService.swift:600-601`).
  - Instead, GlowMusic queries **`https://shc6.y.qq.com`** and **`https://shc.y.qq.com`**:
    - Songs: `/soso/fcgi-bin/client_search_cp?new_json=1&cr=1&catZhida=1&p=1&n=20&w={q}&format=json` (plus `/soso/fcgi-bin/search_for_qq_cp`)
    - Artists (`t=9`), Albums (`t=8`), Playlists (`/soso/fcgi-bin/client_music_search_songlist`)
    - Fallback: `https://c.y.qq.com/splcloud/fcgi-bin/smartbox_new.fcg?key={q}&format=json`
  - **Response Decoding**: Strips optional JSONP wrapper (`callback(...)` / `MusicJsonCallback(...)`) and decodes UTF-8 with **GB18030 fallback** (`decodeQQJSONObject`).
  - **Returns rich metadata**: `songid`, `songmid`, **`file.media_mid` / `strMediaMid`** (distinct from `songmid` on many tracks!), `album.mid`, `album.name`, `interval` (duration seconds), `singer[]`.
- **Stream Resolution (`NativeQqService.swift:912-985`, `server/qqService.mjs:890-990`)**:
  - `POST https://u.y.qq.com/cgi-bin/musicu.fcg` invoking `vkey.GetVkeyServer.CgiGetVkey`.
  - **Dual `comm` strategy**: First tries `comm = { ct: 24, cv: 0, platform: "yqq", uin: ..., authst: keyst }` (avoids error `101404`), falling back to `comm = { ct: 11, cv: 13050008 }`.
  - **Filename / Quality Cascade** (using `mediaMid = track.mediaMid ?? track.songmid`):
    1. `F000{mediaMid}.flac`
    2. `M800{mediaMid}.mp3` (320 kbps)
    3. `M500{mediaMid}.mp3` (128 kbps)
    4. `C400{mediaMid}.m4a` (standard/trial)
    5. No-filename fallback
  - **Optimization for PrismFlow**: Batch all 5 `req_0`..`req_4` keys into a **single `POST musicu.fcg` body per `comm`** (maximum 2 HTTP calls total instead of up to 10 serial roundtrips).
  - **VIP Gate & Bug Warning**: VIP tracks return empty `purl` without a Green Diamond `qm_keyst`. **WARNING**: GlowMusic has a subtle bug at `NativeQqService.swift:981` where it hardcodes `isTrial: false` on the final M4A fallback — **PrismFlow must NOT copy this**; always enforce byte-size / bytes-per-second trial clip checks (`>= 520 KB` and `>= 8_500 B/s` for tracks `>= 90s`).

---

### 2.4 Kugou Concept Edition (iOS-Only in GlowMusic — DO NOT Embed in PrismFlow Core)

- **File**: `ios/GlowMusic/Services/NativeMusic/NativeKugouService.swift:1-982` (absent from `server/`).
- **Client Identity & Signing**:
  - Hardcodes Kugou Concept/Lite client secrets: `appid = 3116`, `clientver = 11440`, `srcappid = 2919`, `liteSalt = "LnT6xpN3khm36zse0QzvmgTZ3waWdRSA"`, `webSalt = "NVPh5oo715z5DIWAeQlhMDsWXXQV4hwt"`, `liteSignKeySalt = "185672dd44712f60bb1736df5a377e82"`.
  - Spoofs Android UA `"Android15-1070-11083-46-0-DiscoveryDRADProtocol-wifi"`, headers `kg-rc`, `kg-thash`, `kg-rec`, `kg-rf`, `x-router`, and a 31-digit random device `mid`.
  - Signs every request with `signatureAndroid = MD5(liteSalt + sorted("k=v") + body + liteSalt)` and stream URLs with `signKey = MD5(hash + liteSignKeySalt + 3116 + mid + userid)`.
- **Endpoints**:
  - QR Login: `login-user.kugou.com/v2/qrcode`, `/v2/get_userinfo_qrcode` (Keychain `kugou.session.v1`); VIP check `kugouvip.kugou.com/v1/get_union_vip?busi_type=concept`.
  - Browse/Search: `m.kugou.com/plist/index&json=true`, `gateway.kugou.com/api/v3/{rank/list,rank/song,special/song}` (`x-router: mobilecdn.kugou.com`), `gateway.kugou.com/v2/search/song` (`x-router: complexsearch.kugou.com`).
  - Streams: `gateway.kugou.com/v5/url` (`x-router: trackercdn.kugou.com`), cascading `flac (sqHash) -> 320 (hqHash) -> 128 (stdHash)` with `IsFreePart=0`, falling back to `IsFreePart=1` (60s trial, `isTrial=true`) when VIP-gated.
- **PrismFlow Verdict (Tier 3 — Do Not Embed)**: Shipping hardcoded third-party Lite client signing salts violates PrismFlow's compliance policy (`docs/DESKTOP-LYRICS.md:15`), breaks when Kugou rotates salts, and carries App Store rejection risk. Keep Kugou **catalog search** on the public `songsearch.kugou.com/song_search_v2` endpoint and leave custom Kugou streams to user-imported `LxSource` / `LxSourceEngine` scripts.

---

### 2.5 Cross-Platform Audio Fallback & Scoring

- **iOS (`NativeMusicHub.swift:253-384`)**:
  - Fallback chains: `NetEase -> QQ -> Kugou -> NE trial`; `QQ -> Kugou -> NetEase`; `Kugou -> QQ -> NetEase -> KG trial`; `iTunes -> (systemMusicPlayer in PlayerStore.swift:653) -> NetEase -> QQ -> Kugou -> 30s iTunes preview -> DemoClock`.
  - Ranks cross-platform candidates via `NativeLyricsMatcher.rankTcrrryCandidates` and skips `isTrial == true` candidates unless no full track exists.
- **Node Server (`server/bridge.mjs:419-559,1303-1399`)**:
  - Searches QQ + NetEase in parallel, ranks with `scoreTrackCandidate` (threshold `>= 120`, penalizing unofficial UGC tags like `"正式版"`, `"完整版"`, `"抖音"`, `"0.8"`, and spoofed artist names like `"周杰伦."`), tries top 6 candidates, and serves audio through an HTTP Range proxy that auto-refreshes expired CDN URLs on HTTP 403/410.

---

## 3. GlowMusic Lyrics Sources Deep Dive (All 8 Sources)

### 3.1 Master Comparison Table

| # | Source | Format & Precision | Translations / Roma | Auth / Key Requirement | Mobile Tier | Desktop Tier | GlowMusic File:Line |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| 1 | **LunaBeat TTML Hub** | Word-synced TTML (**P3**) | Inline `x-translation` + `<itunes:translations>` | **None (100% public)** | **Tier 1** | **Tier 1** | `NativeLyricsService.swift:24,1484-1648`; `lyricsFetcher.mjs:35,190-284` |
| 2 | **Zennmn `am-lyrics`** | Word-synced TTML (**P3**) | Inline `x-translation` + `<itunes:translations>` | **None (100% public)** | **Tier 1** | **Tier 1** | `NativeLyricsService.swift:25-34,1650-1809`; `lyricsFetcher.mjs:38-48,288-382` |
| 3 | **AMLL TTML DB (Static)** | Word-synced TTML (**P3**) | Inline `x-translation` + `<itunes:translations>` | **None (100% public)** | **Tier 1** | **Tier 1** | `NativeLyricsService.swift:35-38,1811-1842`; `lyricsFetcher.mjs:50-53,386-406` |
| 4a | **QQ Music (Public LRC)** | Line-synced LRC (**P2**) | `trans` Chinese LRC | **None** (`Referer: https://y.qq.com/`) | **Tier 1** | **Tier 1** | `NativeLyricsService.swift:54,2180-2239`; `platformProviders.mjs:320-385` |
| 4b | **QQ Music (Encrypted QRC)** | Word-synced QRC (**P3**) | `<contentts>` encrypted trans + roma | **Non-standard 3DES key** (`!@#)(*$%123ZXC!@!@#)(NHL`) | **Do Not Ship** | **Tier 2** *(already present; fix decoder bug!)* | `NativeLyricsCrypto.swift:389-612`; `qqQrc.mjs:1-242` |
| 5a | **Kugou (Public LRC)** | Line-synced LRC (**P2**) | None / plain Base64 LRC | **None (100% public)** | **Tier 1** | **Tier 1** | `NativeLyricsService.swift:2243-2342`; `platformProviders.mjs:602-628,731-793` |
| 5b | **Kugou (Encrypted KRC)** | Word-synced KRC (**P3**) | `[language:<b64 JSON>]` trans & roma | **16-byte XOR key** + zlib | **Do Not Ship** | **Tier 2 (Opt-In Ref)** | `NativeLyricsCrypto.swift:14-17,310-327`; `fallbackParser.mjs:384-409,507-535` |
| 6a | **NetEase (Direct Plaintext)** | Word-synced YRC (**P3**) / LRC (**P2**) | `ytlrc` / `tlyric` (+ `±12s` YRC<->LRC bridge) | **None (100% public)** | **Tier 1** | **Tier 1** | `NativeLyricsService.swift:2346-2470`; `platformProviders.mjs:389-540` |
| 6b | **NetEase (EAPI)** | Word-synced YRC (**P3**) / LRC (**P2**) | `ytlrc` / `tlyric` | **AES-128-ECB key** (`e82ckenh8dichen8`) | **Do Not Ship** | **Tier 2 (Opt-In Ref)** | `NativeLyricsCrypto.swift:331-387`; `platformProviders.mjs:541-594` |
| 7 | **Soda / 汽水音乐** | KRC/LRC (**P3/P2**) | `translations.cn` / `zh` | **Spoofed Android IDs** on search (`aid=386088`) | **Do Not Ship** | **Tier 2 (Low Priority)** | `NativeLyricsService.swift:2519-2594`; `platformProviders.mjs:639-688,710-730` |
| 8 | **LRCLIB** | Line-synced LRC (**P2**) | None | **None (100% public)** | **Tier 1** | **Tier 1** | `NativeLyricsService.swift:2598-2638`; `lyricsFetcher.mjs:595-640` |

---

### 3.2 Detailed Endpoint, Mirror, Cache & Crypto Specifications

#### Source 1: LunaBeat TTML Hub (Tier 1 — Public Word-Synced TTML)
- **Manifest**: `GET https://2755337087.github.io/ttml-hub/api/v1/manifest.json`
- **Index**: Follows the relative `songs` path in the manifest (e.g. `lunabeat-songs.json`) -> caches on disk (`7 days` iOS / `12 hours` Node), single-flight coalesced, bounded `<= 8 MB`.
- **O(1) Indexing (`NativeLyricsService.swift:1505-1580`)**: Builds two in-memory hash maps at index load:
  1. `appleMusicId -> [SongEntry]` (direct O(1) lookup from iTunes `appleMusicIds`!)
  2. `normalizedTitle -> [SongEntry]` (fallback candidate pool scored via `scoreCatalogEntry >= 92`).
- **Fetch**: `GET {manifestBaseUrl}/{song.path}` -> raw TTML XML.
- **China Network Caveat**: `2755337087.github.io` can stall in Mainland China — enforce `<= 4.0s` timeout and `180s` host transport cooldown so it never blocks fast China providers.

#### Source 2: Zennmn `am-lyrics` (Tier 1 — Public Word-Synced TTML)
- **Mirrors (tried in order with `180s` host cooldown)**:
  1. `https://fastly.jsdelivr.net/gh/Zennmn/am-lyrics@main/`
  2. `https://cdn.jsdelivr.net/gh/Zennmn/am-lyrics@main/`
  3. `https://raw.githubusercontent.com/Zennmn/am-lyrics/main/`
- **Index**: `{mirror}index.json` (7-day disk cache, `<= 8 MB`, O(1) `appleMusicId` & normalized title hash maps).
- **Fetch**: `{mirror}{urlPathEncoded(entry.path)}` -> raw TTML XML.

#### Source 3: AMLL TTML DB Static jsDelivr (Tier 1 — Best-Effort Fallback Behind `api.amll.dev`)
- **Upstream Note**: The community repository moved from `Steve-xmh/amll-ttml-db` to `amll-dev/amll-ttml-db`. jsDelivr currently follows GitHub's redirect, but PrismFlow should try `amll-dev` first and fall back to `Steve-xmh` (allowlisting redirects strictly across `fastly.jsdelivr.net`, `cdn.jsdelivr.net`, `raw.githubusercontent.com`).
- **Endpoints (top 2 `appleMusicIds` from iTunes lookup)**:
  1. `https://fastly.jsdelivr.net/gh/amll-dev/amll-ttml-db@main/am-lyrics/{appleMusicId}.ttml`
  2. `https://cdn.jsdelivr.net/gh/amll-dev/amll-ttml-db@main/am-lyrics/{appleMusicId}.ttml`
  3. Fallback `Steve-xmh/amll-ttml-db@main/am-lyrics/{appleMusicId}.ttml`
- **Important**: Always keep PrismFlow's existing `https://api.amll.dev/v1/lyrics/` API primary; treat static jsDelivr as a best-effort fallback, and **NEVER trip the `180s` host cooldown on HTTP `404`** (a missing song ID is not a host outage!).

#### Critical TTML Parsing Discovery: Dual Translation Schemas
GlowMusic's TTML fixtures (`tests/fixtures/ttml/01-*.ttml`, `02-*.ttml:11-23`) and `MetalLyricParser.swift:218-235` prove that Apple Music / LunaBeat / Zennmn / AMLL TTML files carry translations in **TWO distinct XML schemas**:
1. **Inline Role Spans**:
   ```xml
   <p begin="00:12.000" end="00:15.500">
     <span begin="00:12.000" end="00:12.800">Hello </span>
     <span begin="00:12.800" end="00:15.500">world</span>
     <span ttm:role="x-translation" xml:lang="zh-Hans">你好世界</span>
   </p>
   ```
2. **Apple `<head><metadata><itunes:translations>` Side-Table** (namespace `http://music.apple.com/lyric-ttml-internal`):
   ```xml
   <head><metadata>
     <iTunesMetadata xmlns="http://music.apple.com/lyric-ttml-internal">
       <translations>
         <translation type="subtitle" xml:lang="zh-Hans">
           <text for="L1">你好世界</text>
         </translation>
       </translations>
     </iTunesMetadata>
   </metadata></head>
   <body><div>
     <p begin="00:12.000" end="00:15.500" itunes:key="L1">...</p>
   </div></body>
   ```
> **Parser Requirement for ALL 3 Platforms**: Capture BOTH schemas strictly into `TimedLyric.translation` / `LyricLineModel.Translation` (preferring `zh-Hans`/`zh-CN`/`zh` when multiple languages exist), while **keeping main vocal `text` and `words`/`segments` 100% pure** (never appending translations or `x-bg` background vocals into the primary karaoke sweep text) and keeping DTD/XXE prohibition + `depth <= 32` bounds intact.

#### Source 4: QQ Music (Tier 1 Public Plain LRC vs Tier 2 Encrypted QRC)
- **Catalog Search (Tier 1)**: `GET https://shc6.y.qq.com/soso/fcgi-bin/client_search_cp?new_json=1&w={q}&p=1&n=20&format=json` (fallback `shc.y.qq.com`, `search_for_qq_cp`, `c.y.qq.com/splcloud/fcgi-bin/smartbox_new.fcg`).
- **4a. Public Plain LRC (Tier 1 — Mobile & Desktop)**:
  - `GET https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg?songmid={mid}&format=json&nobase64=1&trans=1&g_tk=5381&loginUin=0&hostUin=0&inCharset=utf8&outCharset=utf-8&platform=yqq.json&needNewCode=0`
  - **CRITICAL `-1310` `Referer` Nuance**: `docs/QQ-LYRICS.md:6` previously recorded `HTTP 200, retcode: -1310, empty lyric` when calling `fcg_query_lyric_new.fcg` without browser origin headers. Both GlowMusic (`NativeLyricsService.swift:54`) and Desktop PrismWave (`LyricsService.cs:976-980`) confirm that sending **`Referer: https://y.qq.com/`** + **`Origin: https://y.qq.com`** resolves `-1310` on public tracks!
  - **Response Cleanup**: Strip optional JSONP wrapper `MusicJsonCallback(...)`, unescape HTML entities (`&apos;`, `&#39;`, `&quot;`, `&amp;`, `&#10;`), strip `"//"` placeholder rows and copyright disclaimers (`"QQ音乐享有本翻译作品的著作权"`, `"TME享有本翻译作品的著作权"`), and **never** map non-zero `retcode`/`code` with empty `lyric` to definitive `.notFound` (map to `.unavailable(.provider)`).
- **4b. Encrypted QRC (Tier 2 — Desktop / Opt-In Reference ONLY)**:
  - Endpoints:
    1. Legacy XML: `POST https://c.y.qq.com/qqmusic/fcgi-bin/lyric_download.fcg` (`version=15&miniversion=82&lrctype=4&roma=1&musicid={numericSongId}`, `Referer: https://c.y.qq.com/`), extracting CDATA hex inside `<content>` (main QRC) and `<contentts>` (Chinese translation LRC/QRC).
    2. Modern MusicU (used by Desktop PrismWave `LyricsService.cs:787-824`): `POST https://u.y.qq.com/cgi-bin/musicu.fcg` (`music.musichallSong.PlayLyricInfo.GetPlayLyricInfo`, `crypt: 1, qrc: 1, trans: 1, roma: 1, songID: numericId`).
  - **Exact Cipher Spec (`server/providers/qqQrc.mjs:29-242`, `NativeLyricsCrypto.swift:389-612`, derived from MIT `WXRIW/QQMusicDecoder`)**:
    - 24-byte key: `!@#)(*$%123ZXC!@!@#)(NHL` (hex `21402329282A24253132335A5843214021402329284E484C`).
    - **NOT standard FIPS 46-3 3DES!** Three mandatory deviations:
      1. **Little-endian 32-bit word byte ordering** during bit extraction and inverse permutation (`index = offset + (bit / 32) * 4 + 3 - ((bit % 32) / 8)`).
      2. **Two historical S-box deviations**: `SBOX[1][23] = 15` (standard DES S2 is `14`) and `SBOX[3][53] = 10` (standard DES S4 is `11`).
      3. **Subkey order**: `[K3(offset 16, decrypt), K2(offset 8, encrypt), K1(offset 0, decrypt)]` applied per 8-byte ECB block.
    - **Decompression**: Zlib inflate on decrypted bytes; if trailing 1–7 zero-padding bytes trigger strict deflate rejection, trim up to 7 trailing `0x00` bytes one at a time while preserving zlib Adler-32 checksum verification (`qqQrc.mjs:211-228`).
    - **Payload**: Extract `LyricContent="..."` XML attribute -> QRC syntax `[lineStartMs,lineDurMs]word(wordStartMs,wordDurMs)` -> normalize to internal word-timed model.

#### Source 5: Kugou Music (Tier 1 Public Plain LRC vs Tier 2 Encrypted KRC)
- **Discovery (Tier 1)**:
  1. `GET https://songsearch.kugou.com/song_search_v2?keyword={q}&page=1&pagesize=15&platform=WebFilter` -> yields `FileHash`, `Duration` (seconds), `AlbumID`, `EMixSongID`.
  2. `GET https://krcs.kugou.com/search?ver=1&man=yes&client=mobi&keyword={title}&duration={ms}&hash={hash}&album_audio_id={id}` -> yields `candidates[]` with `{ id, accesskey, score, duration }`.
- **5a. Public Plain LRC (Tier 1 — Mobile & Desktop)**:
  - `GET https://lyrics.kugou.com/download?ver=1&client=pc&id={id}&accesskey={accesskey}&fmt=lrc&charset=utf8`
  - Response JSON `content` is **standard Base64-encoded UTF-8 LRC** (zero decryption key! Use MIME-tolerant Base64 decoding and cap decoded length).
- **5b. Encrypted KRC (Tier 2 — Desktop / Opt-In Reference ONLY)**:
  - Same endpoint with `fmt=krc` -> Base64 decode -> verify 4-byte ASCII magic `"krc1"` (`[0x6B, 0x72, 0x63, 0x31]`) -> XOR remaining payload cyclically with 16-byte key `[0x40, 0x47, 0x61, 0x77, 0x5E, 0x32, 0x74, 0x47, 0x51, 0x36, 0x31, 0x2D, 0xCE, 0xD2, 0x6E, 0x69]` (`NativeLyricsCrypto.swift:14-17,310-327`) -> zlib inflate -> parse KRC `[lineStartMs,lineDurMs]<wordOffsetMs,wordDurMs,0>word` + embedded `[language:<base64 JSON>]` (`content[].type == 1` = line translations, `type == 0` = per-word romanization).

#### Source 6: NetEase Cloud Music (Tier 1 Direct Plaintext YRC/LRC vs Tier 2 EAPI)
- **Search (Tier 1)**: `POST https://music.163.com/api/cloudsearch/pc` (`s={q}&type=1&limit=30&offset=0`, `Referer: https://music.163.com/`). Note: responses frequently return `Content-Type: text/plain; charset=utf-8` (not `application/json`) and `{"code":200,"result":{}}` (omitting `songs`) on zero-hit overseas queries!
- **6a. Direct Plaintext YRC/LRC (Tier 1 — Mobile & Desktop)**:
  - Primary: `GET https://music.163.com/api/song/lyric/v1?id={id}&cp=false&tv=-1&lv=-1&rv=-1&kv=-1&yv=-1&ytv=-1&yrv=-1`
  - Fallback: `GET https://music.163.com/api/song/lyric?os=pc&id={id}&lv=-1&kv=-1&tv=-1&yv=-1&rv=-1` (`NativeLyricsService.swift:2415-2448`)
  - **Parsing Rules**:
    - Strip JSON metadata/credit lines (`{"t":0,"c":[{"tx":"作词: ..."}]}`) from BOTH `yrc`/`lrc` and `ytlrc`/`tlyric`!
    - Detect instrumental markers (`"纯音乐"`, `"请欣赏"`) even inside timestamped lines -> return `.unavailable(.instrumental)` (never `parse=invalid`).
    - Treat empty `yrc`/`lrc` without `nolyric` as `.unavailable(.notFound)` (never `parse=invalid`).
    - **YRC<->LRC Translation Bridge (`NativeLyricsService.swift:2465-2510`, `platformProviders.mjs:510-560`)**: When `yrc` exists without `ytlrc` (only `tlyric` aligned to `lrc` timestamps), align `tlyric` lines to `yrc` lines by matching normalized text across `lrc` within a `±12s` window, then monotonic timestamp match (`±1.35s`).
- **6b. EAPI YRC (Tier 2 — Desktop / Opt-In Reference ONLY)**:
  - `POST https://interface.music.163.com/eapi/song/lyric/v1` (`params` = uppercase hex of AES-128-ECB with key `"e82ckenh8dichen8"` over `"{apiPath}-36cd479b6b5-{jsonBody}-36cd479b6b5-{md5('nobody' + apiPath + 'use' + jsonBody + 'md5forencrypt')}"`; `NativeLyricsCrypto.swift:331-387`).
  - Only needed as a secondary race if NetEase throttles direct plaintext `/api/song/lyric`; **do not embed the EAPI AES key in mobile IPAs/APKs**.

#### Source 7: Soda / 汽水音乐 (Tier 2 — Low Priority / Do Not Embed on Mobile)
- **Search**: `GET https://api.qishui.com/luna/search/track` requires hardcoded spoofed Android device parameters (`aid=386088`, `iid=2204957404569386`, `device_id=2204957404565290`, `device_model=ABR-AL80`, `NativeLyricsService.swift:2519-2565`).
- **Lyrics**: `GET https://beta-luna.douyin.com/luna/h5/seo_track?track_id={id}&device_platform=web` (public H5 SEO JSON returning KRC/LRC + `translations.cn`/`zh`).
- **Verdict**: Fragile anti-bot / spoofed-device-ID dependency; **skip on mobile** and keep low-priority / opt-in only on Desktop.

#### Source 8: LRCLIB (Tier 1 — Public International LRC)
- **Endpoints**: `GET https://lrclib.net/api/get` & `GET https://lrclib.net/api/search?track_name=...&artist_name=...&album_name=...` (zero auth, line-synced LRC, strong coverage for Western/indie catalogs). Already integrated across PrismWave Desktop, iOS, and Android.

---

## 4. Matching, Scoring, Translation Backfill & Racing Architecture

GlowMusic's high accuracy comes as much from its **matching, guardrails, and racing pipeline** as from its raw providers:

### 4.1 Candidate Matching & Quality Gates (`NativeLyricsMatcher.swift:1-1414`, `tcrrryMatch.mjs:1-889`)
1. **37 Timing-Shift Edition Tags (Word-Boundary Safe)**:
   - Tracks mismatched editions (e.g., `live`, `remix`, `acoustic`, `instrumental`, `karaoke`, `demo`, `dj`, `sped up`, `slowed`, `nightcore`, `reverb`, `cover`, `mashup`, `radio edit`, `extended`, `orchestral`, `piano`, `ver`, `现场`, `翻唱`, `伴奏`, `混音`, `加速`, `降速`, `纯音乐`, `电音`, `独唱`, `合唱`, etc.).
   - Uses ASCII word-boundary matching (`containsEditionKeyword`) so `"demo"` does **not** falsely reject `"Demon Slayer"`, and `"dj"` does not reject `"adjacent"`.
   - Rejects or heavily penalizes candidates whose edition-tag set disagrees with the requested track.
2. **Duration Tolerance & Multi-Query Search Plans (`tcrrrySearchPlans`)**:
   - Hard reject if `|candidateDuration - targetDuration| > 18s` (when both are known); tiered bonus for `<= 2s`, `<= 5s`, `<= 10s`.
   - Generates deduplicated fallback query plans: `(Simplified Title + Artist) -> (Original Title + Artist) -> (Core Title without parentheticals + Artist) -> (Core Title only)`.
3. **Instrumental / Credit-Only Guard & `isRichWordHit` Gate**:
   - Strips composer/lyricist/arranger header lines before counting real lyric lines.
   - Only accepts a word-synced hit as "rich" (`isRichWordHit`) when:
     ```text
     precision == 3 && lyricLines >= 6 && wordCoverage >= 0.55 && totalWords >= 20
     ```
   - Prevents broken 2-line preview/credit word-lyrics from beating a complete full-song LRC or TTML!

### 4.2 O(L+T) Monotonic Chinese Translation Backfill (`fallbackParser.mjs:537-982`, `NativeLyricsService.swift:815-1020`)
1. **Trigger Condition**: Winning word-synced lyrics are non-Chinese without translations:
   ```text
   foreignCharCount >= 24 && (hanCharCount / totalLetterCount) < 0.25
   ```
2. **Zero-RTT Parallel Reuse + Bounded Grace**:
   - When a foreign TTML/YRC wins the race without translations, **emit the word-synced lyrics to the UI immediately** (`onProvisionalLines` / `preview`) and grant already-in-flight NetEase/QQ tasks a short bounded grace window (`<= 1.2s`) to deliver `tlyric`/`trans` without launching extra network requests!
3. **Monotonic Two-Pointer Alignment (`±1.35s`)**:
   - Walks sorted target lyric lines `L` and sorted translation lines `T` in **O(L + T)** time, matching each line to the closest monotonic translation within `±1350 ms` (filtering `"//"` and copyright footers).
4. **Background Backfill Cooldowns**: `failed -> 10 min`, `unavailable -> 24 h` (preventing repeated retries on untranslated tracks).

### 4.3 Parallel Branch Racing & `180s` Per-Host Cooldown (`NativeLyricsService.swift:199-460`)

```text
Step 0   : Direct Track-ID Fast Path (ne:<id>, qq:<mid>)
           └─ Rich P3 hit? -> Return immediately (P2 retained as fallback)
           │
Step 0.5 : iTunes Search (hk -> tw -> us) + CN Lookup (zh_cn)
           └─ Produces appleMusicIds[], duration, Simplified Chinese localizedQuery
           │
Race     : ┌─ Branch A (Apple/Community TTML): parallel(AMLL API, LunaBeat, Zennmn, AMLL Static jsDelivr)
           └─ Branch B (China Platforms)     : parallel(NetEase YRC, QQ LRC[/QRC], Kugou LRC[/KRC])
           ├─ Early return after 350ms grace once Branch B gets Rich P3 (0.65s grace to prefer TTML)
           └─ Foreign Rich P3 without ZH trans? -> Emit immediately + <= 1.2s grace for Branch B trans backfill
           │
Fallback : Localized CN re-query (if original query was non-CN) -> parallel(LRCLIB, GDStudio [fallback-only])
```

- **Per-Host Circuit Breaker (`180s` Cooldown, `F37`)**:
  - Transport failures (DNS, TLS, TCP reset, HTTP 5xx, timeout) place **that host** into a `180s` cooldown (with single-flight probe upon expiry).
  - **CRITICAL RULE**: **NEVER trip the `180s` cooldown on HTTP `404` or `CancellationError`!** Missing song files on jsDelivr/GitHub Pages are normal per-track misses, not host outages.

---

## 5. Multi-Platform PrismFlow Gap Analysis (Exact `file:line` Audit)

### 5.1 Desktop PrismWave (`PrismWave.Core/Services/Implementations/`)

Desktop PrismWave already has a strong foundation (`LyricsService.cs`, `AmllLyricsClient.cs`, `OnlineProviderService.cs`, `OnlinePlaybackResolver.cs`, `MusicSources.cs`, `LxSource.cs`, `PlaybackService.HitsSession.cs`), **but forensic inspection uncovered 6 concrete bugs & gaps**:

1. **[CRITICAL BUG] `QqQrcDecoder.cs:27-32` Uses Standard .NET `TripleDES` Instead of QQ's Non-Standard DES**:
   - `QqQrcDecoder.cs:27-32` instantiates standard `System.Security.Cryptography.TripleDES.Create()` (`CipherMode.ECB`, `PaddingMode.None`).
   - Real QQ QRC payloads from both `GetPlayLyricInfo` (`LyricsService.cs:778-858`) and `lyric_download.fcg` (`LyricsService.cs:860-905`) use Tencent's **little-endian 32-bit DES with 2 modified S-box entries (`SBOX[1][23]=15`, `SBOX[3][53]=10`) and `[K3 dec, K2 enc, K1 dec]` schedule** (`qqQrc.mjs:40-162,230-241`).
   - Standard `TripleDES` produces corrupt plaintext that fails `ZLibStream` (`InvalidDataException`), silently dropping QRC back to plain LRC!
   - **Fix**: Port `qqQrc.mjs:31-242` (MIT `QQMusicDecoder`) cleanly into `QqQrcDecoder.cs` (pure managed C# arrays, zero native deps, ~140 LOC) + add trailing zero-byte trim retry before zlib inflate!
2. **[HIGH BUG] QQ Search Calls Broken `c.y.qq.com/soso` (`OnlineProviderService.cs:1299-1305` & `LyricsService.cs:704-716`)**:
   - Both files hit `https://c.y.qq.com/soso/fcgi-bin/client_search_cp` (which returns HTTP 500!), leaving Desktop reliant on `smartbox_new.fcg` (which omits album, duration, and `media_mid`).
   - **Fix**: Switch host to `shc6.y.qq.com` with `shc.y.qq.com` fallback (keeping `smartbox_new.fcg` as final fallback), strip JSONP, decode GB18030/UTF-8, and parse `file.media_mid`.
3. **[HIGH] QQ & NetEase Stream Resolution Gaps (`OnlineProviderService.cs:1417-1463, 1537-1589`)**:
   - `ResolveQqAsync` (`:1537-1589`) uses legacy `GET u.y.qq.com/cgi-bin/musicu.fcg?format=json&data=...` with no `comm` (`ct=24, cv=0`), no `media_mid`, and no `F000`/`M800`/`M500`/`C400` quality cascade.
   - `ResolveNeteaseAsync` (`:1417-1463`) uses legacy `GET /api/song/enhance/player/url?br=320000` without `POST interface3.music.163.com/api/song/enhance/player/url/v1` (`level=hires|lossless|exhigh|standard`) or `freeTrialInfo != null` 30s VIP trial detection.
4. **[HIGH] TTML Coverage & Translation Drops (`AmllLyricsClient.cs:8-177`, `AmllTtmlParser.cs:57,91-92`)**:
   - `AmllLyricsClient` only calls `https://api.amll.dev/v1/lyrics/`. It lacks **LunaBeat TTML Hub**, **Zennmn `am-lyrics`**, **AMLL static jsDelivr**, and **iTunes `hk->tw->us` + `cn` `appleMusicId` lookup**.
   - `AmllTtmlParser.cs:57,91-92` discards all secondary spans (`IsSecondary`) including `ttm:role="x-translation"`, and does not read `<head><metadata><itunes:translations>`.
5. **[HIGH] Missing Translations, Kugou & Backfill in `LyricsService.cs` (`:468-516, 778-950`)**:
   - `FetchNeteaseLyricsAsync` (`:468-516`) hits only `/api/song/lyric/v1` (no `/api/song/lyric?os=pc` fallback) and ignores `ytlrc`/`tlyric`.
   - `FetchQqMusicUQrcLyricsAsync` (`:778-858`), `FetchLegacyQqQrcLyricsAsync` (`:860-905`), and `FetchQqLineLyricsAsync` (`:907-950`) ignore `trans` / `<contentts>` (`FetchQqLineLyricsAsync` doesn't even pass `trans=1`!).
   - No Kugou LRC/KRC provider, no O(L+T) monotonic Chinese translation backfill, no 37-tag edition matcher, and no `180s` per-host transport cooldown.
6. **[GOOD — KEEP] Sandboxed Backup/LX Architecture (`MusicSources.cs:16-80`, `LxSource.cs:12-80`)**:
   - PrismWave's Jint-sandboxed `LxSource` with SSRF-protected `ConnectCallback` is the right place for power users wanting custom/unofficial Kugou/VIP scripts — keep Kugou Concept (`appid=3116`) out of PrismWave core!

### 5.2 PrismFlow iOS (`ios/PrismFlow/`) & Real-Device Log (`1.txt`)

| Finding | Exact Location | Symptom / Root Cause | Tier-1 Fix (Round 9) |
| :--- | :--- | :--- | :--- |
| **QQ Search HTTP 500 & Legacy Vkey** | `Online/DirectChinaProviders.swift:718-741, 860` | Calls `c.y.qq.com/soso/fcgi-bin/client_search_cp` (HTTP 500); `resolveQQDirect` omits `media_mid` & batched `POST musicu.fcg` dual `comm`. | Migrate to `shc6.y.qq.com`/`shc.y.qq.com`, parse `mediaMid`, batch `F000/M800/M500/C400` in 1 POST per `comm` (keeping `Referer`-only stream headers & `<520 KB`/`8_500 B/s` trial guard). |
| **NetEase `parse=invalid` (`1.txt:68,74`)** | `Lyrics/DesktopNetEaseLyrics.swift:154-158, 183, 226-257, 440` | Fails `failure=parse` on empty `result: {}` (overseas Radio queries), `>30` rows, empty `lrc`/`yrc`, and JSON-credit-only `{...}` payloads; lacks `/api/song/lyric?os=pc` fallback and drops `ytlrc`/`tlyric` (even though `TimedLyric.translation` already exists at `Models/LyricsModels.swift:21`). | Return `[]` on empty `result`, slice `prefix(30)`, strip `{...}` credits, map empty/`"纯音乐"` to `.notFound`/`.instrumental`, add `/api/song/lyric?os=pc` fallback, merge `ytlrc`/`tlyric`. |
| **GDStudio `rate_limit` Storm (`1.txt:16,23,28,33,42,64`)** | `Lyrics/LyricCoordinator.swift:165`; `Online/GDStudioClient.swift` | Races `gdstudio-lyrics` eagerly on every track (unlike Android), triggering immediate HTTP 429 that also impacts shared cooldowns. | Demote `gdstudio-lyrics` strictly to fallback-only; split playback vs background/lyrics 429 cooldowns. |
| **TTML Translation Skip & Missing Community Hubs** | `Lyrics/AmllTtmlParser.swift:119-125`; `Lyrics/AmllOnlineLyrics.swift` | Skips `ttm:role="x-translation"` & `<itunes:translations>`; only queries `api.amll.dev`. | Parse BOTH translation formats into `TimedLyric.translation`; add `CommunityTtmlHubLyrics.swift` (LunaBeat + Zennmn + AMLL static jsDelivr + iTunes `hk->tw->us` + 7d disk cache + `180s` host cooldown) + `ChinaPublicLrcLyrics.swift` (QQ/Kugou LRC + `1.2s` provisional O(L+T) translation backfill). |
| **iOS NetEase FLAC Seeking** | `Audio/PlaybackEngine.swift` | NetEase CDN serves `.flac` with `Content-Type: audio/mpeg`, breaking `AVPlayer` seek. | Add `AVURLAssetPreferPreciseDurationAndTimingKey: true` + `AVURLAssetOverrideMIMETypeKey: "audio/flac"` (public iOS 17+ SDK) on `.flac` streams. |

### 5.3 PrismFlow Android (`app/src/main/java/io/github/shanbei2033/prismwave/nativeapp/`)

| Finding | Exact Location | Symptom / Root Cause | Tier-1 Fix (Round 9) |
| :--- | :--- | :--- | :--- |
| **NetEase `text/plain` & `parse=invalid`** | `catalog/DesktopNetEaseLyrics.kt:124-128,190,205-210,343`; `catalog/OfficialOnlineLyrics.kt:436` | Rejects `Content-Type: text/plain` JSON; throws `Invalid()` on `result: {}`, `>30` rows, empty `lrc`/`yrc`, or JSON credits; tight `+2s` duration clamp; omits `/api/song/lyric?os=pc` & `tlyric`. | Accept `application/json` OR `text/plain` (still rejecting `text/html`), handle empty `result`/credits/`"纯音乐"`, relax clamp to `+15s` + unfiltered fallback, add `/api/song/lyric?os=pc` & `ytlrc`/`tlyric`. |
| **GDStudio 429 Swallowing** | `catalog/GdStudioApi.kt:174, 285` | `search()` swallows 429 as empty list and `lookupLyrics()` ignores `THROTTLED` and keeps probing `kuwo`. | Add dedicated lyrics-only `60s+` cooldown honoring `Retry-After` on HTTP 429 and short-circuit `lookupLyrics()`. |
| **`TimedLyric` Missing `translation` + `AmllTtml` Namespace Skip** | `catalog/LocalLyrics.kt` (`TimedLyric`); `catalog/AmllTtml.kt:55-60` | `TimedLyric` lacks `translation: String? = null` (though `PrismLyric.translation` exists at `PrismUiContract.kt:137`); `AmllTtml.kt` drops non-TTML namespaces (`<itunes:translations>`) and `x-translation`. | Add `translation: String? = null` to `TimedLyric` (persisted in lyrics cache); capture both `<itunes:translations>` & inline `x-translation` into `TimedLyric.translation`. |
| **Release `BuildConfig` Gating + Missing Hubs/China LRC** | `app/build.gradle.kts:21-25`; `catalog/OnlineLyricSources.kt`; `catalog/PublicSearchRepository.kt` | `OWNER_WORD_LYRICS_DEFAULTS` & `PERSONAL_NETEASE_LYRICS` default to `false` in standard APKs; no LunaBeat/Zennmn/AMLL static/QQ LRC/Kugou LRC; QQ search uses `smartbox` only. | Make all Tier-1 public sources `available = true` in standard debug/release APKs; add `GlowMusicTtmlLyrics.kt` + `PublicChinaLyrics.kt` + `shc6.y.qq.com` search upgrade + `1.2s` provisional O(L+T) translation backfill. |

---

## 6. Actionable Integration Playbook

### 6.1 iOS (Swift — Round 9 Tier 1)
1. **`Lyrics/CommunityTtmlHubLyrics.swift` (New)**:
   - Shared single-flight iTunes `appleMusicId` resolver (`hk -> tw -> us`, never `country=cn`, in-memory LRU cache).
   - **LunaBeat TTML Hub** (`2755337087.github.io/ttml-hub`) + **Zennmn `am-lyrics`** (`fastly`/`cdn.jsdelivr.net`, `raw.githubusercontent.com`) + **AMLL Static jsDelivr** (`amll-dev/amll-ttml-db` -> `Steve-xmh` fallback).
   - 7-day atomic disk cache in `Caches/PrismFlow/LyricHubs/` (`<= 8 MB`, off `@MainActor`, `InFlightRequestCoalescer`), O(1) `appleMusicId` & normalized title maps, `<= 4.0s` timeout, `180s` per-host transport cooldown (never tripped on 404/cancel).
2. **`Lyrics/AmllTtmlParser.swift`**:
   - Extract both inline `<span ttm:role="x-translation">` and `<head><metadata><itunes:translations><itunes:translation><itunes:text for="L1">` matched to `<p itunes:key="L1">` into `TimedLyric.translation` while preserving pure `text`/`words` and XXE/DOCTYPE protections.
3. **`Lyrics/DesktopNetEaseLyrics.swift` & `Lyrics/ChinaPublicLrcLyrics.swift` (New)**:
   - Fix `1.txt` NetEase parse bugs, add `/api/song/lyric?os=pc` fallback, attach `ytlrc`/`tlyric`.
   - Implement Tier-1 QQ Public LRC (`shc6/shc.y.qq.com` -> `fcg_query_lyric_new.fcg?nobase64=1&trans=1` with `Referer: https://y.qq.com/` + `Origin: https://y.qq.com`, mapping non-zero `retcode` to `.provider`) & Kugou Public LRC (`songsearch.kugou.com` -> `krcs.kugou.com` -> `lyrics.kugou.com/download?fmt=lrc&charset=utf8`).
4. **`Lyrics/LyricCoordinator.swift`**:
   - Demote `gdstudio-lyrics` to fallback-only; wire thread-safe `LyricSourcePreferences` (`amll`, `unisonTtmlHubs`, `netEase`, `qqPublicLrc`, `lrclib`); emit foreign P3 hits immediately via `onProvisionalLines` with a `<= 1.2s` grace for in-flight NetEase/QQ O(L+T) monotonic Chinese translation backfill (`±1.35s`).
5. **`Online/DirectChinaProviders.swift` & `Audio/PlaybackEngine.swift`**:
   - Migrate QQ search to `shc6/shc.y.qq.com` (JSONP + UTF-8/GB18030 + `mediaMid`) and batch `POST u.y.qq.com/cgi-bin/musicu.fcg` dual `comm` (`ct=24, cv=0` -> `ct=11, cv=13050008`).
   - Add `AVURLAssetOverrideMIMETypeKey: "audio/flac"` + `AVURLAssetPreferPreciseDurationAndTimingKey: true` on `.flac` `AVURLAsset`s.

### 6.2 Android (Kotlin — Round 9 Tier 1)
1. **`catalog/LocalLyrics.kt` & `catalog/AmllTtml.kt`**:
   - Add `val translation: String? = null` to `TimedLyric`, wire into `PrismLyric.translation` and lyrics disk persistence.
   - Parse both `http://music.apple.com/lyric-ttml-internal` `<itunes:translations>` and inline `ttm:role="x-translation"` into `TimedLyric.translation` (preserving XXE/DOCTYPE blocking & `depth <= 32`).
2. **`catalog/GlowMusicTtmlLyrics.kt` & `catalog/PublicChinaLyrics.kt` (New)**:
   - Port LunaBeat + Zennmn + AMLL Static jsDelivr (`cacheDir/ttml-index-v1/`, 7-day atomic disk cache `<= 8 MB`, single-flight coalescing, shared iTunes `hk->tw->us` LRU cache, allowlisted HTTPS hosts, `180s` per-host cooldown never tripped on 404).
   - Port QQ Public LRC (`shc6/shc.y.qq.com` + `fcg_query_lyric_new.fcg` with `Referer`/`Origin`, HTML entity unescape, JSONP strip, copyright strip) & Kugou Public LRC (`java.util.Base64.getMimeDecoder()`), plus O(L+T) monotonic Chinese translation backfill (`±1.35s`, `<= 1.2s` provisional grace).
   - **ICU4C & AOSP Safety**: Escape literal `{`/`}`/`]` outside regex char classes, use `[\u4e00-\u9fff]` (never `\p{IsHan}`), and use `optNonNullString()`/`optIdString()`.
3. **`catalog/DesktopNetEaseLyrics.kt`, `catalog/OfficialOnlineLyrics.kt`, `catalog/GdStudioApi.kt`, `catalog/PublicSearchRepository.kt`**:
   - Accept `text/plain` JSON alongside `application/json`; fix empty `result: {}`, JSON credits, `"纯音乐"`, `+15s` clamp, `/api/song/lyric?os=pc` fallback, `ytlrc`/`tlyric` bridge.
   - Add lyrics-only `60s+` 429 cooldown in `GdStudioApi.kt`; upgrade QQ search in `PublicSearchRepository.kt` to `shc6.y.qq.com` with `smartbox_new.fcg` fallback.

### 6.3 Desktop PrismWave (C# / .NET WinUI — Tier 1 + Desktop Tier 2 Fixes)
1. **Immediate High-ROI Bug Fixes**:
   - **`QqQrcDecoder.cs`**: Replace standard `TripleDES.Create()` (`:27-32`) with the exact little-endian non-standard DES implementation (`SBOX[1][23]=15`, `SBOX[3][53]=10`, `[K3 dec, K2 enc, K1 dec]`) + trailing zero-byte trim before `ZLibStream`. This immediately restores real QQ QRC word-synced decryption on Windows!
   - **`OnlineProviderService.cs:1299` & `LyricsService.cs:705`**: Replace `c.y.qq.com/soso/fcgi-bin/client_search_cp` with `shc6.y.qq.com` -> `shc.y.qq.com` fallback (decoding UTF-8/GB18030 + JSONP + `file.media_mid`).
   - **`OnlineProviderService.cs:1417, 1537`**: Upgrade `ResolveNeteaseAsync` to `POST interface3.music.163.com/api/song/enhance/player/url/v1` with `freeTrialInfo != null` trial filtering, and upgrade `ResolveQqAsync` to batched `POST u.y.qq.com/cgi-bin/musicu.fcg` with dual `comm` (`ct=24, cv=0`) & `media_mid` quality cascade.
2. **Lyrics Coverage & Bilingual Upgrades**:
   - Add **LunaBeat TTML Hub**, **Zennmn `am-lyrics`**, **AMLL Static jsDelivr**, and **iTunes `hk->tw->us` + `cn` lookup** alongside `AmllLyricsClient.cs` (`180s` per-host cooldown, 7-day disk cache in `%LocalAppData%\PrismWave\ttml_index_cache\`).
   - Extend `LyricLineModel` + `AmllTtmlParser.cs` to capture both inline `ttm:role="x-translation"` and `<itunes:translations>`, and capture `ytlrc`/`tlyric` (NetEase), `trans`/`<contentts>` (QQ), and Kugou LRC/KRC (`fmt=lrc` Tier 1 or `fmt=krc` Tier 2 opt-in) with O(L+T) monotonic Chinese translation backfill (`±1.35s`).
   - Adopt the 37-tag word-boundary edition matcher and `isRichWordHit` quality gate in `LyricsService.cs`.
3. **Optional Future Desktop Companion Mode (Tier 3)**:
   - PrismWave can optionally integrate Windows WinRT SMTC (`GlobalSystemMediaTransportControlsSessionManager`) to display floating/fullscreen word-synced lyrics for external players (`AppleMusic.exe`, Spotify) in a dedicated read-only Companion Mode, cleanly separated from `MpvPlaybackEngine` & WASAPI audio routing.

### 6.4 Shared Lyrics Settings UI Contract & Honest Source Labels

Both iOS (`LyricsSettingsView`) and Android (`PrismLyricsSettingsScreen`) expose per-source toggles persisted locally and applied to both automatic racing and manual search. **Mobile UI labels MUST reflect Tier 1 honestly** (never claiming encrypted QRC/KRC on mobile):

| Canonical ID (`PrismLyricSourceIds`) | Honest Display Name (ZH / EN) | Precision | Tier |
| :--- | :--- | :--- | :--- |
| `amll` | AMLL 社区逐字 / AMLL Word-Synced | P3 TTML | Tier 1 |
| `lunabeat` | LunaBeat TTML Hub | P3 TTML | Tier 1 |
| `zennmn` | Zennmn AM Lyrics | P3 TTML | Tier 1 |
| `netease` | 网易云逐字 / NetEase YRC & LRC | P3 YRC / P2 LRC + ZH trans | Tier 1 |
| `qq` | **QQ 音乐 LRC** / **QQ Music LRC** | P2 LRC + ZH trans *(Desktop: QRC + LRC)* | Tier 1 (Mobile) |
| `kugou` | **酷狗 LRC** / **Kugou LRC** | P2 LRC *(Desktop: optional KRC)* | Tier 1 (Mobile) |
| `lrclib` | LRCLIB | P2 LRC | Tier 1 |
| `gdstudio` | GDStudio (备用 / Fallback) | P2 LRC (fallback-only) | Tier 1 |
| `unison` | Unison *(BuildConfig / private opt-in)* | P3 | Opt-in |

### 6.5 Security, Compliance & App Store / Sideload Guardrails
- **Zero Hardcoded Proprietary Keys in Mobile Binaries**: Never ship Tencent's QRC 3DES key, Kugou's KRC XOR key, Kugou Concept's MD5 salts, NetEase's EAPI AES key, or Soda's spoofed Android `iid`/`device_id` in PrismFlow iOS `.ipa` or Android `.apk`.
- **XML / Index Safety**: Strictly prohibit DTD/external entities (`DtdProcessing.Prohibit` / no external XML entities), bound XML nesting (`depth <= 32`), cap TTML hub index downloads (`<= 8 MB`), enforce HTTPS host allowlists, and never attach `Cookie`/`Authorization` to cached CDN audio stream requests.
- **Anti-Trial-Clip Poisoning**: Never trust upstream `isTrial: false` flags blindly (e.g. GlowMusic's `NativeQqService.swift:981` bug). Always reject HTTP `206` on full-file cache writes, verify `actualBytes >= expectedContentLength` and audio magic bytes, and enforce `>= 520_000` bytes AND `>= 8_500 B/s` for full tracks (`durationMs >= 90_000`) to block 30s 128k/320k VIP trials.
- **Privacy & Policy Switch**: Gate every new metadata, TTML hub, iTunes lookup, and public China LRC network request behind `OnlineMaterialsPolicy.isEnabled()` (iOS) / `onlineEnabled` (Android) / `OnlineModeEnabled` (Desktop).

---

## 7. References & Attribution

- **GlowMusic** (reference architecture inspected read-only): iOS native services (`NativeMusicHub.swift`, `NativeNeteaseService.swift`, `NativeQqService.swift`, `NativeKugouService.swift`, `NativeLyricsService.swift`, `NativeLyricsCrypto.swift`, `NativeLyricsMatcher.swift`, `AudioEngine.swift`, `PlayerStore.swift`, `MetalLyricParser.swift`) and Node server (`neteaseService.mjs`, `qqService.mjs`, `lyricsFetcher.mjs`, `providers/platformProviders.mjs`, `providers/qqQrc.mjs`, `providers/tcrrryMatch.mjs`, `providers/fallbackParser.mjs`, `bridge.mjs`, `macosMusicWorker.mjs`, `smtc-worker.ps1`).
- **QQMusicDecoder** by WXRIW (MIT License): reference documentation for QQ QRC's non-standard 3DES S-box deviations (Desktop reference only).
- **Open Community Lyrics Projects**: [AMLL TTML DB (`amll-dev/amll-ttml-db`)](https://github.com/amll-dev/amll-ttml-db), LunaBeat TTML Hub (`2755337087.github.io/ttml-hub`), [Zennmn `am-lyrics`](https://github.com/Zennmn/am-lyrics), and [LRCLIB](https://lrclib.net/).
- **PrismFlow & PrismWave Baselines**: [`docs/QQ-LYRICS.md`](./QQ-LYRICS.md), [`docs/AMLL-LYRICS.md`](./AMLL-LYRICS.md), [`docs/DESKTOP-LYRICS.md`](./DESKTOP-LYRICS.md), and `PrismWave.Core/Services/Implementations/{LyricsService,QqQrcDecoder,AmllLyricsClient,AmllTtmlParser,OnlineProviderService,OnlinePlaybackResolver,MusicSources,LxSource,PlaybackService.HitsSession}.cs`.
