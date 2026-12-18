# v16 Online Materials Retry Follow-up

## Retry policy

Metadata retry entries distinguish `TRANSIENT_PENDING`, `NO_MATCH_COOLDOWN`, and `PERMANENT`. A transient failure schedules at most four retries with exponential delays starting at 45 seconds and deterministic-in-tests ±20% jitter. A provider `Retry-After` delta-seconds or HTTP-date is a minimum delay, bounded to 24 hours; jitter never shortens it. The final metadata-enrichment diagnostic is emitted by the retry coordinator after scheduling, with `retry=scheduled` or `retry=exhausted`; provider-result events no longer claim a retry before that decision.

A no-match starts a 15-minute cooldown but does not enqueue a timer. Pause/resume only re-arms transient-pending work, so waiting through a no-match cooldown never triggers a lookup by itself; once the cooldown expires, a later normal enrichment trigger may check again. No-match retains the previous transient-attempt count. Permission failures remain permanent until an explicit retry action or state reset.

Portrait backoff is source-specific, typed, and in-memory. It honors 429/503 `Retry-After`, uses the same bounded jitter for transient retries, does not schedule permission/no-match outcomes, and emits its final retry classification after recording the outcome. Portrait no-match cooldown expiry allows a later lookup trigger but does not run an independent timer.

## State lifetime and bounds

Metadata retry state is Activity-owned and capped at 384 least-recently-used track entries. Track changes, connectivity changes, and `onStop` cancel active jobs/timers but retain budgets while the Activity remains alive; `onStart` re-arms only transient-pending entries. Explicit Retry Artwork clears the retry registry, and Activity destruction clears it. Activity recreation/destruction and process death can therefore reset metadata retry budgets; they are not durable across process restarts. When the 384-entry cap is exceeded, least-recently-used metadata budgets are evicted and a later lookup can start fresh.

Portrait retry state is a process-local singleton capped at 256 least-recently-used source/artist entries. Explicit portrait backoff reset and process death clear it; capacity eviction can reset an older entry. Neither registry promises permanent or cross-process retry budgets.

## Build and verification

Build the private localtest variant with the authorized private source flags:

```powershell
& 'D:\Android\tools\gradle-8.13\bin\gradle.bat' :app:testDebugUnitTest :app:assembleLocaltest `
  -PprismflowOwnerWordLyricsDefaults=true `
  -PprismflowPersonalArtwork=true `
  -PprismflowPersonalNetEaseLyrics=true `
  -PprismflowPersonalLyrics=true
```

The focused retry/portrait/diagnostic suite passes. Full `:app:testDebugUnitTest` passes with 195 tests, 0 failures, 0 errors, and 1 skipped; `:app:assembleLocaltest` passes with all four private source build properties enabled. Generated localtest `BuildConfig` confirms `ONLINE_MATERIALS_DEFAULT`, `OWNER_WORD_LYRICS_DEFAULTS`, `PERSONAL_ARTWORK`, `PERSONAL_NETEASE_LYRICS`, and `PERSONAL_UNISON_LYRICS` are all `true`.

The APK is `app/build/outputs/apk/localtest/app-localtest.apk` (40,080,042 bytes), SHA-256 `915FD8E9A685528832083920FBC193122C001BA5D8054E138F1EFF3C3F4A987C`, application ID `io.github.shanbei2033.prismwave.nativeapp.prismflowqa.localtest`, versionCode `16`, and versionName `0.1.0-prismflow-internal.16`. It verifies with Android Debug signer certificate SHA-256 `d671aa8f4dc14e34145c77a510ca72c18919a54652e4320e521f41792c7b3ac1`.

## Known limits

No authorized concrete Android QQ lyrics transport is implemented. Do not infer live LRCLIB compatibility from deterministic mocks. No live provider, ADB, emulator, or Pixel operation is part of this work; v16 must not replace the acceptance team's installed package.
