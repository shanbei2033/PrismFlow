# PrismFlow: source and dependency notices

## PrismWave

PrismFlow is the native mobile adaptation of [PrismWave](https://github.com/shanbei2033/PrismWave). This standalone `ios` branch preserves PrismWave product attribution and includes iOS adaptations of its UI behavior, public feed schema, shared radio catalog (`prism-radio-v1`), and source-derived application logic. The audited desktop reference is commit [d2f7b8335a518c38200051664cb74ed3d7fde0f4](https://github.com/shanbei2033/PrismWave/tree/d2f7b8335a518c38200051664cb74ed3d7fde0f4). See the corresponding [LICENSE](LICENSE) for the GNU General Public License, version 3.

## Frameworks and tooling used by the iOS project

- **Apple system frameworks**: Built purely on native Apple SDK frameworks (Swift, SwiftUI, AVFoundation, CoreAudio, JavaScriptCore, MediaPlayer, Security, CryptoKit). No third-party Swift packages, CocoaPods, FFmpeg decoders, or proprietary codec bundles are vendored or linked into the iOS application binary.
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): MIT License. Used as an external build-time tool to generate `ios/PrismFlow.xcodeproj` from `ios/project.yml`; not bundled in the application.

The iOS app may access public metadata or artwork. Project and tooling licenses do not confer rights to third-party songs, artwork, lyrics, or online playback; those remain subject to the original provider and rightsholder terms. This source package does not bundle user songs, media fixtures, account data, or signing credentials.

## Optional AMLL lyrics

The [community TTML database](https://github.com/amll-dev/amll-ttml-db) is accessed through its [documented public HTTP API](https://amll.dev/reference/http-api/native) for the current track after opt-in. Results are attributed to AMLL and the credited contributors, not to a music catalog used for an identifier. This archive contains no database content. [Integration details](docs/AMLL-LYRICS.md).

## Optional artwork

[TheAudioDB](https://www.theaudiodb.com/) v1 is used only for opt-in development testing, subject to [its terms](https://www.theaudiodb.com/docs_terms_of_use.php). The development endpoint must not be used for a store or public build. No third-party artwork is bundled or licensed by PrismFlow. Enabling this optional source is independent of the existing artist-name lookup and lyric preferences.

The six-region ambient palette is adapted from [PrismWave](https://github.com/shanbei2033/PrismWave/tree/13d6b52398da6bab9f1b895997cdb782bb2b124d).
