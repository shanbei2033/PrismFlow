# v15 Online Materials Retry Follow-up

## Retry behavior

Track changes cancel the active enrichment request without clearing per-track retry attempts or no-match cooldowns. Network loss and lifecycle stop cancel pending retry timers while retaining their budgets and deadlines; reconnect and lifecycle start re-arm remaining work. The explicit Retry Artwork action and activity destruction remain the only coordinator-wide clear points.

Portrait lookups keep source-specific, in-memory backoff. Permission denials (401/403) are not retried automatically; 429/503 `Retry-After` delta-seconds and HTTP-date values are honored up to 24 hours; parse/transient failures receive at most four scheduled retries with exponential delays starting at 45 seconds; a no-match receives a 15-minute cooldown. Portrait diagnostics emit one final typed outcome per source lookup.

The Online Materials privacy text distinguishes generic matching fields (title, artist, album, duration) from provider identifiers: NetEase lyric lookup may receive its NetEase track ID, while AMLL may use an available QQ MID, NetEase ID, or ISRC. These fields are sent only to sources that need them; actual query values are not displayed or written to diagnostics.

## Verification and artifact

The full `:app:testDebugUnitTest :app:assembleLocaltest` run passed with all four authorized private localtest build properties enabled: 186 tests, 0 failures, 0 errors, 1 skipped. The APK is `app/build/outputs/apk/localtest/app-localtest.apk` (39,734,136 bytes), SHA-256 `D4AFCA0189C4D4D27BFC12FD7F53B6043B264B7D4141A041B9744814AA2E4725`, application ID `io.github.shanbei2033.prismwave.nativeapp.prismflowqa.localtest`, `versionCode` 15, and `versionName` `0.1.0-prismflow-internal.15`. It is signed with the Android debug certificate, SHA-256 `d671aa8f4dc14e34145c77a510ca72c18919a54652e4320e521f41792c7b3ac1`.

No live provider, ADB, emulator, or Pixel operation was used. Android still has no confirmed authorized concrete QQ lyrics transport; live LRCLIB compatibility remains unverified. This APK does not replace or alter the v14 package currently under Pixel evidence capture.
