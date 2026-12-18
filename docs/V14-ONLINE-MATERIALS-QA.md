# v14 Online Materials and QA

## Behavior and privacy

Fresh installs enable the single Settings → Online Materials switch by default. A saved user choice takes precedence, including an explicit opt-out. Source-specific personal restrictions remain build-gated; Release does not gain the private AMLL, NetEase, Unison, or supplemental artwork integrations. Local tags and manual edits remain authoritative, and a miss or failed request never replaces existing data.

Matching requests may send the current or visible track's title, artist, album, and duration to identify metadata, covers, portraits, or lyrics. AMLL may additionally receive an available provider track ID (QQ MID or NetEase ID) and ISRC. Provider categories are metadata/catalog and cover sources (MusicBrainz and Deezer, plus authorized personal NetEase and TheAudioDB artwork); artist-portrait sources (NetEase and Deezer, plus authorized TheAudioDB); and timed-lyrics sources (LRCLIB, plus authorized AMLL, NetEase, and Unison). No audio, filename, path, or full-library list is uploaded. Diagnostics contain only provider, HTTP status, redirect host, parse/cache/retry categories, duration, and sanitized failure type; they never contain query values.

Transient metadata retries run without another UI event, with four scheduled retries per track, exponential intervals starting at 45 seconds, and a 24-hour maximum interval. HTTP `Retry-After` is honored for 429 and 503 responses up to that maximum; a 300-second server delay is not replaced with the 45-second base interval. Permission denial and no-match are not transient retries. A successful no-match retains a 15-minute in-memory cooldown. Track changes, disabling Online Materials, disconnection, and leaving the active lifecycle cancel old work; retry state is bounded to 384 tracks.

## Offline tests and build

This checkout has no Gradle wrapper. Use the installed Gradle 8.13 distribution from the repository root:

```powershell
& 'D:\Android\tools\gradle-8.13\bin\gradle.bat' `
  :app:testDebugUnitTest :app:assembleLocaltest `
  -PprismflowOwnerWordLyricsDefaults=true `
  -PprismflowPersonalArtwork=true `
  -PprismflowPersonalNetEaseLyrics=true `
  -PprismflowPersonalLyrics=true
```

Focused deterministic mocks use `MetadataRetryPolicyTest`, which drives a fake clock/scheduler for silent-page retry, retry exhaustion, lifecycle cancellation, and a 300-second `Retry-After`; `ArtistPortraitRepositoryTest` supplies fake 401/403/429/503/timeout outcomes and asserts one final diagnostic per lookup. `OnlineMaterialsTest` checks the generated `BuildConfig.ONLINE_MATERIALS_DEFAULT`, not just a helper. No test calls a live provider. There is no in-app mock-provider switch.

## Synthetic local import

QA's fixture corpus is `D:\Android\PrismFlow-v13-fixtures`; retain its WAV, same-basename PNG, LRC, manifest, README, and SHA256SUMS files together. Transfer the folder through ordinary file sharing to a folder visible in the Android Files picker, then in PrismFlow open More → Settings → Local library → Add folder, select the corpus directory, and grant its SAF tree permission. Do not use ADB or an emulator.

In Library, verify the complete-tag WAV retains its embedded title, artist, and album and prefers its matching bright cover/LRC sidecars. Verify the intentionally incomplete WAV retains its fallback values and picks up its dark cover/LRC sidecars. Repeat with Online Materials off and on; local tags, manual edits, and sidecars must remain unchanged after a provider miss. These synthetic titles are not proof of a real provider match.

For mock-only provider diagnosis, run `:app:testDebugUnitTest --tests '*MetadataRetryPolicyTest' --tests '*ArtistPortraitRepositoryTest' --tests '*OnlineMaterialsTest'`; the fake responses are embedded in those unit tests. The device import checks local SAF behavior only and must not be represented as a live-service test.

## Known limits and device handoff

Android still has no concrete authorized QQ lyrics transport. The code has an injectable `QqLyricsTransport` boundary and mock parser tests, but no confirmed permitted Android endpoint/client or licensed timed-text source; wiring an undocumented endpoint or treating QQ search results as lyric access would be unreliable and could violate source terms. No QQ lyrics are claimed. LRCLIB live compatibility, redirect behavior, and service availability remain unverified by offline mocks.

Build v14 as an independent APK (`versionCode` 14, `versionName` `0.1.0-prismflow-internal.14`). This work does not install or launch the APK on the Pixel; its v13 evidence capture, installed package, first-install time, and data must remain untouched. Record the APK SHA-256, application ID, signer fingerprint, and any build/test failures at handoff. Device acceptance should happen only after the v13 evidence capture is complete and the acceptance owner authorizes a separate v14 test window.
