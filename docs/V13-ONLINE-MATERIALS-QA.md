# v13 Online Materials and QA

## Behavior and known comparison findings

The localtest build exposes one Settings → Online Materials switch for automatic metadata, cover, artist-portrait, and timed-lyrics lookups. Its first-run default is enabled only when the Debug-derived build has all four private flags enabled. Local tags and manual edits remain authoritative, and network misses or failures do not replace existing material. Provider-specific controls are not shown; private source restrictions and production build gates remain in place.

The Android-side causes of the earlier coverage gap are distinct opt-in/build gates for metadata and artwork, artist portraits, and lyrics; several private lyric sources were independently disabled by default. Android's automatic lyric assembly still cannot include QQ: the source tree has a QQ transport interface and parser but no concrete authorized transport. Android already declares `INTERNET`. The LRCLIB search-query difference is not confirmed as an online root cause: offline tests exercise request construction and mocked response behavior, but do not establish live service compatibility. The 4-second connect timeout, 5-second read timeout, and disabled redirect-following are variables to investigate, not proven causes.

## Build and offline mock tests

This checkout has no Gradle wrapper. Run from the repository root with the installed Gradle 8.13 distribution:

```powershell
& 'D:\Android\tools\gradle-8.13\bin\gradle.bat' `
  :app:testDebugUnitTest :app:assembleLocaltest `
  -PprismflowOwnerWordLyricsDefaults=true `
  -PprismflowPersonalArtwork=true `
  -PprismflowPersonalNetEaseLyrics=true `
  -PprismflowPersonalLyrics=true
```

For focused offline policy/diagnostic/provider tests, add `--tests '*OnlineMaterialsTest' --tests '*OnlineLookupDiagnosticsTest' --tests '*OfficialOnlineLyricsTest' --tests '*DesktopNetEaseLyricsTest'` after `:app:testDebugUnitTest`. These tests use injected deterministic responses and make no provider network requests; they assert Android's LRCLIB `/api/search` request uses `track_name` and `artist_name` and cover success, no match, 401/403, 429, 5xx, malformed response, and timeout. This validates local request construction and failure mapping, not the live endpoint's availability or a desktop-side root cause. Do not infer online availability from a passing mock.

## Synthetic local import

QA's fixture directory is `D:\Android\PrismFlow-v13-fixtures`. Its `SHA256SUMS.txt` was verified against the eight corpus files. Copy the whole directory, preserving filenames and sidecar adjacency, to a folder visible in the shared device's Files app (for example, `Download/PrismFlow-v13-fixtures`); do not use ADB or emulator paths.

1. Open PrismFlow → More → Settings → Local library → Add folder.
2. In Android's folder picker, select `PrismFlow-v13-fixtures` and grant access to the folder.
3. Open Library and confirm the two tracks. `Synthetic Track Complete.wav` should use its embedded title, artist (`Synthetic Artist Complete`), and album (`Synthetic QA Album Bright`); its bright same-basename PNG and timed LRC should be picked up as sidecars.
4. `Synthetic Track Missing.wav` contains title but intentionally lacks artist/album. It should retain the app's fallback values, with its dark same-basename PNG and timed LRC found locally. These synthetic names are not intended to prove an online provider match.
5. With Online Materials switched off, verify the local tags, covers, and lyrics remain. With it on, verify the single status/control and ensure a network miss leaves the existing local/manual values intact. Do not use a real network response as a deterministic mock result.

To test provider outcomes deterministically, run the focused Gradle tests above; there is no hidden provider picker or in-app mock switch. No shared-device/emulator import or live-service test was performed in this checkout.
