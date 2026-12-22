<div align="center">
  <h1>PrismFlow</h1>
  <img src="assets/pf-icon-rounded-1024.png" alt="PrismFlow Logo" width="128">
  <br>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPLv3-blue" alt="License"></a>
  <a href="https://github.com/shanbei2033/PrismFlow/releases"><img src="https://img.shields.io/badge/release-v0.2.0--beta.12-blue" alt="Release"></a>
  <img src="https://img.shields.io/badge/Android-10%2B-3DDC84" alt="Android">
  <img src="https://img.shields.io/badge/iOS-17%2B-000000" alt="iOS">
  <a href="https://github.com/shanbei2033/PrismWave"><img src="https://img.shields.io/badge/PrismWave-Mobile-blueviolet" alt="PrismWave Mobile"></a>
</div>

[中文说明](./README_zh.md)

> You are viewing the standalone **iOS** branch (`ios`). For Android, see [`android`](https://github.com/shanbei2033/PrismFlow/tree/android); for the unified repo, see [`main`](https://github.com/shanbei2033/PrismFlow/tree/main).

> Let music flow freely.

**PrismFlow** is the official mobile edition of [PrismWave](https://github.com/shanbei2033/PrismWave), built natively for **Android (Kotlin + Jetpack Compose + Media3)** and **iOS (Swift + SwiftUI + AVFoundation + iOS 26 Liquid Glass)**.
It shares PrismWave's online catalog and radio ecosystem ([prismwave-hits](https://github.com/shanbei2033/prismwave-hits)) and is tuned for mainland China networks and weak-network resilience.

## What's new in v0.2.0-beta.12

Repository development is organized across three branches: unified integration on [`main`](https://github.com/shanbei2033/PrismFlow/tree/main), standalone Android code on [`android`](https://github.com/shanbei2033/PrismFlow/tree/android), and standalone iOS code on [`ios`](https://github.com/shanbei2033/PrismFlow/tree/ios).

- **feat (Brand Icon Refresh)**: Redesigned the `Pf` brand icon (`#FFFFFF` / `#050505`) aligned on the exact same optical grid, cap height, baseline, stem weight, and `f`-to-`w` x-height as desktop **PrismWave (`Pw`)**, with opaque alpha-free `1024×1024` iOS `AppIcon` assets (Light / Dark / Tinted, Build 28), Android Adaptive Icon (`#FFFFFF` background + 66% safe-zone centered foreground) + Android 13+ Material You `<monochrome>` themed icon + 5-density (`mdpi`–`xxxhdpi`) legacy square/round mipmaps (v19), and refreshed README/vector brand marks.
- **feat (Android Online Speedup & UI Polish)**: Accelerated Android online playback and HITS Radio with concurrent QQ `smartbox` + `shc6` racing, top-2 speculative candidate racing (keeping 30s VIP trial filtering), `DefaultLoadControl` 900ms fast start, instant HITS Radio cold start with deferred 2-slot prewarming, and a ~1.8s auto-dismiss floating top notice banner (with smooth slide/fade transitions, Reduced Motion awareness, and manual `×` dismiss).
- **fix**: Added a `30s→60s→120s` GDStudio `HTTP 521` / `5xx` outage circuit breaker (0ms skip across online playback, HITS Radio, search, and cover fallback, plus 0ms skipping of tripped GDStudio-only source groups) and fixed `SourcePriority` expired-cooldown ranking; replaced Android's `Glyph.Refresh` with an iOS SF Symbols `arrow.clockwise`-proportioned refresh icon; and eliminated the momentary purple-black GPU checkerboard flash on Android FullPlay open by replacing mutable `Bitmap.setPixels` double-buffering / manual `Bitmap.recycle()` in `PrismOrganicAmbientArt` with per-frame immutable Compose `ImageBitmap` swaps over an opaque base fill.

### What's new in v0.2.0-beta.11

- **feat**: Added a zero-dependency pure-Kotlin bit-exact **Apple Lossless (ALAC) software decoder and Media3 `AlacAudioRenderer`** on Android (supporting 16/20/24/32-bit mono/stereo/multichannel `.m4a` ALAC directly through the 10-band EQ pipeline), expanded `PrismEqualizerAudioProcessor` across all 8 linear PCM encodings, and upgraded Android Search with 450ms auto-debounce, `All / Local / Online` scope chips, a Library-to-Online one-tap jump, and progressive China-first streaming across NetEase, QQ (`smartbox` + `shc6`), Kuwo, and cooldown-guarded GDStudio.
- **fix**: Fixed Android `.m4a` silent playback (adding software ALAC decoding, `DefaultRenderersFactory.setEnableDecoderFallback(true)`, CBR seeking, and unsupported-audio-track detection in `NativePlayback`); fixed Chinese IME `clearFocus()` wiping submitted online search queries on Android; and eliminated out-of-order streaming snapshot drops in `PublicSearchRepository`.

### What's new in v0.2.0-beta.10

- **feat**: Added iOS 120Hz ProMotion Hero-Cover enter/exit transitions (`CADisplayLink` frame scheduling, single-scalar progress, and analytic shadow fade), Liquid Glass OFF translucent frosted media overlay buttons and a frosted white Top 100 Play CTA, and 24/7 Cloud-First HITS Radio synced with `prismwave-hits` (50% curated classics / 50% live daily hits); added Android mainland China weak-network acceleration with jsDelivr CDN mirror racing for Home and Trends, concurrent NetEase/QQ/Kuwo/LX playback racing, and unlocked NetEase/QQ/iTunes HD cover rescue.
- **fix**: Stopped failure auto-skip in HITS Radio on both platforms—retaining the failed slot with manual retry on Android and iOS; added a global GDStudio concurrency cap and HTTP 429 circuit-breaker on Android; and fixed Search local-result collapse and 120Hz card overlap on Android.

### Earlier highlights (v0.2.0-beta.1 – beta.9)

- Liquid Glass UI on both platforms (native iOS 26 `.glassEffect` and Android Backdrop GPU glass) with a floating player dock and organic fluid Full Play backdrop.
- Global 10-band parametric equalizer with desktop-compatible `PW-EQ1:` preset share codes.
- Bilingual word-synced TTML / YRC / QRC lyrics with Chinese translation backfill and per-source toggles.
- NetEase VIP login (QR scan & cookie import), custom LX Music `.js`/`.json` sources, optional iOS Apple Music integration, true disk audio cache with next-track prefetch, and multi-language UI (Simplified Chinese, Traditional Chinese, English).

## Features

- Local music library scan and file/folder import with incremental fingerprinting, embedded/sidecar artwork and lyrics (MP3 ID3v2, M4A/ALAC, FLAC, OGG, WAV), and online-to-library persistence
- Online Home powered by [prismwave-hits](https://github.com/shanbei2033/prismwave-hits) (Top 100 Trends, recommendations, daily albums, genres, channels) with jsDelivr CDN mirror racing and unified local/online search
- Mainland China multi-source playback & metadata engine: NetEase, QQ, Kuwo, Kugou, Migu, GDStudio, and sandboxed LX Music `.js`/`.json` sources, with 30s VIP trial filtering, NetEase VIP login, and HD cover rescue
- 24/7 Cloud-First HITS Radio and 4-channel curated FM (`prism-radio-v1`), synchronized with desktop PrismWave, with next-slot prewarming, real broadcast progress, and manual retry
- 120Hz ProMotion / high-refresh Liquid Glass interface with a floating player dock, Hero-Cover Full Play transitions, fluid cover-derived ambient backdrop, and translucent queue/lyrics overlays
- Bilingual word-synced lyrics stage: local/embedded lyrics plus AMLL TTML, LunaBeat, Zennmn, NetEase YRC, QQ, Kugou, and LRCLIB with per-source toggles, Chinese translation backfill, font size, and timing offset controls
- Global 10-band equalizer (`31 Hz`–`16 kHz`) with 6 built-in presets, custom presets, and `PW-EQ1:` preset exchange with desktop PrismWave
- True disk audio cache and background next-track prefetch for instant replay and offline listening
- Optional iOS Apple Music dual-mode integration (iTunes/Apple Music catalog fallback and `MPMusicPlayerController` system playback linkage, no paid Apple Developer account required)
- Multi-language UI (Simplified Chinese, Traditional Chinese, English) with system light/dark theme support

## Stack

- **Android**: Kotlin, Jetpack Compose + Material 3, AndroidX Media3 (ExoPlayer / MediaSession / `SimpleCache`), Coil, Kyant0 Backdrop (`io.github.kyant0:backdrop:1.0.6`), QuickJS (`quickjs-kt`), Android 10+ (API 29+, compileSdk 36)
- **iOS**: Swift 5.9, SwiftUI (`@Observable`, iOS 26 native `.glassEffect` Liquid Glass), AVFoundation (`AVPlayer` / `MTAudioProcessingTap` / CoreAudio fallback), `JavaScriptCore`, `MediaPlayer`, XcodeGen, iOS 17+
- **Shared catalog & radio**: [prismwave-hits](https://github.com/shanbei2033/prismwave-hits) feeds & jsDelivr CDN mirrors, `shared/radio/radio-catalog-v1.json` (`prism-radio-v1`), and the `PW-EQ1:` preset format shared with [PrismWave](https://github.com/shanbei2033/PrismWave)

## Branches & Project layout

| Branch | Purpose |
| :--- | :--- |
| [`main`](https://github.com/shanbei2033/PrismFlow/tree/main) | Unified integration branch containing both Android and iOS codebases, shared radio catalog, docs, and CI |
| [`android`](https://github.com/shanbei2033/PrismFlow/tree/android) | Standalone Android codebase (`app/`, Gradle scripts, `shared/radio/`, Android CI) |
| [`ios`](https://github.com/shanbei2033/PrismFlow/tree/ios) | Standalone iOS codebase (`ios/`, `shared/radio/`, iOS CI) |

```text
PrismFlow/
  app/                   Android app (Kotlin, Jetpack Compose, Media3, 10-band EQ, unit tests)
  ios/                   iOS app (Swift, SwiftUI, AVFoundation, XcodeGen project.yml, XCTest)
  shared/radio/          Cross-platform prism-radio-v1 catalog & spec (shared with PrismWave)
  .github/workflows/     GitHub Actions CI for Android (.apk) and iOS (.ipa)
  assets/                Brand icon & vector logo assets
  docs/                  Lyrics/source research, desktop sync guide, third-party notices
  tools/                 Test audio fixture scripts
```

## Build & Test

### Android

Requires JDK 21 (JVM 17 bytecode target), Gradle 8.13, Android SDK Platform 36, and Build Tools 36.0.0.

```powershell
git checkout android
gradle :app:testDebugUnitTest :app:assembleDebug
```

### iOS

Requires macOS, Xcode 16 / 26 (iOS 26 SDK enables native `.glassEffect` Liquid Glass), and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
git checkout ios
cd ios
xcodegen generate

# Run iOS Simulator unit tests
xcodebuild test \
  -project PrismFlow.xcodeproj \
  -scheme PrismFlow \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  CODE_SIGNING_ALLOWED=NO

# Build unsigned Release device app
xcodebuild build \
  -project PrismFlow.xcodeproj \
  -scheme PrismFlow \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=""
```

GitHub Actions CI runs automated tests and builds via [`.github/workflows/android-build.yml`](https://github.com/shanbei2033/PrismFlow/blob/android/.github/workflows/android-build.yml) and [`.github/workflows/ios-build.yml`](.github/workflows/ios-build.yml).

## Latest release: v0.2.0-beta.12 (Beta)

Download the latest Beta release packages from the [v0.2.0-beta.12 release page](https://github.com/shanbei2033/PrismFlow/releases/tag/v0.2.0-beta.12):

- **Android (`.apk`)**: Install the `.apk` directly on Android 10 (API 29) or later.
- **iOS (`.ipa`)**: Unsigned Release `.ipa` for iOS 17.0 or later (automatically enables native Liquid Glass on iOS 26). Install with **SideStore**, **Sideloadly**, **AltStore**, **TrollStore**, or personal signing.

See the [release notes](docs/releases/v0.2.0-beta.12.md) for the full list of changes.

## Audio notes

- **Android**: Uses **AndroidX Media3** (ExoPlayer + MediaSession + `SimpleCache` disk cache) with a real-time `BaseAudioProcessor` 10-band biquad peaking equalizer (`31 Hz`–`16 kHz`, `-12` to `+12 dB`) and headroom compensation (`-maxGain dB`).
- **iOS**: Uses **AVFoundation** (`AVPlayer`) with a real-time `MTAudioProcessingTap` 10-band biquad EQ DSP, `AVURLAssetOverrideMIMETypeKey` FLAC seeking, streaming disk cache (`AudioCacheManager`), and a **CoreAudio** (`AVAudioPlayer`) fallback for mislabeled or non-standard local containers.
- **PrismWave parity**: Both mobile clients share the same 6 built-in presets and exchange custom EQ curves with desktop [PrismWave](https://github.com/shanbei2033/PrismWave) via `PW-EQ1:` codes. When iOS system Apple Music linkage (`MPMusicPlayerController`) is active, playback is handled by the system Music daemon without local EQ or disk caching.

## Acknowledgements

- [PrismWave](https://github.com/shanbei2033/PrismWave): desktop counterpart, core architecture, and `PW-EQ1:` equalizer format; see the [PrismWave Desktop Sync Guide](docs/PRISMWAVE-DESKTOP-SYNC-GUIDE.md).
- [GlowMusic](https://github.com/yulongc659-del/GlowMusic): multi-source TTML / word-synced lyrics and catalog source research; see the [GlowMusic Source & Lyrics Report](docs/GLOWMUSIC-SOURCE-LYRICS-REPORT.md).
- [QQMusicDecoder](https://github.com/WXRIW/QQMusicDecoder): reference for QQ `QRC` word-timing lyrics decryption and decompression.
- [LDDC](https://github.com/chenmozhijin/LDDC): reference for synced / word-timing lyrics parsing, tolerance, and edge cases.
- [AMLL TTML DB](https://github.com/Steve-xmh/amll-ttml-db): community TTML word-synced lyrics database.
- [AndroidLiquidGlass](https://github.com/Kyant0/AndroidLiquidGlass): Android Backdrop glass rendering reference; see [docs/BACKDROP-NOTICE.md](https://github.com/shanbei2033/PrismFlow/blob/android/docs/BACKDROP-NOTICE.md).

## License

[GPL-3.0](LICENSE) — see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for third-party dependency attributions. This software license does not grant rights to third-party audio streams, artwork, lyrics, or online APIs.
