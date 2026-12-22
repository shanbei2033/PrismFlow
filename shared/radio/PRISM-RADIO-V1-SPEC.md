# PRISM-RADIO-V1 Cross-Platform Curated FM Specification

> **Status**: Canonical v1 Specification (Round 14 · 3-Platform Parity)  
> **Platforms**: PrismFlow iOS (Swift) · PrismFlow Android (Kotlin) · PrismWave Desktop WinUI 3 & Avalonia (C#)  
> **Canonical Catalog**: `shared/radio/radio-catalog-v1.json`  
> **Catalog SHA-256**: `1f7bd581c499c67cbb17b70887fadffcdf73cfb200da8a7f6a87ec3ad8de7b0d` (`65,683` bytes, UTF-8 without BOM, `206` tracks)

---

## 1. Purpose & Design Goals

`prism-radio-v1` replaces legacy single-feed overseas `api.audius.co` HITS manifests with a **zero-latency, deterministic, 3-platform synchronized 4-channel curated FM radio engine**:

1. **Same Song at the Same Second Across All Platforms**: Given the identical `radio-catalog-v1.json`, any iOS, Android, Windows (WinUI 3), or macOS/Linux (Avalonia) client tuned to the same channel on the same Beijing calendar day generates the **bit-exact** 24-hour broadcast schedule (`0ms` cold-start, zero overseas manifest timeouts).
2. **Zero Dead Links**: Every emitted program carries a clean virtual descriptor `online://radio/{channelId}/{track.id}` (`provider = "PRISM-FM"`) resolved on-demand through the Mainland China direct provider suite (NetEase / QQ / Kuwo / Kugou / Migu) + iTunes HD artwork pipeline. Zero `audius` URLs, zero signed/expiring URLs.
3. **Radio-Director Curation**: 4 distinct FM channels (`curated-fm`, `cpop-fm`, `western-fm`, `night-citypop-fm`), Beijing `UTC+8` daypart programming on `curated-fm`, and a strict **3-track artist-spacing** rule across the entire 24-hour broadcast.

### Byte-For-Byte Catalog Mirror Locations

All bundled copies MUST remain byte-for-byte identical (LF line endings, UTF-8 without BOM, identical SHA-256):

| Platform | Path | Bundling Mechanism |
| :--- | :--- | :--- |
| **Canonical Source** | `shared/radio/radio-catalog-v1.json` | Single source of truth in repo |
| **iOS (PrismFlow)** | `ios/PrismFlow/Resources/radio-catalog-v1.json` | Bundled in `PrismFlow.app` via `ios/project.yml` |
| **Android (PrismFlow)** | `app/src/main/assets/radio-catalog-v1.json` | Loaded via `context.assets.open("radio-catalog-v1.json")` |
| **Desktop (PrismWave)** | `src/PrismWave.Core/Resources/radio-catalog-v1.json` | `<EmbeddedResource>` in `PrismWave.Core.csproj` |

---

## 2. Catalog JSON Schema (`schema_version = 1`)

```json
{
  "schema_version": 1,
  "schedule_algorithm": "prism-radio-v1",
  "timezone": "Asia/Shanghai",
  "channels": [
    {
      "id": "curated-fm",
      "name_zh_hans": "精选综合 FM",
      "name_zh_hant": "精選綜合 FM",
      "name_en": "Curated FM",
      "tagline_zh_hans": "随北京时间变换早午晚与深夜氛围",
      "tagline_zh_hant": "隨北京時間變換早午晚與深夜氛圍",
      "tagline_en": "Daypart-curated vibes all day long",
      "uses_dayparts": true
    }
  ],
  "tracks": [
    {
      "id": "cpop-eason-kge",
      "title": "K歌之王",
      "artist": "陈奕迅",
      "album": "打得火热",
      "duration_ms": 224000,
      "channels": ["cpop-fm", "curated-fm"],
      "dayparts": ["afternoon", "evening"]
    }
  ]
}
```

### Mandatory Catalog Invariants

| Field / Rule | Constraint |
| :--- | :--- |
| `schema_version` | Integer `1` |
| `schedule_algorithm` | Exact string `"prism-radio-v1"` |
| `timezone` | Exact string `"Asia/Shanghai"` (fixed `UTC+8`, no DST) |
| `channels` | Exact 4 channels: `curated-fm` (`uses_dayparts: true`), `cpop-fm`, `western-fm`, `night-citypop-fm` (`uses_dayparts: false`) |
| `tracks[].id` | Globally unique lowercase ASCII slug (`[a-z0-9-]+`) |
| `tracks[].duration_ms` | Real studio duration strictly in `[160000, 420000]` ms (and `>= 170000` ms so `max(duration_ms, 180000)` stays within the `±12s` playback resolver tolerance!) |
| Channel Pool Minimums | Each channel pool `>= 50` tracks (`curated-fm`: 189, `cpop-fm`: 78, `western-fm`: 72, `night-citypop-fm`: 85) |
| `curated-fm` Daypart Minimums | Each daypart pool `>= 30` tracks (`morning`: 69, `afternoon`: 84, `evening`: 117, `latenight`: 92) |
| Forbidden Strings | Zero `"audius"`, `"http://"`, or `"https://"` anywhere in the JSON |

---

## 3. Bit-Exact `prism-radio-v1` Schedule Algorithm

Every platform MUST execute these exact unsigned 64-bit steps in order. Do **NOT** sort `catalog.tracks` with platform- or locale-dependent collators — always preserve the exact JSON array order!

### 3.1 Beijing Calendar Day (`UTC+8`)

- Fixed offset: `BEIJING_OFFSET_MS = +28_800_000` (`+08:00`, never DST).
- Given UTC epoch milliseconds `nowUtcMs`:
  - `beijingMs = nowUtcMs + 28_800_000`
  - Compute Gregorian calendar date `(YYYY, MM, DD)` from `floor(beijingMs / 86_400_000)` -> `beijingDate = "YYYY-MM-DD"` (ASCII zero-padded, e.g. `"2026-12-21"`).
  - `dayStartUtcMs = epochMs(YYYY-MM-DDT00:00:00Z) - 28_800_000` (i.e., `YYYY-MM-DDT00:00:00+08:00`).
  - `dayEndUtcMs = dayStartUtcMs + 86_400_000` (`DAY_MS = 86_400_000`).

### 3.2 FNV-1a 64-Bit Seed

Hash the UTF-8 byte sequence of `"{channelId}:{beijingDate}"` (e.g., `"curated-fm:2026-12-21"`):

```text
uint64 hash = 0xCBF29CE484222325
for each unsigned byte b in UTF8("{channelId}:{beijingDate}"):
    hash = hash XOR uint64(b)
    hash = (hash * 0x00000100000001B3) mod 2^64   // wrapping unsigned 64-bit multiply
seed = hash
```

### 3.3 SplitMix64 PRNG

Initialize `uint64 state = seed` (one single PRNG instance per `(channelId, beijingDate)` schedule generation):

```text
nextUInt64():
    state = (state + 0x9E3779B97F4A7C15) mod 2^64
    z = state
    z = ((z XOR (z >>> 30)) * 0xBF58476D1CE4E5B9) mod 2^64
    z = ((z XOR (z >>> 27)) * 0x94D049BB133111EB) mod 2^64
    return z XOR (z >>> 31)
```

> `>>>` denotes **unsigned logical right shift** (`UInt64 >>` in Swift, `ULong.shr` in Kotlin, `ulong >>` in C#). All additions and multiplications are **wrapping 64-bit unsigned** (`&+`/`&*` in Swift, `ULong` `+`/`*` in Kotlin, `unchecked` `ulong` in C#).

### 3.4 Seeded Fisher-Yates Shuffle

Given a pool `items[0..n-1]` (in exact JSON file order):

```text
arr = copy(items)
if n > 1:
    for i from n - 1 down to 1:
        j = int(rng.nextUInt64() % uint64(i + 1))
        swap(arr[i], arr[j])
return arr
```

### 3.5 Beijing Daypart Boundaries (`uses_dayparts == true`)

For a slot starting at `cursorMs` (`0 <= cursorMs < 86_400_000`), let `minuteOfDay = cursorMs / 60_000` (integer floor division, `0..1439`):

| Beijing Local Time | `minuteOfDay` Range | Daypart Key | Vibe Profile |
| :--- | :--- | :--- | :--- |
| `00:00 – 06:00` | `0 <= m < 360` | `"latenight"` | Late-night R&B, jazz, slow jams, midnight CityPop |
| `06:00 – 11:30` | `360 <= m < 690` | `"morning"` | Fresh, sunlit, uplifting morning pop, C-Pop & CityPop |
| `11:30 – 18:00` | `690 <= m < 1080` | `"afternoon"` | High-recognition daytime C-Pop & global pop classics |
| `18:00 – 22:30` | `1080 <= m < 1350` | `"evening"` | Sunset CityPop, golden-hour Cantopop & warm R&B |
| `22:30 – 24:00` | `1350 <= m < 1440` | `"latenight"` | Late-night R&B, jazz, neo-soul & atmospheric ballads |

### 3.6 3-Track Artist-Spacing & 24-Hour Timeline Assembly

Normalize artist identity for spacing comparisons as `normArtist(a) = a.trim().toLowerInvariant()`.

Maintain:
- `channelPool = catalog.tracks.filter { channelId in track.channels }` (in file order).
- For `uses_dayparts == true`, four daypart pools `daypartPools[dp] = channelPool.filter { dp in track.dayparts }` (falling back to `channelPool` if empty).
- A dictionary `queues` mapping `poolKey` (`dp` when `uses_dayparts == true`, else `"all"`) to a mutable `List<Track>`, initialized **lazily** on first entry via `fisherYates(pool, rng)`.
- A rolling list `recentArtists` (capacity `3`, oldest -> newest), **shared across daypart boundaries** so transitions at `06:00` / `11:30` / `18:00` / `22:30` never repeat an artist!
- `lastTrackId: String? = null`, `cursorMs: Int64 = 0`, `slot: Int = 0`.

Loop while `cursorMs < 86_400_000`:
1. `slot += 1`
2. `dp = daypartForMinute(cursorMs / 60_000)`
3. `poolKey = channel.uses_dayparts ? dp : "all"`
4. `pool = channel.uses_dayparts ? daypartPools[dp] : channelPool`
5. If `poolKey` not in `queues`: `queues[poolKey] = fisherYates(pool, rng)`
6. `queue = queues[poolKey]`
7. **Pick Next Track (`pickNextTrack`)**:
   - If `queue` is empty: append `fisherYates(pool, rng)` to `queue`.
   - Helper `findMatch(windowLen)`: scan `idx = 0 .. queue.count - 1` and return the **first** `idx` where `queue[idx].id != lastTrackId` AND (when `windowLen > 0`) `normArtist(queue[idx].artist)` is NOT in the last `windowLen` elements of `recentArtists`.
   - **Pass 1 (Strict 3-Track Spacing)**: `idx = findMatch(3)`.
     - If `idx == null` AND `queue.count < pool.count` (near cycle tail): append a fresh `fisherYates(pool, rng)` cycle to `queue` and re-run `idx = findMatch(3)` **before** ever relaxing spacing!
     - If `idx != null`: remove and select `queue[idx]`.
   - **Pass 2 (Tiny-Pool Graceful Fallback, `< 4` distinct artists)**: try `findMatch(2)`, then `findMatch(1)`, then `findMatch(0)`, else remove `queue[0]`.
8. **Emit Program**:
   - `durationMs = max(track.duration_ms, 180_000)`
   - `endMs = min(cursorMs + durationMs, 86_400_000)`
   - `startAt = dayStartUtcMs + cursorMs`
   - `endAt = dayStartUtcMs + endMs`
   - `stationTrackId = "{channelId}:{beijingDate}:{slot:03d}:{track.id}"` (3-digit zero-padded slot, e.g. `001`, `339`)
   - `audioUrl = "online://radio/{channelId}/{track.id}"`
   - `provider = "PRISM-FM"`
   - `window = channel.uses_dayparts ? dp : "all-day"`
9. Append `normArtist(track.artist)` to `recentArtists`; if `recentArtists.count > 3`, remove index `0`.
10. Set `lastTrackId = track.id`, `cursorMs = endMs`.

---

## 4. Playback Resolution, Auto-Skip & Pre-Resolve Contract

All 3 platforms MUST uphold the following live broadcast UX invariants:

1. **China-First Stream Resolution**: Treat `provider == "PRISM-FM"` and `audioUrl.startsWith("online://radio/")` as editorial metadata tracks resolved via the China-first online provider suite (`netease`, `qq`, `kuwo`, `kugou`, `migu`) + HD artwork lookup (`ItunesCatalogService` / NetEase / QQ), NEVER calling `api.audius.co`.
2. **Live Offset Calculation**: Compute `offsetSeconds = clamp((nowUtc - program.startAt).totalSeconds, 0, max(0, resolvedDurationSeconds - 2.0))` immediately before starting playback.
3. **Silent Auto-Skip on Failure**: If resolution returns `null` or the player reports an unrecoverable error for the active Radio slot, silently advance to the next scheduled program (capped at **6 consecutive skips** to avoid infinite loops when completely offline) so live Radio never stalls in silence.
4. **Next-Track Pre-Resolve & Pre-Cache**: While the current Radio track plays smoothly, silently pre-resolve and cache audio + HD cover for the next 1–2 upcoming programs in background tasks (cancellable on channel switch or Radio stop).
5. **Live Broadcast UI**: Persist selected `channelId` (default `"curated-fm"`), display real elapsed/duration progress bar, lock seek scrubbing & lyric tap-to-seek, hide shuffle/repeat mode button, and project upcoming schedule items as a read-only "Up Next" list.

---

## 5. Golden Cross-Platform Test Vectors (`2026-12-21`, `Asia/Shanghai`)

Verified directly against `radio-catalog-v1.json` (SHA-256 `1f7bd581c499c67cbb17b70887fadffcdf73cfb200da8a7f6a87ec3ad8de7b0d`). Every Swift, Kotlin, and C# implementation MUST match these exact outputs bit-for-bit:

### 5.1 Seeds, SplitMix64 Outputs & Daily Slot Counts

| Channel ID | Seed String | FNV-1a 64-bit Seed | `SplitMix64[0]` | `SplitMix64[1]` | `SplitMix64[2]` | 24h Slots | Artist Violations |
| :--- | :--- | :--- | :--- | :--- | :--- | :---: | :---: |
| `curated-fm` | `curated-fm:2026-12-21` | `0x3CDBB6DF07048C0D` | `0xCA2795A48E2CBA56` | `0xA41627672F43843B` | `0xA4D6E250EFB51151` | `339` | `0` |
| `cpop-fm` | `cpop-fm:2026-12-21` | `0x5086F05D7C359365` | `0x96428A1394C55A2B` | `0x586D7FA05161512E` | `0x1F55E63B8A604A69` | `329` | `0` |
| `western-fm` | `western-fm:2026-12-21` | `0xD544439962B28449` | `0xCAE6EA898C1FA627` | `0x6475DE094367DBC6` | `0x51526E448EEAAE12` | `351` | `0` |
| `night-citypop-fm` | `night-citypop-fm:2026-12-21` | `0x03B2486AD2E5742E` | `0x2091E134EBCE752C` | `0x62A5E1EEBD9FF255` | `0xAFA89448D2C6A0F9` | `337` | `0` |

### 5.2 First 5 Emitted Slots Per Channel (`2026-12-21`)

- **`curated-fm`**:
  1. `#001` `00:00:00` (`latenight`) `cpop-eason-tuofeilun` — 陀飞轮 / 陈奕迅 (`276000` ms)
  2. `#002` `00:04:36` (`latenight`) `cpop-jjlin-tashuo` — 她说 / 林俊杰 (`320000` ms)
  3. `#003` `00:09:56` (`latenight`) `cpop-davidtao-liusha` — 流沙 / 陶喆 (`242000` ms)
  4. `#004` `00:13:58` (`latenight`) `west-cas-apocalypse` — Apocalypse / Cigarettes After Sex (`290000` ms)
  5. `#005` `00:18:48` (`latenight`) `night-utada-first-love` — First Love / 宇多田ヒカル (`257000` ms)
  - *Daypart first slots*: `morning` `#082` `06:01:44` `west-bruno-locked-out-of-heaven` · `afternoon` `#163` `11:30:28` `cpop-jay-feng` · `evening` `#258` `18:02:29` `night-anri-remember-summer-days` · `latenight` (night) `#319` `22:33:09` `west-bruno-leave-the-door-open`
- **`cpop-fm`**:
  1. `#001` `00:00:00` `cpop-stefanie-yujian` — 遇见 / 孙燕姿 (`211000` ms)
  2. `#002` `00:03:31` `cpop-faye-congcongnanian` — 匆匆那年 / 王菲 (`241000` ms)
  3. `#003` `00:07:32` `cpop-jjlin-jiangnan` — 江南 / 林俊杰 (`268000` ms)
  4. `#004` `00:12:00` `cpop-jacky-wenbie` — 吻别 / 张学友 (`306000` ms)
  5. `#005` `00:17:06` `cpop-khalil-sanrenyou` — 三人游 / 方大同 (`251000` ms)
- **`western-fm`**:
  1. `#001` `00:00:00` `west-daftpunk-instant-crush` — Instant Crush / Daft Punk (`337000` ms)
  2. `#002` `00:05:37` `west-wham-last-christmas` — Last Christmas / Wham! (`262000` ms)
  3. `#003` `00:09:59` `west-harrystyles-watermelon-sugar` — Watermelon Sugar / Harry Styles (`180000` ms — clamped from `174000`)
  4. `#004` `00:12:59` `west-billie-bad-guy` — bad guy / Billie Eilish (`194000` ms)
  5. `#005` `00:16:13` `west-adele-easy-on-me` — Easy On Me / Adele (`224000` ms)
- **`night-citypop-fm`**:
  1. `#001` `00:00:00` `night-sza-good-days` — Good Days / SZA (`279000` ms)
  2. `#002` `00:04:39` `night-nujabes-aruarian-dance` — Aruarian Dance / Nujabes (`250000` ms)
  3. `#003` `00:08:49` `night-yoasobi-idol` — アイドル / YOASOBI (`213000` ms)
  4. `#004` `00:12:22` `night-lamp-yume-utsutsu` — ゆめうつつ / Lamp (`340000` ms)
  5. `#005` `00:18:02` `night-anri-shyness-boy` — Shyness Boy / 杏里 (`196000` ms)

---

## 6. Drop-In C# Reference Implementation for Windows / Desktop `PrismWave`

Drop directly into `src/PrismWave.Core/Services/Implementations/PrismRadioCatalogEngine.cs` (pure managed C#, zero Windows P/Invoke — shared identically by both `PrismWave.WinUI` and `PrismWave.Avalonia`).

```csharp
using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using PrismWave_WinUI.Models;

namespace PrismWave_WinUI.Services.Implementations;

public sealed record PrismRadioChannelModel(
    [property: JsonPropertyName("id")] string Id,
    [property: JsonPropertyName("name_zh_hans")] string NameZhHans,
    [property: JsonPropertyName("name_zh_hant")] string NameZhHant,
    [property: JsonPropertyName("name_en")] string NameEn,
    [property: JsonPropertyName("tagline_zh_hans")] string TaglineZhHans,
    [property: JsonPropertyName("tagline_zh_hant")] string TaglineZhHant,
    [property: JsonPropertyName("tagline_en")] string TaglineEn,
    [property: JsonPropertyName("uses_dayparts")] bool UsesDayparts);

public sealed record PrismRadioCatalogTrackModel(
    [property: JsonPropertyName("id")] string Id,
    [property: JsonPropertyName("title")] string Title,
    [property: JsonPropertyName("artist")] string Artist,
    [property: JsonPropertyName("album")] string Album,
    [property: JsonPropertyName("duration_ms")] long DurationMs,
    [property: JsonPropertyName("channels")] IReadOnlyList<string> Channels,
    [property: JsonPropertyName("dayparts")] IReadOnlyList<string> Dayparts);

public sealed record PrismRadioCatalogModel(
    [property: JsonPropertyName("schema_version")] int SchemaVersion,
    [property: JsonPropertyName("schedule_algorithm")] string ScheduleAlgorithm,
    [property: JsonPropertyName("timezone")] string Timezone,
    [property: JsonPropertyName("channels")] IReadOnlyList<PrismRadioChannelModel> Channels,
    [property: JsonPropertyName("tracks")] IReadOnlyList<PrismRadioCatalogTrackModel> Tracks);

/// <summary>
/// Bit-exact cross-platform "prism-radio-v1" deterministic 24-hour FM schedule engine.
/// Produces identical schedules across iOS (Swift), Android (Kotlin), and Desktop PrismWave (C#).
/// </summary>
public sealed class PrismRadioCatalogEngine
{
    public const string DefaultChannelId = "curated-fm";
    public const string ProviderId = "PRISM-FM";
    private const long DayMs = 86_400_000L;
    private const long MinSlotDurationMs = 180_000L;
    private const int ArtistSpacingWindow = 3;
    private static readonly TimeSpan BeijingOffset = TimeSpan.FromHours(8);

    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        PropertyNameCaseInsensitive = false,
        ReadCommentHandling = JsonCommentHandling.Disallow
    };

    public PrismRadioCatalogModel Catalog { get; }

    public PrismRadioCatalogEngine(PrismRadioCatalogModel catalog)
    {
        ArgumentNullException.ThrowIfNull(catalog);
        if (catalog.SchemaVersion != 1 || catalog.ScheduleAlgorithm != "prism-radio-v1")
        {
            throw new FormatException($"Unsupported radio catalog version/algorithm: v{catalog.SchemaVersion} / {catalog.ScheduleAlgorithm}");
        }

        Catalog = catalog;
    }

    public static PrismRadioCatalogEngine Parse(ReadOnlySpan<byte> utf8Json)
    {
        if (utf8Json.Length >= 3 && utf8Json[0] == 0xEF && utf8Json[1] == 0xBB && utf8Json[2] == 0xBF)
        {
            utf8Json = utf8Json[3..];
        }

        var catalog = JsonSerializer.Deserialize<PrismRadioCatalogModel>(utf8Json, JsonOptions)
            ?? throw new FormatException("Failed to deserialize radio-catalog-v1.json.");
        return new PrismRadioCatalogEngine(catalog);
    }

    public static PrismRadioCatalogEngine LoadFromStream(Stream stream)
    {
        using var buffer = new MemoryStream();
        stream.CopyTo(buffer);
        return Parse(buffer.ToArray());
    }

    public static string BeijingDateString(DateTimeOffset utcNow)
    {
        var beijing = utcNow.ToOffset(BeijingOffset);
        return beijing.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
    }

    public static DateTimeOffset BeijingDayStartUtc(string beijingDate)
    {
        var date = DateOnly.ParseExact(beijingDate, "yyyy-MM-dd", CultureInfo.InvariantCulture);
        var startBeijing = new DateTimeOffset(date.Year, date.Month, date.Day, 0, 0, 0, BeijingOffset);
        return startBeijing.ToUniversalTime();
    }

    public static string DaypartForBeijingMinute(long minuteOfDay) => minuteOfDay switch
    {
        < 360 => "latenight",
        < 690 => "morning",
        < 1080 => "afternoon",
        < 1350 => "evening",
        _ => "latenight"
    };

    public static ulong Fnv1a64(string text)
    {
        const ulong offsetBasis = 0xCBF29CE484222325UL;
        const ulong prime = 0x00000100000001B3UL;
        var bytes = Encoding.UTF8.GetBytes(text);
        ulong hash = offsetBasis;
        unchecked
        {
            foreach (var b in bytes)
            {
                hash ^= b;
                hash *= prime;
            }
        }
        return hash;
    }

    public IReadOnlyList<HitsScheduleItemModel> GenerateSchedule(string channelId, DateTimeOffset utcNow)
        => GenerateSchedule(channelId, BeijingDateString(utcNow));

    public PrismRadioChannelModel ResolveChannel(string channelId)
        => Catalog.Channels.FirstOrDefault(c => c.Id == channelId)
            ?? Catalog.Channels.FirstOrDefault(c => c.Id == DefaultChannelId)
            ?? Catalog.Channels[0];

    public IReadOnlyList<HitsScheduleItemModel> GenerateSchedule(string channelId, string beijingDate)
    {
        var channel = ResolveChannel(channelId);
        var resolvedChannelId = channel.Id;

        var channelPool = Catalog.Tracks
            .Where(t => t.Channels.Contains(resolvedChannelId, StringComparer.Ordinal))
            .ToList();
        if (channelPool.Count == 0)
        {
            return Array.Empty<HitsScheduleItemModel>();
        }

        var daypartPools = new Dictionary<string, List<PrismRadioCatalogTrackModel>>(4, StringComparer.Ordinal);
        foreach (var dp in new[] { "morning", "afternoon", "evening", "latenight" })
        {
            var filtered = channelPool
                .Where(t => t.Dayparts.Contains(dp, StringComparer.Ordinal))
                .ToList();
            daypartPools[dp] = filtered.Count > 0 ? filtered : channelPool;
        }

        var rng = new SplitMix64(Fnv1a64($"{resolvedChannelId}:{beijingDate}"));
        var queues = new Dictionary<string, List<PrismRadioCatalogTrackModel>>(StringComparer.Ordinal);
        var recentArtists = new List<string>(ArtistSpacingWindow + 1);
        string? lastTrackId = null;

        var dayStartUtc = BeijingDayStartUtc(beijingDate);
        var programs = new List<HitsScheduleItemModel>(360);
        long cursorMs = 0;
        int slot = 0;

        while (cursorMs < DayMs)
        {
            slot++;
            var dp = DaypartForBeijingMinute(cursorMs / 60_000L);
            var poolKey = channel.UsesDayparts ? dp : "all";
            var pool = channel.UsesDayparts ? daypartPools[dp] : channelPool;

            if (!queues.TryGetValue(poolKey, out var queue))
            {
                queue = FisherYates(pool, ref rng);
                queues[poolKey] = queue;
            }

            var track = PickNextTrack(queue, pool, ref rng, recentArtists, lastTrackId);
            var durationMs = Math.Max(track.DurationMs, MinSlotDurationMs);
            var endMs = Math.Min(cursorMs + durationMs, DayMs);
            var startAt = dayStartUtc.AddMilliseconds(cursorMs);
            var endAt = dayStartUtc.AddMilliseconds(endMs);
            var stationTrackId = $"{resolvedChannelId}:{beijingDate}:{slot:000}:{track.Id}";
            var virtualUrl = $"online://radio/{resolvedChannelId}/{track.Id}";

            var trackModel = new TrackModel(
                Id: stationTrackId,
                Path: virtualUrl,
                Title: track.Title,
                Artist: track.Artist,
                Album: track.Album,
                Duration: FormatDuration(durationMs),
                CoverPath: null,
                IsRemote: true,
                Provider: ProviderId,
                PlaybackUrl: virtualUrl,
                DurationSeconds: durationMs / 1000d,
                OnlineProviderTrackId: null);

            programs.Add(new HitsScheduleItemModel(
                Slot: slot,
                StationTrackId: stationTrackId,
                Window: channel.UsesDayparts ? dp : "all-day",
                StartAt: startAt,
                EndAt: endAt,
                Track: trackModel));

            recentArtists.Add(NormalizeArtist(track.Artist));
            if (recentArtists.Count > ArtistSpacingWindow)
            {
                recentArtists.RemoveAt(0);
            }

            lastTrackId = track.Id;
            cursorMs = endMs;
        }

        return programs;
    }

    public HitsStateSnapshot CreateSnapshot(string channelId, DateTimeOffset utcNow)
    {
        var now = utcNow.ToUniversalTime();
        var beijingDate = BeijingDateString(now);
        var resolvedChannelId = ResolveChannel(channelId).Id;
        var programs = GenerateSchedule(resolvedChannelId, beijingDate);
        var current = programs.FirstOrDefault(p => p.Contains(now));
        var next = programs.FirstOrDefault(p => p.StartAt > now);
        var offsetSeconds = current is null
            ? 0d
            : Math.Max(0d, (now - current.StartAt).TotalSeconds);

        return new HitsStateSnapshot(
            Status: current is not null ? HitsStatusKind.Ready : HitsStatusKind.Standby,
            Description: current is not null ? $"On air · {resolvedChannelId}" : "Standby",
            EditionDate: beijingDate,
            CurrentUtcTime: now,
            Tracks: programs,
            CurrentTrack: current,
            NextTrack: next,
            PlaybackOffsetSeconds: offsetSeconds,
            UsingCache: true,
            IsRefreshing: false);
    }

    private static PrismRadioCatalogTrackModel PickNextTrack(
        List<PrismRadioCatalogTrackModel> queue,
        List<PrismRadioCatalogTrackModel> pool,
        ref SplitMix64 rng,
        List<string> recentArtists,
        string? lastTrackId)
    {
        if (queue.Count == 0)
        {
            queue.AddRange(FisherYates(pool, ref rng));
        }

        int FindMatch(int windowLen)
        {
            int start = windowLen > 0 ? Math.Max(0, recentArtists.Count - windowLen) : recentArtists.Count;
            for (int idx = 0; idx < queue.Count; idx++)
            {
                var candidate = queue[idx];
                if (string.Equals(candidate.Id, lastTrackId, StringComparison.Ordinal))
                {
                    continue;
                }

                var artistKey = NormalizeArtist(candidate.Artist);
                bool collision = false;
                for (int r = start; r < recentArtists.Count; r++)
                {
                    if (string.Equals(recentArtists[r], artistKey, StringComparison.Ordinal))
                    {
                        collision = true;
                        break;
                    }
                }

                if (!collision)
                {
                    return idx;
                }
            }

            return -1;
        }

        int match = FindMatch(ArtistSpacingWindow);
        if (match < 0 && queue.Count < pool.Count)
        {
            queue.AddRange(FisherYates(pool, ref rng));
            match = FindMatch(ArtistSpacingWindow);
        }

        if (match >= 0)
        {
            var picked = queue[match];
            queue.RemoveAt(match);
            return picked;
        }

        for (int w = ArtistSpacingWindow - 1; w >= 0; w--)
        {
            match = FindMatch(w);
            if (match >= 0)
            {
                var picked = queue[match];
                queue.RemoveAt(match);
                return picked;
            }
        }

        var fallback = queue[0];
        queue.RemoveAt(0);
        return fallback;
    }

    private static List<PrismRadioCatalogTrackModel> FisherYates(
        List<PrismRadioCatalogTrackModel> source,
        ref SplitMix64 rng)
    {
        var list = new List<PrismRadioCatalogTrackModel>(source);
        for (int i = list.Count - 1; i > 0; i--)
        {
            int j = (int)(rng.NextUInt64() % (ulong)(i + 1));
            (list[i], list[j]) = (list[j], list[i]);
        }

        return list;
    }

    private static string NormalizeArtist(string artist)
        => artist.Trim().ToLowerInvariant();

    private static string FormatDuration(long durationMs)
    {
        var ts = TimeSpan.FromMilliseconds(Math.Max(0, durationMs));
        return $"{(int)ts.TotalMinutes:00}:{ts.Seconds:00}";
    }

    public struct SplitMix64
    {
        private ulong _state;

        public SplitMix64(ulong seed) => _state = seed;

        public ulong NextUInt64()
        {
            unchecked
            {
                _state += 0x9E3779B97F4A7C15UL;
                ulong z = _state;
                z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9UL;
                z = (z ^ (z >> 27)) * 0x94D049BB133111EBUL;
                return z ^ (z >> 31);
            }
        }
    }
}
```

---

## 7. Cloud-First + Local-Fallback Catalog Sync (`shanbei2033/prismwave-hits`)

> Companion Desktop Guide: [`docs/PRISMWAVE-DESKTOP-SYNC-GUIDE.md §9.8`](../../docs/PRISMWAVE-DESKTOP-SYNC-GUIDE.md#98-cloud-first-catalog-refresh-from-shanbei2033prismwave-hits)

All 3 platforms (iOS Swift, Android Kotlin, Desktop `.NET 10` C#) stay in daily track parity by syncing `radio/radio-catalog-v1.json` from `shanbei2033/prismwave-hits` **non-blockingly** while preserving `0ms` cold-start playback and complete offline resilience:

### 7.1 Cold-Start Priority & China-Fast CDN Race Ladder

1. **Cold-Start Load Priority (Synchronous, `0ms` Network Wait)**:
   - **(a)** Valid cached cloud `radio-catalog-v1.json` on disk:
     - iOS: `Caches/PrismRadio/radio-catalog-v1.json`
     - Android: `<cacheDir>/PrismRadio/radio-catalog-v1.json`
     - Desktop `PrismWave`: `%LocalAppData%\PrismWave\radio\radio-catalog-v1.json`
   - **(b)** Bundled / `<EmbeddedResource>` `radio-catalog-v1.json`
   - **(c)** Minimal embedded emergency fallback
2. **Cloud Refresh Race Order (Same CDN Ladder as Home Trends)**:
   1. `https://cdn.jsdelivr.net/gh/shanbei2033/prismwave-hits@main/radio/radio-catalog-v1.json` (`0ms` stagger)
   2. `https://fastly.jsdelivr.net/gh/shanbei2033/prismwave-hits@main/radio/radio-catalog-v1.json` (`0ms` stagger)
   3. `https://raw.githubusercontent.com/shanbei2033/prismwave-hits/main/radio/radio-catalog-v1.json` (`250ms` stagger)
3. **Mandatory Guardrails**:
   - **Freshness TTL**: `6 hours` (bypassed only on explicit manual user refresh `force = true`), with single-flight concurrent call deduplication.
   - **Time & Size Caps**: Total race budget `<= 5s`, maximum payload `<= 2 MB`, no non-allowlisted redirects.
   - **Strict Validation Before Caching / Hot-Swap**: Must parse as valid UTF-8 JSON (stripping optional UTF-8 BOM), with `schema_version == 1`, `schedule_algorithm == "prism-radio-v1"`, `channels.count >= 4`, `tracks.count >= 50`, unique IDs, positive `duration_ms`, and **zero `audius` track IDs**.
   - **Atomic Persistence & Live Hot-Swap**: Write clean UTF-8 JSON to a sibling `.tmp` file + atomic move/replace, then atomically swap the active `PrismRadioCatalogEngine` reference and clear any cached schedules. Malformed or failed downloads MUST NEVER overwrite an existing valid disk cache or active engine. While live radio playback is active, defer switching away from the currently playing track until its natural slot rollover (or stop) so audio never cuts off mid-song.

### 7.2 §9.8 Drop-In `.NET 10` C# Cloud Refresh for `HitsService.cs`

Requires **zero rework** to `PrismRadioCatalogEngine.cs` or the existing 4-channel UI (`HitsStatusPage`):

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
private PrismRadioCatalogEngine _engine = LoadBootEngine(CatalogCachePath); // disk cache -> embedded resource
private DateTimeOffset _lastCloudSyncUtc;

public async Task<bool> RefreshCloudCatalogIfNeededAsync(bool force = false, CancellationToken ct = default)
{
    if (!force && DateTimeOffset.UtcNow - _lastCloudSyncUtc < TimeSpan.FromHours(6)) return false;
    if (!await _cloudSyncGate.WaitAsync(0, ct).ConfigureAwait(false)) return false;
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
