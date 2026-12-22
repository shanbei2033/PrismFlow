# PrismWave Desktop (WinUI 3 & Avalonia) — AI-Ready Sync & Supercharge Guide

> **Purpose**: Standalone, drop-in engineering blueprint for the next AI agent or developer working inside the **Desktop `PrismWave`** repository (`src/PrismWave.Core`, `src/PrismWave.WinUI`, `src/PrismWave.Avalonia`).  
> **Scope**: Synchronizes every high-impact fix, song source upgrade, HD catalog/artwork pipeline, GlowMusic-grade TTML word-synced lyrics supercharge, caching/Radio reliability upgrade, China-network outage circuit-breaking, and FullPlay UI polish validated across **PrismFlow iOS & Android (`v0.2.0-beta.1` → `v0.2.0-beta.12` / Rounds 10–18)** directly onto exact `PrismWave` C# files, classes, and methods (audited against `PrismWave 2.7.1` commit `74ef9601`).  
> **Companion Reference**: See [`docs/GLOWMUSIC-SOURCE-LYRICS-REPORT.md`](./GLOWMUSIC-SOURCE-LYRICS-REPORT.md) for the complete forensic breakdown of GlowMusic's endpoints and crypto specs.

---

## AI Quick-Start & Hard Invariants

Before editing any file in `PrismWave`, note these repository facts and non-negotiable rules:

1. **Dual Desktop Frontends Sharing One Core**:
   - **`src/PrismWave.Core/`** — shared models, services, ViewModels, parsers, audio cache, HITS Radio, and lyrics engine.
   - **`src/PrismWave.WinUI/`** — Windows WinUI 3 UI (`FullPlayPage.xaml.cs`, `LyricsStageControl.xaml.cs`, `SettingsPage.xaml.cs`, etc.).
   - **`src/PrismWave.Avalonia/`** — Cross-platform macOS/Linux Avalonia UI (`RemoteCoverStore.cs`, `FullPlayBackdrop.cs`, `LyricsLinePresenter.cs`, etc.).
   - **Rule**: Any model/service fix belongs in `PrismWave.Core` (pure managed C#, zero Windows-only P/Invoke) so BOTH WinUI and Avalonia inherit it, and every UI update must be mirrored across both `PrismWave.WinUI` and `PrismWave.Avalonia`!
2. **Security & Compliance Boundaries**:
   - Keep `DtdProcessing.Prohibit`, `XmlResolver = null`, `MaxCharactersInDocument = 1_048_576`, and `Depth <= 32` on ALL XML/TTML parsing (`AmllTtmlParser.cs`).
   - Bound community TTML hub index downloads to `<= 8 MB`, enforce HTTPS host allowlists, and never follow redirects to non-allowlisted hosts.
   - Keep Kugou Concept Edition (`appid=3116` + proprietary MD5 salts) **OUT** of `PrismWave.Core` — power users already have the SSRF-hardened Jint sandbox in `src/PrismWave.Core/Services/Implementations/MusicSources.cs` & `LxSource.cs`.
   - Gate every new online metadata/TTML/cover request behind `SettingsSnapshot.OnlineModeEnabled` (`CanQuery`).
3. **Never Trip Circuit Breakers on HTTP `404` or Cancellation**:
   - Missing TTML files (`HTTP 404`) on jsDelivr / GitHub Pages / `api.amll.dev` are normal per-song misses — NEVER trigger a `180s` host cooldown on `404` or `OperationCanceledException`!

---

## 1. Executive Sync Matrix (`v0.2.0-beta.1` → `beta.4` / Round 10)

| Priority | Capability / Bug Fix (Validated in PrismFlow Mobile) | Exact Target Files in `PrismWave` | Verified Gap in Current `PrismWave` |
| :---: | :--- | :--- | :--- |
| **P0** | **iTunes HD Catalog & Cover Upgrade + Anti-Thumbnail Cache Fix** | `src/PrismWave.Core/Services/Implementations/CoverService.cs`<br>`src/PrismWave.Core/Services/Implementations/ItunesCatalogService.cs` *(new)*<br>`src/PrismWave.Core/Infrastructure/ArtworkUrlNormalizer.cs` *(new)*<br>`src/PrismWave.Avalonia/Controls/Media/RemoteCoverStore.cs` | `CoverService.cs:128` downloads `ThumbnailUrl` **before** `FullImageUrl`! `RemoteCoverStore.cs:36-44` only upgrades Deezer (`?size=xl`), ignoring `mzstatic.com`/NetEase/QQ/Kuwo/Kugou. No anti-thumbnail pixel guard or shared iTunes `appleMusicIds[]` + CN localization service. |
| **P0** | **Fix Broken QQ QRC Decryption (`TripleDES` vs Non-Standard DES)** | `src/PrismWave.Core/Services/Implementations/QqQrcDecoder.cs:27-32` | Uses standard .NET `TripleDES.Create()` instead of QQ's little-endian 32-bit DES with 2 modified S-boxes (`SBOX[1][23]=15`, `SBOX[3][53]=10`) -> real QRC responses fail `ZLibStream` (`InvalidDataException`) and silently drop to plain LRC! |
| **P0** | **GlowMusic-Grade TTML Word-Synced Lyrics Supercharge** (AMLL 4-path + LunaBeat + Zennmn + `180s` cooldown + Trad→Simp + 37-tag matcher) | `src/PrismWave.Core/Services/Implementations/AmllLyricsClient.cs`<br>`src/PrismWave.Core/Services/Implementations/CommunityTtmlLyricsClient.cs` *(new)*<br>`src/PrismWave.Core/Services/Implementations/LyricsService.cs`<br>`src/PrismWave.Core/Infrastructure/ChineseScriptNormalizer.cs` *(new)* | Only queries `api.amll.dev` (`qqMusicId`/`ncmMusicId`/`isrc`/search) — missing `get?appleMusicId=...`, missing live `amll-dev/amll-ttml-db` static fast paths (`ncm-lyrics`, `qq-lyrics`, `am-lyrics`), missing LunaBeat (`2,829` tracks) & Zennmn `am-lyrics`, missing Trad→Simp folding, missing `180s` host breaker. |
| **P0** | **Dual TTML Translations + Bilingual Model + O(L+T) Chinese Backfill** | `src/PrismWave.Core/Models/LyricsModels.cs:11-20`<br>`src/PrismWave.Core/Services/Implementations/AmllTtmlParser.cs:57,91-92`<br>`src/PrismWave.Core/Services/Implementations/LyricsService.cs:468-516,778-950`<br>`src/PrismWave.WinUI/Controls/Lyrics/LyricsStageControl.xaml.cs`<br>`src/PrismWave.Avalonia/Controls/Lyrics/LyricsLinePresenter.cs` | `LyricLineModel` lacks `Translation`; `AmllTtmlParser.cs:91-92` drops `ttm:role="x-translation"` and `<itunes:translations>`; NetEase ignores `ytlrc`/`tlyric` & `/api/song/lyric?os=pc`; QQ ignores `trans=1`/`<contentts>`; no Kugou LRC/KRC; no O(L+T) `±1.35s` Chinese backfill. |
| **P0** | **Fix Broken HTTP-500 QQ Search (`c.y.qq.com/soso` -> `shc6`/`shc`)** | `src/PrismWave.Core/Services/Implementations/OnlineProviderService.cs:1299-1305`<br>`src/PrismWave.Core/Services/Implementations/LyricsService.cs:704-716` | Both still call `https://c.y.qq.com/soso/fcgi-bin/client_search_cp` (HTTP 500!), leaving Desktop stuck on `smartbox_new.fcg` (no album/duration/`media_mid`). |
| **P1** | **NetEase/QQ Stream Upgrades + 30s VIP Trial Blocking + GDStudio Split Cooldown** | `src/PrismWave.Core/Services/Implementations/OnlineProviderService.cs:1417-1463,1537-1589,1759-1800` | NetEase uses legacy GET `player/url?br=320000` (no `freeTrialInfo` guard); QQ uses legacy GET `musicu.fcg` (no `comm`/`media_mid`/quality cascade); zero `<520 KB` / `<8_500 B/s` 30s VIP trial check; GDStudio lacks split playback/lyrics 429 cooldown. |
| **P1** | **`OnlineAudioCache` Hardening + Next-Track & HITS Pre-Caching** | `src/PrismWave.Core/Services/Implementations/OnlineAudioCache.cs:114-188,353-366`<br>`src/PrismWave.Core/Services/Implementations/PlaybackService.cs:496,636,786` | Accepts `application/octet-stream` without magic-byte check; no 30s trial rejection; `CreateTrackKey` omits VIP auth state (`-vip`); caches only current track (no `upcomingTracks(1)` or HITS `NextTrack` precache). |
| **P1** | **HITS Radio China-First Bypass + Live Progress/Mode UI Parity** | `src/PrismWave.Core/Services/Implementations/HitsService.cs:467`<br>`src/PrismWave.Core/ViewModels/Hits/HitsStatusViewModel.cs`<br>`src/PrismWave.Core/ViewModels/Hits/HitsStatusViewModel.Fallback.cs` | Plays overseas `api.audius.co` first with 900ms delayed fallback to only strict NetEase+Migu (`<= 2s`); no `NextTrack` cache prewarm; Radio FullPlay UI needs real elapsed/duration progress bar, seek-lock, and hidden playback mode button. |
| **P2** | **FullPlay Vivid Ambient Parity, Settings/EQ Labels & Apple Music Companion Blueprint** | `src/PrismWave.Core/Models/SettingsModels.cs`<br>`src/PrismWave.Core/ViewModels/Settings/SettingsViewModel.cs`<br>`src/PrismWave.Core/ViewModels/Settings/SettingsText.Equalizer.cs:5`<br>`src/PrismWave.WinUI/Views/Player/FullPlayPage.xaml.cs`<br>`src/PrismWave.Avalonia/Controls/Media/FullPlayBackdrop.cs` | Add per-source lyric toggles, align `"EQ"` / `"10段EQ"` labels, ensure zero dark scrim on FullPlay Lyrics/Queue, add optional WinRT SMTC (`AppleMusic.exe`) & macOS `osascript` (`Music.app`) companion lyric mode. |

---

## 2. [P0] Apple Music / iTunes HD Catalog & Cover Pipeline (Drop-In C# Spec)

### 2.1 Immediate Bug Fix: `CoverService.cs:128` (`ThumbnailUrl` First Bug)
In `src/PrismWave.Core/Services/Implementations/CoverService.cs:128`, `ApplyOnlineCoverAsync` currently attempts `result.ThumbnailUrl` **before** `result.FullImageUrl`, saving blurry thumbnails whenever the thumbnail succeeds!
- **Fix**: Reverse the priority order and pass every URL through `ArtworkUrlNormalizer.UpgradeToHd(...)`:
  ```csharp
  var urls = new[] { result.FullImageUrl, result.ThumbnailUrl }
      .Where(url => !string.IsNullOrWhiteSpace(url))
      .Select(ArtworkUrlNormalizer.UpgradeToHd)
      .Distinct(StringComparer.OrdinalIgnoreCase)
      .ToList();
  ```

### 2.2 Single-Source-of-Truth HD Artwork URL Normalizer (`src/PrismWave.Core/Infrastructure/ArtworkUrlNormalizer.cs`)
Replace the Deezer-only rule in `src/PrismWave.Avalonia/Controls/Media/RemoteCoverStore.cs:36-44` with a shared `ArtworkUrlNormalizer.UpgradeToHd(string url)` invoked by **both** `CoverService`, `OnlineProviderService`, `RemoteCoverStore` (Avalonia), and `CoverImageSourceConverter` / `StableCoverImage` (WinUI):

| CDN Host Pattern | Exact Upgrade Rule (Regex / Logic) | Safety Guardrails |
| :--- | :--- | :--- |
| `*.mzstatic.com/image/thumb/...` | Match `/(\d{2,4})x(\d{2,4})bb(?:-\d+)?\.(?:jpe?g\|png\|webp)$` -> replace with `/1200x1200bb.jpg` | **Upgrade ONLY when `Math.Max(w, h) < 1200`** (NEVER downgrade `1500x1500bb`/`3000x3000bb`!). |
| `*.music.126.net` | If query matches strictly `^\?param=(\d+)y(\d+)(?:&quality=\d+)?$` and `Math.Min(w, h) < 1000` -> strip resize query (returns native full-res original) or set `?param=1000y1000` | **NEVER rewrite** URLs containing signing/auth query params (`auth_key`, `token`, `sign`, `t`, `e`, `wsSecret`)! |
| `y.gtimg.cn`, `y.qq.com` | Replace `T00([12])R(?:68\|90\|120\|150\|180\|300\|500)x\d+` -> `T00$1R800x800` | Keep `M000{albummid}.jpg` intact; preserve `https://`. |
| `api.deezer.com/album/\d+/image` | Append `?size=xl` when query is empty | Already partially in `RemoteCoverStore.cs:39-42`. |
| `*.dzcdn.net` | Replace `/(?:56\|120\|250\|500)x\d+-` -> `/1000x1000-` | — |
| `*.kugou.com` | Replace `/stdmusic/(?:100\|150\|200\|240\|400\|\{size\})/` -> `/stdmusic/480/` | — |
| `*.kuwo.cn` | Replace `/star/albumcover/(?:70\|100\|120\|150\|240\|300)/` -> `/star/albumcover/500/` | — |

### 2.3 Anti-Thumbnail Disk-Cache Poisoning (`RemoteCoverStore.cs` & WinUI Cover Cache)
In PrismFlow mobile, list rows (256px) previously wrote low-res thumbnails into `RemoteCovers/<sha256(raw)>.jpg`, causing FullPlay (1024px) to display blurry thumbnails forever. Guard Desktop against the same trap:
1. Always compute the disk cache key from **`ArtworkUrlNormalizer.UpgradeToHd(source)`** (not the raw low-res feed URL!).
2. On disk cache hit for a large surface (`requestedPixels >= 600`), inspect decoded image dimensions (`SKCodec.Info` in Avalonia `RemoteCoverStore.cs:155-160`; `BitmapDecoder` in WinUI):
   - If `Math.Max(width, height) < Math.Min(requestedPixels, 600)`, **return the cached bytes immediately** (0-flash preview!) and trigger a single background HD re-fetch via `UpgradeToHd(source)` that atomically overwrites the disk cache ONLY if the new image has larger pixel dimensions (`newMaxDim > oldMaxDim`).
   - Do **NOT** permanently suppress HD upgrade retries after a transient network timeout (only mark "already best available" when HTTP `200` returns the same or smaller dimensions, or HTTP `404`).

### 2.4 New `ItunesCatalogService.cs` (`src/PrismWave.Core/Services/Implementations/ItunesCatalogService.cs`)
Provides zero-auth public Apple Music `appleMusicIds[]`, HD `1200x1200bb` covers, track durations, and Simplified Chinese cross-storefront localization to **BOTH** `CoverService` and the TTML lyrics pipeline:

```csharp
public sealed record ItunesTrackIdentity(
    IReadOnlyList<string> AppleMusicIds,  // Top <= 6 scored distinct numeric trackIds across storefronts
    string? Title,
    string? Artist,
    string? Album,
    string? HdCoverUrl,                   // artworkUrl100 upgraded to 1200x1200bb.jpg
    double DurationSeconds,
    string? Storefront,
    string? LocalizedTitle,               // Simplified Chinese from lookup?country=cn/hk&lang=zh_cn
    string? LocalizedArtist,
    string? LocalizedAlbum);
```

- **Storefront Racing Rule (CRITICAL)**:
  - Apple degraded `itunes.apple.com/search?country=cn` — **NEVER query `country=cn` alone!**
  - For CJK queries: race `("hk", "zh_cn")` + `("tw", "zh_cn")` (or `("hk", "zh_cn")` + `("us", "en_us")`) concurrently; if `bestScore < 82`, run a 3rd probe (`("us", "en_us")` or `("cn", "zh_cn")`).
  - For Latin/non-CJK queries: race `("us", "en_us")` + `("hk", "zh_cn")` concurrently.
  - Endpoint: `GET https://itunes.apple.com/search?term={q}&media=music&entity=song&limit=12&country={cc}&lang={lang}` (`2.4s` read / `4.0s` wall timeout).
- **Scoring & Multi-ID Collection** (ported from GlowMusic `NativeLyricsService.swift:1263-1352`):
  - Fold both query & candidate `trackName`/`artistName` via `ChineseScriptNormalizer.ToSimplified(...)` + NFKC before comparing (prevents HK/TW Traditional Chinese `周杰倫`/`說好不哭` from failing against Simplified `周杰伦`/`说好不哭`!).
  - Require matching 37-tag `VersionTags(cTitle) == VersionTags(title)` and `|cMs - expectedMs| <= 12_000` (when both > 10s).
  - Compute fuzzy similarity (`tSim >= 0.65`, `aSim >= 0.45 || ArtistsCompatible(...)`); keep ALL candidates with `score >= 58`, deduplicated & sorted descending -> return top **6** `AppleMusicIds` (Apple issues distinct IDs for Single vs Album vs Regional storefronts!).
- **Cross-Storefront Simplified Chinese Localization** (`NativeLyricsService.swift:1335-1480`):
  - If `orderedIds` is non-empty and the best match lacks CJK characters, run `GET https://itunes.apple.com/lookup?id={string.Join(',', ids.Take(6))}&country=cn&lang=zh_cn` in parallel with `country=hk&lang=zh_cn` (`cn ?? hk`) -> populates `LocalizedTitle`/`LocalizedArtist`/`LocalizedAlbum`.
  - If initial search returned empty and `artist` is non-CJK (e.g., `"Zheng Runze"`), call `ResolveChineseArtistNameAsync`: `search?term={artist}&media=music&entity=musicArtist&limit=5&country=us` -> `lookup?id={top3ArtistIds}&country=cn&lang=zh_cn` -> re-query song with resolved Chinese artist name (`"郑润泽"`).
- **Shared LRU + Partial-Error Cooldown Guard**:
  - 128-entry LRU cache + single-flight coalescer (`ConcurrentDictionary<string, Lazy<Task<ItunesTrackIdentity?>>>`).
  - **NEVER** trip `itunes.apple.com`'s `180s` cooldown or store a negative cache entry if ANY concurrent storefront returned HTTP `200`! Trip cooldown ONLY when ALL attempted storefronts threw transport/timeout/429/5xx errors; negatively cache ONLY when at least one returned HTTP `200` with zero matching tracks.

---

## 3. [P0] GlowMusic-Grade TTML Word-Synced Lyrics Supercharge & Critical Fixes (Drop-In C# Spec)

### 3.1 [CRITICAL BUG FIX] `QqQrcDecoder.cs:27-32` — Non-Standard QQ 3DES Cipher
- **Current Bug**: `src/PrismWave.Core/Services/Implementations/QqQrcDecoder.cs:27-32` calls standard `System.Security.Cryptography.TripleDES.Create()` (`CipherMode.ECB`, `PaddingMode.None`).
- **Why It Fails on Real QQ QRC Responses**: Tencent's QRC cipher (documented in MIT `WXRIW/QQMusicDecoder` and GlowMusic `server/providers/qqQrc.mjs:29-242` / `NativeLyricsCrypto.swift:389-612`) has **3 non-standard deviations from FIPS 46-3 DES**:
  1. **Little-endian 32-bit word byte ordering** in bit extraction & inverse permutation:
     ```csharp
     int index = offset + (bit / 32) * 4 + 3 - ((bit % 32) / 8);
     uint bitVal = (((uint)bytes[index] >> (7 - (bit % 8))) & 1u) << target;
     ```
  2. **Two historical S-box deviations**:
     - `SBOX[1][23] = 15` (standard FIPS DES S2 row 1 col 7 is `14`)
     - `SBOX[3][53] = 10` (standard FIPS DES S4 row 3 col 5 is `11`)
  3. **Subkey schedule order**: `[CreateKeySchedule(Key, 16, encrypt: false), CreateKeySchedule(Key, 8, encrypt: true), CreateKeySchedule(Key, 0, encrypt: false)]` applied to every 8-byte block.
- **Zlib Zero-Suffix Trim Retry (`qqQrc.mjs:211-228`)**: Feed decrypted bytes to `ZLibStream`; if `InvalidDataException` occurs and the buffer ends with `0x00` block-padding bytes, retry trimming `1..min(7, zeroSuffix)` trailing `0x00` bytes (each attempt still validates the zlib Adler-32 checksum!).
- **Implementation**: Replace lines 27–37 of `QqQrcDecoder.cs` with the pure-managed 140-LOC non-standard DES implementation (zero native/P/Invoke deps, `MAX_OUTPUT_BYTES = 2 * 1024 * 1024`).

### 3.2 Live-Verified AMLL 4-Path Supercharge (`AmllLyricsClient.cs` + `AmllStaticTtmlClient.cs`)
Live HTTP 200 verification confirmed ALL of the following endpoints on `api.amll.dev` and `amll-dev/amll-ttml-db@main`:

1. **`api.amll.dev` Apple Music ID Lookup (`AmllLyricsClient.cs:14-129`)**:
   - `GET https://api.amll.dev/v1/lyrics/get?appleMusicId={id}` is **LIVE HTTP 200** and returns `"appleMusicIds": ["..."]` in `data`!
   - Update `Entry` (`AmllLyricsClient.cs:14-26`) to also read `Values("appleMusicIds")`.
   - Update `FindAsync` (`:58-109`):
     - Pass optional `ItunesCatalogService? itunes = null` (keeps existing tests 100% backwards-compatible).
     - After `qqMusicId` / `ncmMusicId` miss, resolve `appleMusicIds` via shared `itunes` single-flight lookup and probe `GetAsync("appleMusicId", id)` (validating `^[1-9][0-9]{0,19}$` and verifying `entry.AppleIds` contains `id` when non-empty) BEFORE falling back to `search`!
     - In `search`, also retry with `ChineseScriptNormalizer.ToSimplified(title)` and `itunes.LocalizedTitle`/`LocalizedArtist`, allow core-title match when artist & version tags agree, and relax duration mismatch tolerance to `+15s`.
2. **Live `amll-dev/amll-ttml-db@main` Static jsDelivr Fast Paths** (race `https://fastly.jsdelivr.net/gh/amll-dev/amll-ttml-db@main/` + `https://cdn.jsdelivr.net/gh/amll-dev/amll-ttml-db@main/`):
   - **NOTE**: `Steve-xmh/amll-ttml-db` redirects directly to `amll-dev/amll-ttml-db` — **do NOT waste a retry on `Steve-xmh` after HTTP `404`!**
   - **0ms China Platform Fast Paths (NO iTunes wait!)**:
     - NetEase ID present -> `ncm-lyrics/{ncmId}.ttml` (**LIVE HTTP 200**)
     - QQ Song MID present -> `qq-lyrics/{qqMid}.ttml` (**LIVE HTTP 200**)
   - **Apple Music ID Direct Path**:
     - Top 2–3 scored `appleMusicIds` -> `am-lyrics/{appleMusicId}.ttml` (**LIVE HTTP 200**)
   - **Optional Curated Index**:
     - `metadata/raw-lyrics-index.jsonl` (`1.74 MB`, 3,539 curated tracks -> `raw-lyrics/{rawLyricFile}`) — optional 7-day cached fallback if desired.

### 3.3 Live-Verified Community TTML Hubs (`src/PrismWave.Core/Services/Implementations/CommunityTtmlLyricsClient.cs`)
Every bug discovered in `558.txt` on mobile MUST be avoided in Desktop's C# implementation:

| Hub | Live-Verified URLs & Exact JSON Schema | Mandatory Parsing & Path Rules (Avoid `558.txt` Traps!) |
| :--- | :--- | :--- |
| **LunaBeat TTML Hub** | • Manifest (`HTTP 200`): `https://2755337087.github.io/ttml-hub/api/v1/manifest.json`<br>• Live JSON: `{"schemaVersion":2,"songCount":2829,"index":"songs.json"}`<br>• Live Index (`1.57 MB`): `https://2755337087.github.io/ttml-hub/api/v1/songs.json` | 1. Read **`manifest["index"]` FIRST** (fallback `songsUrl`, `songsIndex`, `indexPath`).<br>2. If `index` is relative and does NOT start with `api/v1/`, resolve against **`https://2755337087.github.io/ttml-hub/api/v1/`** (NOT `/ttml-hub/`!).<br>3. Song `entry.path` (`"lyrics/..."`) ALWAYS resolves relative to **`https://2755337087.github.io/ttml-hub/`**!<br>4. Index nested **`song.sourceIds.appleMusicId[]`** (string/number array) + O(1) `Normalize(title)` AND `Normalize(CoreTitle(title))` buckets! |
| **Zennmn `am-lyrics`** | • Race all 3 mirrors **in parallel** (`HTTP 200`, `128 KB`):<br>  1. `https://fastly.jsdelivr.net/gh/Zennmn/am-lyrics@main/index.json`<br>  2. `https://cdn.jsdelivr.net/gh/Zennmn/am-lyrics@main/index.json`<br>  3. `https://raw.githubusercontent.com/Zennmn/am-lyrics/main/index.json`<br>• Live JSON: `{"version":1,"entries":[{"appleMusicId":1461280616,"alternateIds":[1446021775],"titles":[...],"artists":[...],"path":"am-lyrics/...","enabled":true}]}` | 1. Read root **`"entries"`** (filter `enabled != false`).<br>2. Parse `appleMusicId` AND **`alternateIds[]`** handling BOTH JSON numbers (`1461280616`) AND strings!<br>3. Index BOTH plural **`titles[]`/`artists[]`** arrays AND singular `title`/`artist`!<br>4. URL-encode each path segment (`Uri.EscapeDataString`) against the raw mirror base. |

- **Caching, Decoupled Loading & Circuit Breaker Rules**:
  - **7-day disk cache**: `%LocalAppData%\PrismWave\ttml_index_cache\{lunabeat-songs.json, zennmn-index.json}`, written atomically via `.tmp` + `File.Move(overwrite: true)`, capped at `<= 8 MB`.
  - **Stale Disk Fallback**: If network fails or host is cooling down, fall back to expired on-disk index (`allowExpired: true`) rather than returning empty!
  - **Decoupled Shared Index Load**: Run index downloads on a detached background `Task` (`CancellationToken.None` with internal `14s` wall timeout) while individual callers await with `.WaitAsync(callerToken)` — skipping a song mid-download must NEVER abort the shared index warm-up!
  - **Startup Prewarm**: Fire-and-forget `PrewarmIndexesAsync()` after window startup (only when `OnlineModeEnabled` is true).
  - **Timeout Budgets**: `7.0s` read / `14.0s` wall for 8 MB indexes; `2.4s`/`4.0s` for iTunes; `3.5s`/`6.0s` for individual TTML files (`<= 384 KB`).
  - **`HostCooldownGuard` (`180s`)**: Per-host cooldown on DNS/TLS/socket/timeout/5xx/429 errors with single-flight expiry probe; **NEVER tripped on HTTP `404` or caller cancellation**.

### 3.4 Bilingual Model, Dual TTML Translations, Platform Fixes & O(L+T) Backfill
1. **`src/PrismWave.Core/Models/LyricsModels.cs:11-20`**:
   - Extend `LyricLineModel` with `string? Translation = null` (backwards-compatible default `null`!) and expose `Translation` on `LyricLineDisplayModel`.
   - Render optional secondary translation line cleanly underneath the primary karaoke line in:
     - `src/PrismWave.WinUI/Controls/Lyrics/LyricsStageControl.xaml.cs`
     - `src/PrismWave.Avalonia/Controls/Lyrics/LyricsLinePresenter.cs`
2. **`src/PrismWave.Core/Services/Implementations/AmllTtmlParser.cs:10-111`**:
   - Declare `private static readonly XNamespace Itunes = "http://music.apple.com/lyric-ttml-internal";` and `private static readonly XNamespace XmlNs = XNamespace.Xml;`.
   - **Schema A (Apple `<head>` side-table)**: Before walking `<body>`, scan `<head><metadata>` for `<iTunesMetadata><translations><translation>` elements, preferring `xml:lang` starting with `zh-Hans`/`zh-CN`/`zh` (falling back to first translation if no Chinese), building `Dictionary<string, string>` mapping `<text for="L1">` -> translation text. Match each `<p>` via `p.Attribute(Itunes + "key")?.Value`.
   - **Schema B (Inline role spans)**: Inside `Visit(p)`, when encountering `<span ttm:role="x-translation">` (matching `LocalName == "role" && Value == "x-translation"`), capture its text into `inlineTranslation` (preferring `zh-Hans`/`zh-CN`/`zh`) instead of silently dropping it — while STILL excluding `x-translation`, `x-roman`, and `x-bg` from primary `text` and `segments`!
   - Attach `Translation = inlineTranslation ?? headTranslations.GetValueOrDefault(itunesKey)` to `LyricLineModel`.
3. **Cross-Platform Matching (`src/PrismWave.Core/Infrastructure/ChineseScriptNormalizer.cs` & `LyricsService.cs`)**:
   - Pure managed Trad→Simp character mapping (~2,500 pairs, ~10 KB, zero Windows P/Invoke) + `NormalizationForm.FormKC` so WinUI and Avalonia fold identically.
   - Port GlowMusic's **37 timing-shift edition tags** (`live`, `remix`, `acoustic`, `instrumental`, `karaoke`, `demo`, `dj`, `sped up`, `slowed`, `nightcore`, `cover`, `tv size`, `1.2x`, `0.8x`, `现场`, `演唱会`, `翻唱`, `伴奏`, `混音`, `加速`, `慢速`, `纯音乐`, `串烧`, `片段`, etc.) with ASCII word-boundary checks (`(?<![a-z0-9])tag(?![a-z0-9])` so `"demo"` never matches `"Demon Slayer"`).
   - Add **`IsRichWordHit`** gate: `doc.HasTimedSegments && doc.Lines.Count >= 6 && wordCoverage >= 0.55 && totalWords >= 20`.
4. **`src/PrismWave.Core/Services/Implementations/LyricsService.cs` Platform Fixes**:
   - **NetEase (`:390-516`)**:
     - Accept `Content-Type: text/plain` JSON alongside `application/json` (still rejecting `text/html`).
     - Treat `{"code":200,"result":{}}` (absent `songs`) as empty list, slice `Take(30)`, strip `{...}` JSON credit lines from `yrc`/`lrc`/`ytlrc`/`tlyric`, detect `"纯音乐"`/`"请欣赏"` as instrumental.
     - Add fallback to `GET https://music.163.com/api/song/lyric?os=pc&id={id}&lv=-1&kv=-1&tv=-1&yv=-1&rv=-1` if `/v1` returns empty/error.
     - Read `ytlrc` (or bridge `tlyric` via `lrc` text match within `±12s` + monotonic `±1.35s`) onto `LyricLineModel.Translation`.
   - **QQ Music (`:700-950`)**:
     - Change `:705` host from broken `"c.y.qq.com"` to `"shc6.y.qq.com"` with `"shc.y.qq.com"` fallback (+ JSONP strip + GB18030/UTF-8 fallback).
     - Extract & decrypt `trans` in `FetchQqMusicUQrcLyricsAsync` (`:832`) and `<contentts>` in `FetchLegacyQqQrcLyricsAsync` (`:880`); add `["trans"] = "1"` in `FetchQqLineLyricsAsync` (`:914`); strip `"//"`, `"QQ音乐享有本翻译作品的著作权"`, and `"TME享有本翻译作品的著作权"`.
   - **Kugou Music (New)**:
     - `songsearch.kugou.com/song_search_v2` -> `krcs.kugou.com/search?ver=1&man=yes&client=mobi&hash=...&duration=...` -> `lyrics.kugou.com/download?ver=1&client=pc&id=...&accesskey=...&fmt=lrc&charset=utf8` (Tier 1 Base64 LRC; optional Desktop Tier-2 `fmt=krc` with `"krc1"` + 16-byte XOR + `ZLibStream` + `[language:b64]` JSON trans/roma).
   - **O(L+T) Monotonic Chinese Translation Backfill (`±1.35s`)**:
     - In `ResolveAsync` (`:240-248`): when `best.HasTimedSegments` arrives and is foreign without translations (`foreignChars >= 24 && hanRatio < 0.25`), **do NOT cancel already-in-flight NetEase/QQ tasks immediately** — allow a bounded `<= 1.2s` grace window (`Task.WhenAny`) for NetEase/QQ to deliver `tlyric`/`trans`, then run O(L+T) monotonic two-pointer alignment (`±1.35s`) onto `best.Lines`!
5. **Per-Source Lyrics Toggles (`SettingsModels.cs:17-43`, `SettingsViewModel.cs`)**:
   - Add default-`true` toggles on `SettingsSnapshot`: `AmllLyricsEnabled`, `LunaBeatLyricsEnabled`, `ZennmnLyricsEnabled`, `NetEaseLyricsEnabled`, `QqLyricsEnabled`, `KugouLyricsEnabled`, `LrcLibLyricsEnabled`, `GdStudioLyricsEnabled`, and filter raced sources in `LyricsService.ResolveAsync` & `SearchOnlineLyricsAsync`.

---

## 4. [P1] China Song Sources, 30s VIP Trial Blocking & `OnlineAudioCache` Hardening

### 4.1 QQ Search & Stream Upgrades (`src/PrismWave.Core/Services/Implementations/OnlineProviderService.cs`)
1. **`SearchQqAsync` (`:1274-1327`)**:
   - Replace `https://c.y.qq.com/soso/fcgi-bin/client_search_cp` (`:1300`, HTTP 500!) with **`https://shc6.y.qq.com/soso/fcgi-bin/client_search_cp`** (fallback `shc.y.qq.com`, then `c.y.qq.com/splcloud/fcgi-bin/smartbox_new.fcg`).
   - Strip optional JSONP wrapper `callback(...)`, decode UTF-8 with `Encoding.GetEncoding("GB18030")` fallback (register `CodePagesEncodingProvider.Instance` once at startup), parse `file.media_mid` / `strMediaMid`, and upgrade album covers via `ArtworkUrlNormalizer` (`T002R800x800M000{albummid}.jpg`).
2. **`ResolveQqAsync` (`:1537-1589`)**:
   - Upgrade from legacy `GET u.y.qq.com/cgi-bin/musicu.fcg?data=...` to **batched `POST https://u.y.qq.com/cgi-bin/musicu.fcg`** sending `req_0`..`req_4` (`F000{mediaMid}.flac`, `M800{mediaMid}.mp3`, `M500{mediaMid}.mp3`, `C400{mediaMid}.m4a`, plain fallback) in **1 POST per `comm`**:
     - Attempt 1: `comm = { ct = 24, cv = 0, platform = "yqq", uin = sessionUin ?? "0", authst = sessionKeyst ?? "" }` (avoids error `101404`).
     - Attempt 2 (only if Attempt 1 returns no `purl`): `comm = { ct = 11, cv = 13050008 }`.
3. **`ResolveNeteaseAsync` (`:1411-1463`)**:
   - Upgrade to `POST https://interface3.music.163.com/api/song/enhance/player/url/v1` (fallback `music.163.com`), form-urlencoded `ids=[{trackId}]&level={hires|lossless|exhigh|standard}&encodeType={flac|mp3}`, with `Cookie: os=pc; appver=3.0.18.203152; channel=netease; ...`.
   - **CRITICAL**: Reject any response item where `item.TryGetProperty("freeTrialInfo", out var trial) && trial.ValueKind == JsonValueKind.Object` (30s VIP trial clip)!

### 4.2 30s VIP Trial Clip Rejection & Split GDStudio Cooldown (`OnlineProviderService.cs`)
- **Byte-Rate Trial Guard**: Never trust upstream `isTrial` flags blindly (GlowMusic's `NativeQqService.swift:981` had a bug hardcoding `isTrial: false` on QQ M4A fallback). When probing or caching a full track (`durationSeconds >= 90`):
  - Reject if `contentLength < 520_000` bytes (blocks 30s 128 kbps trials ~480 KB), **AND**
  - Reject if `contentLength < (long)(durationSeconds * 8_500.0)` (~68 kbps floor — **blocks 30s 320 kbps trials ~1.2 MB** while passing real 96k/128k/320k/FLAC full songs!).
- **GDStudio `br`/`size` Guard & Split Cooldown (`:1657-1800`)**:
  - In `ResolveGdStudioAsync`, inspect returned JSON `br` (kbps) & `size` (KB when `< 200_000`, bytes otherwise): reject implied durations `< 45s` on full/unknown-duration tracks.
  - Keep separate 429 deferral timestamps for **playback `types=url`** vs **lyrics/pic/search** so background cover/lyric calls never throttle active playback resolution.

### 4.3 `OnlineAudioCache.cs` + `PlaybackService.cs` Hardening & Pre-Caching
1. **`OnlineAudioCache.cs:114-188`**:
   - **Audio Magic-Byte Validation**: Before committing `File.Move(temporaryPath, finalPath)`, verify the first 12 bytes match a real audio container (`ID3`, `0xFF 0xE0..0xFF` MP3/AAC ADTS, `fLaC`, `ftyp` MP4/M4A at offset 4, `OggS`, `RIFF`, `MAC `, `wvpk`, `Opus`) — prevents HTML/JSON soft-errors sent as `application/octet-stream` (`:117`) from poisoning cache!
   - **30s Trial Rejection**: Apply the `< 520_000` & `< durationSeconds * 8_500` check before committing `finalPath`.
   - **VIP-Scoped Cache Key (`:353-366`)**: Include `resolution.IsAuthenticatedSource` (or active VIP tier revision) in `CreateTrackKey` so signing into NetEase Black Vinyl VIP immediately upgrades previously cached free/fallback tracks to VIP lossless without wiping the whole cache!
2. **`PlaybackService.cs:496, 636, 786` (Serialized Next-Track Queue Pre-Caching)**:
   - Currently `_pendingAudioCache` only caches the *current* playing track.
   - Add a cancellable `_nextTrackPrecacheCts`: once the current track has been playing smoothly for `1.5s` and its own `CacheAsync` finishes (or it's already local/cached), silently resolve & `CacheAsync` the next queue track (`upcomingTracks(1)` respecting Shuffle/Repeat) without mutating UI state or interrupting active playback! Cancel & reschedule on skip, queue reorder, or mode change.

---

## 5. [P1] HITS Radio China-First Reliability & FullPlay UI Parity

1. **China-First Audius Bypass (`HitsService.cs:467`, `HitsStatusViewModel.Fallback.cs:16-82`)**:
   - Currently `HitsService.cs:467` builds `https://api.audius.co/v1/tracks/{id}/stream` and `HitsStatusViewModel.Fallback.cs:21` waits `900ms` before querying ONLY `"netease"` + `"migu"` with exact-string equality and `<= 2s` duration tolerance!
   - **Fix**:
     - Track `api.audius.co` transport/timeout failures in `HostCooldownGuard` / `OnlineProviderHealthTracker`. Once degraded (Mainland China), skip direct Audius immediately and resolve via `OnlineProviderService.SearchAndResolveAsync` across the full China suite (`netease`, `qq`, `kuwo`, `migu`, `kugou`) using normalized `MatchesMix` + `<= 10s` duration tolerance!
     - Never leak `station_track_id` (`hits:<id>`) into `providerTrackId` for `audius`/`editorial` tracks.
     - Recompute live offset `(DateTimeOffset.UtcNow - item.StartAt).TotalSeconds` right before `PlayLive`, clamping to `Math.Max(0, duration - 2.0)` (so slightly shorter China-resolved streams never seek past EOF), and bail cleanly if `UtcNow >= item.EndAt`.
2. **HITS `NextTrack` Pre-Caching (`HitsStatusViewModel.cs`)**:
   - Whenever `IsSessionActive && NextTrack != null` changes, trigger a cancellable background pre-resolve + `OnlineAudioCache.CacheAsync` under canonical key `hits:{NextTrack.Track.Id}`!
   - On slot rollover, check `OnlineAudioCache.TryGetCachedTrack` **BEFORE** network resolution -> `< 50ms` gapless local-disk broadcast transitions!
3. **FullPlay Radio UI Parity (WinUI + Avalonia)**:
   - Show real broadcast elapsed time (`PlaybackOffsetSeconds` / `PositionSeconds`) and total duration (`DurationSeconds`) on the FullPlay progress bar — NEVER replace the time readout with `—:—` or hide the progress bar.
   - Lock seek slider dragging AND lyric line tap-to-seek (`!IsHitsSessionActive`) during live Radio.
   - Hide the Playback Mode (Loop/Shuffle/Repeat-One) button during live Radio while keeping Prev / **Play** / Next symmetrically centered.

---

## 6. [P2] FullPlay Vivid Ambient Parity, Settings UX & Desktop Apple Music Companion Blueprint

1. **FullPlay Vivid Ambient Parity (`FullPlayPage.xaml.cs` & `FullPlayBackdrop.cs`)**:
   - Ensure Cover, Queue, and Lyrics panes share the **exact same vivid album-art ambient backdrop** without adding a heavy black/dark overlay scrim when switching to Lyrics or Queue; preserve crisp white typography legibility via subtle drop shadows / adaptive contrast (never blacking out the screen).
2. **Settings UX & Account Polish (`SettingsText.Equalizer.cs:5`, `OnlineAccountService.cs:757`)**:
   - Align EQ section/entry naming to `"EQ"` / `"10段EQ"` (`"10-Band EQ"`) matching iOS & Android (`SettingsText.Equalizer.cs:5` currently uses `"均衡器 (EQ)"`).
   - Add a dedicated **Lyrics Sources & Display** section exposing font size + the per-source toggles from §3.4.
   - `OnlineAccountService.cs:757` already uses the working NetEase QR `type = "3"` flow — add an optional manual `MUSIC_U` cookie paste fallback for headless/proxy environments and confirm `OnAccountChanged` invalidates cached non-VIP audio entries.
3. **Optional Desktop Apple Music Companion Mode (Tier 3 Roadmap — Read-Only Lyric Companion)**:
   - **Important Architectural Truth**: Neither Windows nor macOS allows extracting decrypted Apple Music audio into `MpvPlaybackEngine`/WASAPI/10-Band EQ (FairPlay DRM).
   - **Windows (WinUI / Avalonia on Windows)**: Subscribe directly in C# to WinRT `Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager` filtering for `SourceAppUserModelId` containing `AppleMusic` (same technique as GlowMusic `server/smtc-worker.ps1`, without needing a PowerShell subprocess!). Read `TryGetMediaPropertiesAsync()`, `GetTimelineProperties()`, and `GetPlaybackInfo()`, pause `PlaybackService` if active (strict mutual exclusion), and drive `LyricsService` + `ItunesCatalogService` to display live word-synced TTML lyrics.
   - **macOS (Avalonia on macOS)**: Poll `Music.app` via `osascript` (reference: GlowMusic `server/macosMusicWorker.mjs:8-407`) strictly while Companion Mode is enabled and window is active.

---

## 7. Phased AI Execution Order & `PrismWave.Tests` Verification Matrix

Execute in 5 clean, self-contained phases, running `dotnet test` after every phase:

| Phase | Files to Create / Modify | Mandatory `PrismWave.Tests` Unit Tests |
| :--- | :--- | :--- |
| **Phase A** *(Pure Infrastructure)* | `ArtworkUrlNormalizer.cs`, `ChineseScriptNormalizer.cs`, `HostCooldownGuard.cs`, `LyricsModels.cs` (`Translation`) | • `ArtworkUrlNormalizerTests`: `mzstatic` `<1200` upgrade + `>=1200` preserve, NetEase signed-URL preserve vs resize strip, QQ/Deezer/Kugou/Kuwo upgrades.<br>• `ChineseScriptNormalizerTests`: Trad→Simp (`周杰倫`->`周杰伦`, `說好不哭`->`说好不哭`), Kana protection.<br>• `HostCooldownGuardTests`: transport/5xx/429 trips `180s`; HTTP `404` & `OperationCanceledException` NEVER trip. |
| **Phase B** *(HD Catalog & Covers)* | `CoverService.cs` (`:128` fix), `ItunesCatalogService.cs`, `RemoteCoverStore.cs` (Avalonia), WinUI cover converter | • `CoverServiceTests`: `FullImageUrl` preferred over `ThumbnailUrl`.<br>• `ItunesCatalogServiceTests`: parallel storefront race, partial-error no-cooldown rule, `orderedIds` top-6 ranking, Trad↔Simp match, CN `/lookup` localization, `ResolveChineseArtistNameAsync`.<br>• `RemoteCoverStoreTests`: low-res `<600px` thumbnail triggers background HD overwrite without flash. |
| **Phase C** *(QRC Fix + TTML Hubs + Translations)* | `QqQrcDecoder.cs`, `AmllTtmlParser.cs`, `AmllLyricsClient.cs`, `CommunityTtmlLyricsClient.cs`, `LyricsService.cs` | • `QqQrcDecoderTests`: decrypt a real non-standard QQ QRC block verifying `SBOX[1][23]=15`, `SBOX[3][53]=10`, LE 32-bit bit order, and trailing-zero trim before `ZLibStream`.<br>• `AmllTtmlParserTests`: inline `ttm:role="x-translation"` + `<head><iTunesMetadata><translations><text for="L1">` captured into `Translation` without mutating `Text`/`Segments`; XXE/DOCTYPE still rejected.<br>• `CommunityTtmlLyricsClientTests`: LunaBeat `manifest.index` relative to `/api/v1/` + song `path` relative to `/ttml-hub/` + nested `sourceIds.appleMusicId[]`; Zennmn `entries[]` + `alternateIds[]` + `titles[]`/`artists[]` + `enabled:false` skip; AMLL static `ncm-lyrics`/`qq-lyrics`/`am-lyrics` + no `Steve-xmh` retry on 404; stale disk fallback.<br>• `LyricsServiceTests`: NetEase `text/plain`, empty `result:{}`, JSON credits, `"纯音乐"`, `/api/song/lyric?os=pc`, `ytlrc`/`tlyric` bridge; QQ `shc6` + `trans=1` + copyright strip; Kugou Base64 LRC; O(L+T) `±1.35s` backfill with `1.2s` grace; 37-tag word-boundary (`"demo"` vs `"Demon Slayer"`). |
| **Phase D** *(China Streams + AudioCache + HITS)* | `OnlineProviderService.cs`, `OnlineAudioCache.cs`, `PlaybackService.cs`, `HitsService.cs`, `HitsStatusViewModel*.cs` | • `OnlineProviderServiceTests`: QQ `shc6` JSONP/GB18030/`media_mid` + batched `POST musicu.fcg` dual `comm`; NetEase `POST player/url/v1` `freeTrialInfo` reject; `<520 KB` & `<8_500 B/s` 320k 30s trial rejection; GDStudio split playback/lyrics 429.<br>• `OnlineAudioCacheTests`: HTML `application/octet-stream` magic-byte reject, 30s trial reject, VIP cache-key isolation, serialized next-track precache.<br>• `HitsStatusViewModelTests`: degraded Audius instant China bypass, live offset clamp, `NextTrack` cache-first `<50ms` rollover. |
| **Phase E** *(WinUI + Avalonia UI)* | `SettingsModels.cs`, `SettingsViewModel.cs`, `SettingsText.Equalizer.cs`, `FullPlayPage.xaml.cs`, `LyricsStageControl.xaml.cs`, `FullPlayBackdrop.cs`, `LyricsLinePresenter.cs` | • Verify bilingual translation rendering in WinUI & Avalonia, zero dark scrim on Lyrics/Queue, `"EQ"`/`"10段EQ"` labels, per-source lyric toggles, and live Radio progress/seek-lock/hidden mode button.<br>• Run full `dotnet build` & `dotnet test` (0 warnings, 100% tests green). |

---

## 8. Round 11 Additions (`v0.2.0-beta.5` Parity — Desktop Sync Delta)

Six high-value user-facing upgrades landed in PrismFlow Round 11 (`v0.2.0-beta.5`) — map them directly onto these verified `PrismWave` targets:

| # | Round 11 Feature / Fix | Exact `PrismWave` Target Files | Actionable C# Sync Spec |
| :-: | :--- | :--- | :--- |
| **8.1** | **「为你推荐」Full-Batch Rotation ("换一批")** | `src/PrismWave.Core/Services/Implementations/RecommendationMixer.cs:69-77`<br>`src/PrismWave.Core/ViewModels/Home/HomeViewModel.Recommendations.cs:70-85` | `RecommendationMixer.Mix` already iterates `allow = -1` (unseen across 3 previous batches) before relaxing oldest batches. Verify `MusicRecommendationService` maintains a 3-batch rolling `previous` history window, resets cleanly when the pool exhausts, and NEVER pins high-affinity songs across consecutive `NextRecommendationsAsync` clicks (matching mobile's strict `!previous.Contains` priority on `batch > 0`). |
| **8.2** | **China-Fast HD Cover Rescue for Deezer / Trends (`< 600px`)** | `src/PrismWave.Core/Services/Implementations/CoverService.cs`<br>`src/PrismWave.Avalonia/Controls/Media/RemoteCoverStore.cs`<br>`src/PrismWave.WinUI/Views/Player/FullPlayPage.xaml.cs`<br>`src/PrismWave.Avalonia/Views/Player/FullPlayPage.axaml.cs` | All Trends songs in `latest_home.json` use overseas `https://api.deezer.com/album/.../image` (which times out or falls back to `250px` in Mainland China). Add single-flight `CoverService.ResolveHighResCoverAsync(TrackModel track, CancellationToken ct)` (`<= 2.6s` budget, China-fast hosts ONLY) racing **`ItunesCatalogService` `1200x1200bb.jpg` + NetEase `1000y1000` + QQ `T002R800x800`**. Trigger automatically in FullPlay whenever an online cover fails OR decodes `< 600px` (`Math.Max(w, h) < 600`), then atomically cache & swap to HD without downgrading! |
| **8.3** | **Online-to-Library Persistence & Filter UX** | `src/PrismWave.Core/Services/Implementations/LibraryService.cs:296-399,499`<br>`src/PrismWave.Core/ViewModels/Library/LibraryViewModel.cs`<br>`src/PrismWave.WinUI/Views/Library/LibraryPage.xaml.cs` | `LibraryService.AddOnlineTrackAsync` already persists `OnlineLibraryTracks` in `SettingsSnapshot` across local rescans (`:499`). Complete UI parity: expose `加入/移出资料库` toggle directly in FullPlay `...` menu & Track context menu, show a subtle cloud icon on saved online rows, and render **`全部 / 本地 / 在线`** filter chips in Library whenever `OnlineLibraryTracks` is non-empty. |
| **8.4** | **HITS Radio "Up Next" Broadcast Schedule Queue** | `src/PrismWave.Core/ViewModels/Hits/HitsStatusViewModel.cs:48`<br>`src/PrismWave.WinUI/Controls/Playback/QueuePane.xaml.cs`<br>`src/PrismWave.Avalonia/Controls/Playback/QueuePane.axaml.cs` | When `HitsStatusViewModel.IsSessionActive` is true, switch `QueuePane` to display the live upcoming broadcast schedule (`HitsStatusViewModel.Tracks` filtered to `item.EndAt > DateTimeOffset.UtcNow` skipping `CurrentTrack`, up to 24 programs) showing cover, title, artist, and local `HH:mm` broadcast time — strictly **read-only** (disable drag-reorder, remove, and click-to-jump during live Radio). |
| **8.5** | **Apple Music Rotating Blurred Artwork + Accent Orb Backdrop** | `src/PrismWave.Avalonia/Controls/Media/FullPlayBackdrop.cs`<br>`src/PrismWave.Avalonia/Controls/Media/FullPlayColorField.cs`<br>`src/PrismWave.WinUI/Views/Player/FullPlayPage.xaml.cs` | Keep zero dark scrim across Cover / Queue / Lyrics; enrich both Avalonia (`FullPlayBackdrop` SkSL/CPU shader) and WinUI (`CompositionEffectFactory`) with **slowly rotating blurred album-art layers + softly drifting diagonal accent light orbs** sampled from vibrant artwork colors (smoothly pausing when minimized or reduced-motion is active). |
| **8.6** | **Plan A Trends Hero Card (Apple Music Editorial Tilted Album Fan)** | `src/PrismWave.WinUI/Controls/Home/TrendingBanner.xaml.cs`<br>`src/PrismWave.Avalonia/Controls/Home/TrendingBanner.axaml.cs` | Both `TrendingBanner` controls already bind `CoverOneUrl`–`CoverFourUrl`, `Tracks`, and `PlayCommand`. Upgrade both layouts to **Plan A**: multi-cover blurred ambient glow backdrop, right-side **3D tilted overlapping album cover fan** (`#1` crisp front `-3°`, `#2`/`#3` fanned behind `+6°`/`+12°` with depth shadows), left-side `TOP 100 · 今日趋势` pill + bold `趋势` title + compact Top 3 live song preview (`1. Title - Artist` .. `3. ...`), and floating frosted Play button at bottom-right. |

### Round 11 Additional `PrismWave.Tests` Verification Cases
- `RecommendationMixerTests`: Assert 4 consecutive `NextRecommendationsAsync` refreshes rotate full batches without pinning top-affinity songs and reset gracefully once the pool is exhausted.
- `CoverServiceHighResRescueTests`: Mock Deezer `250px` / timeout -> assert `ResolveHighResCoverAsync` returns China-fast `>= 800px` URL within `2.6s` and never overwrites an existing `>= 1000px` cached image.
- `LibraryOnlineFilterTests`: Assert `AddOnlineTrackAsync` survives `ScanAsync` local rescan, deduplicates cleanly, and filters accurately across `All / Local / Online`.
- `HitsQueueScheduleTests`: Assert active HITS session projects up to 24 upcoming `HitsScheduleItemModel` entries excluding `CurrentTrack`, with reorder/remove/skip commands disabled.

---

## 9. Round 14 Addition: 3-Platform Curated FM Radio (`PRISM-RADIO-V1`)

PrismFlow iOS & Android now share a **zero-latency, deterministic 4-channel curated FM radio engine (`prism-radio-v1`)** backed by a single canonical 206-track catalog so iOS, Android, and Desktop `PrismWave` broadcast the **exact same song at the exact same second** with **zero `api.audius.co` dead links**.

- **Canonical Catalog**: [`shared/radio/radio-catalog-v1.json`](../shared/radio/radio-catalog-v1.json) (`206` tracks · `65,683` bytes · SHA-256 `1f7bd581c499c67cbb17b70887fadffcdf73cfb200da8a7f6a87ec3ad8de7b0d`)
- **Bit-Exact Spec & Drop-In C# Engine**: [`shared/radio/PRISM-RADIO-V1-SPEC.md`](../shared/radio/PRISM-RADIO-V1-SPEC.md) (complete `PrismRadioCatalogEngine.cs` + golden test vectors)

| Target in `PrismWave` | Actionable C# Integration Spec |
| :--- | :--- |
| `src/PrismWave.Core/Resources/radio-catalog-v1.json` *(new `<EmbeddedResource>`)* | Copy `shared/radio/radio-catalog-v1.json` byte-for-byte into `PrismWave.Core` (`LogicalName="PrismWave.Core.Resources.radio-catalog-v1.json"`). Verify SHA-256 parity in unit tests. |
| `src/PrismWave.Core/Services/Implementations/PrismRadioCatalogEngine.cs` *(new)* | Drop in the pure managed C# engine from `shared/radio/PRISM-RADIO-V1-SPEC.md` §6 (`Asia/Shanghai` `UTC+8`, FNV-1a 64-bit `"{channelId}:{YYYY-MM-DD}"`, SplitMix64, Fisher-Yates, 3-track artist spacing, Beijing dayparts on `curated-fm`: `00:00–06:00` `latenight`, `06:00–11:30` `morning`, `11:30–18:00` `afternoon`, `18:00–22:30` `evening`, `22:30–24:00` `latenight`). Emits `online://radio/{channelId}/{track.id}` (`Provider = "PRISM-FM"`, `DurationMs = max(duration_ms, 180_000)`). |
| `src/PrismWave.Core/Services/Contracts/IHitsService.cs`<br>`src/PrismWave.Core/Services/Implementations/HitsService.cs`<br>`src/PrismWave.Core/Models/SettingsModels.cs` | Add persisted `RadioChannelId` (`"curated-fm"` default) on `SettingsSnapshot`, expose `SelectChannelAsync(string channelId)` + `IReadOnlyList<PrismRadioChannelModel> Channels` on `IHitsService`, and serve `PrismRadioCatalogEngine.CreateSnapshot(channelId, nowUtc)` immediately (`0ms`, zero GitHub/Audius fetch!) while keeping `HitsService` schedule parsing intact for legacy tests. |
| `src/PrismWave.Core/ViewModels/Hits/HitsStatusViewModel.cs`<br>`src/PrismWave.Core/ViewModels/Hits/HitsStatusViewModel.Fallback.cs` | Treat `Provider == "PRISM-FM"` / `online://radio/...` as China-first editorial resolution via `OnlineProviderService.SearchAndResolveAsync` (`netease`, `qq`, `kuwo`, `kugou`, `migu`) + `CoverService.ResolveHighResCoverAsync`. **Strict live-slot policy (updated in Round 16 / aligned with `PrismWave 2.7.1`)**: NEVER auto-skip ahead on unplayable slots (`MaxConsecutiveAutoSkips = 0`) — stop playback cleanly, surface a localized error with a manual **Retry** button (invalidating resolver & disk cache on retry), and naturally roll over when the scheduled broadcast slot ends. Defer **background pre-resolve + `OnlineAudioCache` pre-warm** for the next `1–2` upcoming slots until active playback reaches ready/playing state so cold-start bandwidth is never contended. |
| `src/PrismWave.WinUI/Views/Hits/HitsStatusPage.xaml(.cs)`<br>`src/PrismWave.Avalonia/Views/Hits/HitsStatusPage.axaml(.cs)` | Mirror mobile's 4-channel FM selector bar (`精选综合 FM` / `华语金曲 FM` / `欧美流行 FM` / `深夜微醺 FM`, localized across `zh-Hans` / `zh-Hant` / `en`), channel tagline, current Beijing daypart badge, and read-only live schedule list. |

### 9.8 Cloud-First Catalog Refresh from `shanbei2033/prismwave-hits`

Keep `0ms` instant cold-start and full offline resilience while picking up daily cloud track rotations from `shanbei2033/prismwave-hits` with **ZERO rework** to the existing 4-channel UI or `PrismRadioCatalogEngine.cs`:

- **Cold-Start Priority**: `(a)` Valid disk cache (`%LocalAppData%\PrismWave\radio\radio-catalog-v1.json`) -> `(b)` Embedded `radio-catalog-v1.json` resource (`PrismWave.Core`).
- **China-Fast CDN Ladder (`<= 5s`, `<= 2 MB`, 6h TTL)**:
  1. `https://cdn.jsdelivr.net/gh/shanbei2033/prismwave-hits@main/radio/radio-catalog-v1.json`
  2. `https://fastly.jsdelivr.net/gh/shanbei2033/prismwave-hits@main/radio/radio-catalog-v1.json`
  3. `https://raw.githubusercontent.com/shanbei2033/prismwave-hits/main/radio/radio-catalog-v1.json`
- **Drop-In `.NET 10` C# Sync Helper for `HitsService.cs`** (call `_ = RefreshCloudCatalogIfNeededAsync(force: false);` non-blockingly on `GetSnapshotAsync` / startup, and `force: true` on user manual refresh; while `HitsStatusViewModel.IsSessionActive` is playing a track, apply the hot-swapped `_engine` on natural slot rollover or `Stop` so active playback is never cut off mid-song):

```csharp
private static readonly string[] CloudCatalogUrls = [
    "https://cdn.jsdelivr.net/gh/shanbei2033/prismwave-hits@main/radio/radio-catalog-v1.json",
    "https://fastly.jsdelivr.net/gh/shanbei2033/prismwave-hits@main/radio/radio-catalog-v1.json",
    "https://raw.githubusercontent.com/shanbei2033/prismwave-hits/main/radio/radio-catalog-v1.json"
];
private static readonly string CatalogCachePath = Path.Combine(
    Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
    "PrismWave", "radio", "radio-catalog-v1.json");
private static readonly HttpClient FallbackCloudHttp = new();
private readonly SemaphoreSlim _cloudSyncGate = new(1, 1);
private PrismRadioCatalogEngine _engine = LoadBootEngine(CatalogCachePath); // disk cache -> embedded fallback
private DateTimeOffset _lastCloudSyncUtc;

public async Task<bool> RefreshCloudCatalogIfNeededAsync(bool force = false, CancellationToken ct = default)
{
    if (!force && DateTimeOffset.UtcNow - _lastCloudSyncUtc < TimeSpan.FromHours(6)) return false;
    if (!await _cloudSyncGate.WaitAsync(0, ct).ConfigureAwait(false)) return false; // deduplicate
    try
    {
        using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        cts.CancelAfter(TimeSpan.FromSeconds(5));
        var tasks = CloudCatalogUrls.Select(u => FetchValidCloudCatalogAsync(u, cts.Token)).ToList();
        while (tasks.Count > 0)
        {
            var done = await Task.WhenAny(tasks).ConfigureAwait(false);
            tasks.Remove(done);
            if (await done.ConfigureAwait(false) is not { } hit) continue;
            await cts.CancelAsync().ConfigureAwait(false);
            Directory.CreateDirectory(Path.GetDirectoryName(CatalogCachePath)!);
            var tmp = $"{CatalogCachePath}.{Guid.NewGuid():N}.tmp";
            await File.WriteAllBytesAsync(tmp, hit.Utf8, ct).ConfigureAwait(false);
            File.Move(tmp, CatalogCachePath, overwrite: true);
            Volatile.Write(ref _engine, hit.Engine);
            _lastCloudSyncUtc = DateTimeOffset.UtcNow;
            return true;
        }
        return false;
    }
    finally { _cloudSyncGate.Release(); }
}

private async Task<(byte[] Utf8, PrismRadioCatalogEngine Engine)?> FetchValidCloudCatalogAsync(string url, CancellationToken ct)
{
    try
    {
        var http = _httpClient ?? FallbackCloudHttp;
        using var resp = await http.GetAsync(url, HttpCompletionOption.ResponseHeadersRead, ct).ConfigureAwait(false);
        if (!resp.IsSuccessStatusCode || resp.Content.Headers.ContentLength > 2 * 1024 * 1024) return null;
        var bytes = await resp.Content.ReadAsByteArrayAsync(ct).ConfigureAwait(false);
        if (bytes.Length is 0 or > 2 * 1024 * 1024) return null;
        var engine = PrismRadioCatalogEngine.Parse(bytes);
        var c = engine.Catalog;
        if (c.SchemaVersion != 1 || c.ScheduleAlgorithm != "prism-radio-v1" || c.Channels.Count < 4 || c.Tracks.Count < 50
            || c.Tracks.Any(t => t.Id.Contains("audius", StringComparison.OrdinalIgnoreCase))) return null;
        return (bytes, engine);
    }
    catch { return null; }
}
```

### Round 14 `PrismWave.Tests` Verification Cases
- `PrismRadioCatalogEngineTests`: Load embedded `radio-catalog-v1.json`, assert `schema_version == 1`, `4` channels, `>= 50` tracks/channel, `>= 30` tracks per `curated-fm` daypart, `0` `audius`/`http` URLs, **bit-exact match** against all §5 golden test vectors (`2026-12-21` seeds, `SplitMix64[0..2]`, slot counts `339/329/351/337`, first 5 slots/channel, and `0` 3-track artist-spacing violations).
- `HitsServiceCloudCatalogSyncTests`: Verify valid cloud JSON overrides embedded catalog, writes atomically to disk cache, and hot-swaps `_engine`; malformed/wrong-schema/`<50`-track/`audius` JSON is rejected without touching valid disk cache; offline cold start falls back cleanly to cached or embedded engine.
- `HitsStatusViewModelRadioResilienceTests`: Assert unplayable `PRISM-FM` slot stays pinned on the strict live slot (`MaxConsecutiveAutoSkips == 0`), stops prior audio cleanly, exposes manual `RetryCurrentTrack` (invalidating failed cache), regenerates schedule immediately on channel switch, and defers next-slot pre-resolve into `OnlineAudioCache` until active playback is ready.

---

## 10. Rounds 16–18 Delta (`v0.2.0-beta.10` → `v0.2.0-beta.12`) — Audited Against `PrismWave 2.7.1` (`74ef9601`)

An explicit code audit of `PrismWave` (`v2.7.1`, commit `74ef9601`) confirms Desktop has already adopted `GdStudioCircuitGuard`, `PRISM-RADIO-V1` 4-channel FM with cloud sync, strict live-slot Radio failure (`MaxConsecutiveAutoSkips = 0` + manual `RetryCurrentTrack`), and `shc6.y.qq.com` search. Below are the **remaining high-impact Round 18 speed/resilience fixes** verified on PrismFlow mobile logs (`50.98s` GDStudio `521` stall eliminated; HITS Radio cold start cut to `1.97s`) that **still apply directly to `PrismWave 2.7.1`**:

| Priority | Validated Round 18 Fix | Exact `PrismWave 2.7.1` Target | Verified Gap in `PrismWave 2.7.1` & Drop-In C# Fix |
| :---: | :--- | :--- | :--- |
| **P0** | **GDStudio `HTTP 521/5xx` Origin-Outage Exponential Breaker (`30s→60s→120s`, Cross-Lane)** | `src/PrismWave.Core/Infrastructure/GdStudioCircuitGuard.cs:153-189`<br>`src/PrismWave.Core/Services/Implementations/OnlineProviderService.cs:1981-2028` | **Gap**: `GdStudioCircuitGuard.RecordHttpStatus()` currently treats Cloudflare `521` (Web Server Is Down), `502`, `504`, and `520–526` as a flat **`5s`** `DefaultTransientFailureCooldown` on only one lane (`isPlayback` vs `metadata`). When `music-api.gdstudio.xyz` goes down (`521`), Desktop still hammers it every `5s` across playback, search, and covers.<br>**Fix**: Classify `(int)statusCode is (>= 502 and <= 504) or (>= 520 and <= 526)` as an **origin outage**: increment `_consecutiveOutages` (reset to `0` on any `2xx` via `RecordSuccess()`), apply exponential backoff **`30s → 60s → 120s`**, and defer **BOTH** `_playbackDeferUntilTicks` and `_metadataDeferUntilTicks` (preserving separate lane isolation for `429` rate limits!). In `ResolveGdStudioAsync`, immediately `break` out of the `["999", "320"]` bitrate loop if `_gdStudioGuard.IsDeferred(isPlayback: true)` trips on the first attempt. |
| **P0** | **Fix `SourcePriority.Rank()` `-1` Cooldown-Expiry Promotion Bug** | `src/PrismWave.Core/Services/Implementations/SourcePriority.cs:37`<br>`src/PrismWave.Core/Services/Implementations/MusicSources.cs:140-168` | **Gap**: `SourcePriority.cs:37` returns **`-1`** as soon as a broken route's cooldown expires (`retry <= now`), which sorts the **known-broken source to slot 0 ahead of every healthy 200ms source** (ranked `200..1500`) and burns the `350ms` head-start delay on every playback!<br>**Fix**:<br>1. Change `SourcePriority.cs:37` from `return retry > now ? double.PositiveInfinity : -1;` to `return retry > now ? double.PositiveInfinity : 2500;` so recovering routes probe *after* healthy sources, never ahead of them.<br>2. In `MusicSources.ResolveAsync`, **0ms-skip** pure-GDStudio groups whenever `GdStudioCircuitGuard.Shared.IsDeferred(isPlayback: true)` is true.<br>3. Compress healthy inter-group stagger in `MusicSources.cs:163` from `350ms` to `120–150ms` (keeping instant wake when the leading task returns `null`).<br>4. Ensure `ResolveCoreAsync` calls `_priority.Failed(...)` on HTTP `401`/`403` and `rate-limited` responses so dead/unauthorized third-party endpoints (e.g., Meting `401`) enter cooldown cleanly. |
| **P1** | **QQ Music `smartbox` + `shc6` Concurrent Search Racing (`250ms` Grace)** | `src/PrismWave.Core/Services/Implementations/OnlineProviderService.cs:1299-1347` | **Gap**: `SearchQqAsync` queries `shc6.y.qq.com` (`990–2410ms` in Mainland China) → then `shc.y.qq.com` **serially**, only calling `smartbox_new.fcg` (`~158ms`) after both fail!<br>**Fix**: Launch `smartbox_new.fcg` and `shc6.y.qq.com` **in parallel** under a linked CTS. When `smartbox` finishes first with non-empty tracks, wait up to **`250ms`** for `shc6` (preferring `shc6` if it completes inside the grace window for full album/duration/`media_mid` metadata; otherwise immediately returning `smartbox` tracks and canceling the slow `shc6` request). Keep `shc.y.qq.com` solely as a fallback when both return empty. |
| **P1** | **Tighten Speculative Candidate Stagger + Deferred Radio Prewarm** | `src/PrismWave.Core/Services/Implementations/OnlineProviderService.cs:25,637`<br>`src/PrismWave.Core/ViewModels/Hits/HitsStatusViewModel.Fallback.cs:317-349` | **Gap**: `SecondCandidateDelay` is `350ms`; on weak China networks, overlapping immediate 2-slot Radio prewarm during cold start can compete with active stream buffering.<br>**Fix**: Tighten `SecondCandidateDelay` from `350ms` to `220ms` (canceling losing candidate immediately on first valid stream). Gate `ScheduleNextTrackPrewarmIfNeeded()` so background `PrewarmUpcomingTracksAsync` only fires **after** the active Radio slot transitions to playing/ready (never during initial cold-start buffering). |
| **P2** | **Brand & UX Alignment (`Pw × Pf` Identity + Auto-Dismiss Notice)** | Desktop `Pw` brand baseline (`#FFFFFF` / `#050505` / `#F4617E`) & WinUI/Avalonia status notifications | Mobile `PrismFlow v0.2.0-beta.12` now ships the unified **`Pf`** brand icon strictly matched to desktop **`Pw`** (`让音乐，自在流淌。`) across iOS (Build 28, zero-alpha RGB Light/Dark/Tinted) and Android (v19, Adaptive + Material You `<monochrome>` + 5-density legacy). Ensure any transient top save/scan banners on Desktop also auto-dismiss cleanly (~`1.8s–2.2s`) while preserving manual dismiss. |

### Rounds 16–18 Additional `PrismWave.Tests` Verification Cases
- `GdStudioCircuitGuardOutageTests`: Assert HTTP `521` / `502` / `504` / `522` trips **both** playback and metadata lanes with `30s → 60s → 120s` backoff, `RecordSuccess()` resets backoff to `0`, and `429` still keeps playback vs metadata lanes isolated; assert `ResolveGdStudioAsync` aborts before trying `"320"` once `"999"` trips outage.
- `SourcePriorityRecoveryTests`: Assert a route whose cooldown just expired returns `Rank == 2500` (sorting *behind* healthy `200ms`/`1500ms` routes, never `-1` at slot 0), and HTTP `401`/`403` routes accumulate failure cooldown.
- `SearchQqConcurrentRaceTests`: Mock `smartbox` at `50ms` + `shc6` at `600ms` -> assert `SearchQqAsync` returns `smartbox` results around `~300ms` (`<= 400ms`); mock `shc6` at `120ms` -> assert richer `shc6` tracks win inside the `250ms` grace window.
