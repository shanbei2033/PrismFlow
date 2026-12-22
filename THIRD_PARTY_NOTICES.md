# PrismFlow: source and dependency notices

## PrismWave

PrismFlow is the native Android adaptation of [PrismWave](https://github.com/shanbei2033/PrismWave). It preserves PrismWave product attribution and includes Android adaptations of its UI behavior, public feed schema, and source-derived application logic. The audited desktop reference is commit [d2f7b8335a518c38200051664cb74ed3d7fde0f4](https://github.com/shanbei2033/PrismWave/tree/d2f7b8335a518c38200051664cb74ed3d7fde0f4). See the corresponding `LICENSE` for the GNU General Public License, version 3.

## Dependencies used by the Android project

- [AndroidX](https://github.com/androidx/androidx): Activity, Compose UI/Foundation/Animation, Material3, Lifecycle, DocumentFile and their AndroidX support dependencies, Apache License 2.0. [AndroidX Media3](https://github.com/androidx/media), including the ExoPlayer and MediaSession modules, is licensed under Apache 2.0. No separately built FFmpeg decoder or proprietary codec bundle is added by this project.
- [Kotlin](https://github.com/JetBrains/kotlin) and [kotlinx.coroutines](https://github.com/Kotlin/kotlinx.coroutines): Apache License 2.0.
- [Coil](https://github.com/coil-kt/coil), [OkHttp](https://github.com/square/okhttp) and [Okio](https://github.com/square/okio): Apache License 2.0. Dependencies are resolved by the Android/Gradle declarations, not vendored into this source tree.
- [Kyant0 Backdrop](https://github.com/Kyant0/AndroidLiquidGlass), Maven artifact `io.github.kyant0:backdrop:1.0.6`, Apache License 2.0. See [use and attribution](docs/BACKDROP-NOTICE.md) and [license text](docs/licenses/LICENSE-Backdrop-1.0.6.txt). The subject license text is also the full standard Apache 2.0 text referenced above.
- [quickjs-kt](https://github.com/dokar3/quickjs-kt), Maven artifact `io.github.dokar3:quickjs-kt:1.1.4` (with host test artifact `io.github.dokar3:quickjs-kt-jvm:1.1.4`), Apache License 2.0. Used on Android for sandboxed LX Music `.js` source execution as declared in `app/build.gradle.kts` (resolved via Gradle, not vendored into this source tree).
- [JUnit 4](https://junit.org/junit4/) and [JSON-java](https://github.com/stleary/JSON-java): host test dependencies only, not bundled in the application. Their exact coordinates are pinned in `app/build.gradle.kts`; refer to their upstream license notices.

The Android app may access public metadata or artwork. Project and dependency licenses do not confer rights to third-party songs, artwork, lyrics, or online playback; those remain subject to the original provider and rightsholder terms. This source package does not bundle user songs, media fixtures, account data, or signing credentials.

## Optional AMLL lyrics (private Debug)

The [community TTML database](https://github.com/amll-dev/amll-ttml-db) is accessed through its [documented public HTTP API](https://amll.dev/reference/http-api/native) for the current track after opt-in. Results are attributed to AMLL and the credited contributors, not to a music catalog used for an identifier. This archive contains no database content. [Integration details](docs/AMLL-LYRICS.md).

## Optional artwork (owner-only v10 testing)

[TheAudioDB](https://www.theaudiodb.com/) v1 is used only for opt-in development testing, subject to [its terms](https://www.theaudiodb.com/docs_terms_of_use.php). The development endpoint must not be used for a store or public build. No third-party artwork is bundled or licensed by PrismFlow. Enabling this optional source is independent of the existing artist-name lookup and lyric preferences.

The six-region palette is adapted from [PrismWave](https://github.com/shanbei2033/PrismWave/tree/13d6b52398da6bab9f1b895997cdb782bb2b124d) for Android.
