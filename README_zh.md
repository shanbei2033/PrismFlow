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

[English README](./README.md)

> 当前为独立 **iOS** 分支（`ios`）。Android 端请见 [`android`](https://github.com/shanbei2033/PrismFlow/tree/android)，双端统一仓库请见 [`main`](https://github.com/shanbei2033/PrismFlow/tree/main)。

> 让音乐，自在流淌。

**PrismFlow** 是 [PrismWave](https://github.com/shanbei2033/PrismWave) 的官方移动版，采用 **Android（Kotlin + Jetpack Compose + Media3）** 与 **iOS（Swift + SwiftUI + AVFoundation + iOS 26 Liquid Glass）** 原生双端实现。
与桌面端共享在线歌单与电台生态（[prismwave-hits](https://github.com/shanbei2033/prismwave-hits)），并针对中国大陆网络与弱网环境进行了专项调优。

## v0.2.0-beta.12 更新

仓库采用三分支协作结构：统一集成在 [`main`](https://github.com/shanbei2033/PrismFlow/tree/main)，Android 独立代码库位于 [`android`](https://github.com/shanbei2033/PrismFlow/tree/android)，iOS 独立代码库位于 [`ios`](https://github.com/shanbei2033/PrismFlow/tree/ios)。

- **feat（品牌图标全面焕新）**：全新重绘 `Pf` 品牌图标（纯白 `#FFFFFF` 底板 + 纯黑 `#050505` 字形），与桌面端 **PrismWave（`Pw`）** 严格同光学网格、同字高、同基线、同字重及 `f`-`w` x-height 对齐；iOS（Build 28）更新无 Alpha 通道纯 RGB `1024×1024` Light / Dark / Tinted 三变体 `AppIcon`；Android（v19）接入 Adaptive Icon（`#FFFFFF` 纯白背景 + 66% 安全圆前景层）、Android 13+ Material You `<monochrome>` 单色主题图标层与全套 5 密度（`mdpi`–`xxxhdpi`）方形/圆形传统兜底图标，并同步刷新中英双语 README 头图与矢量源标。
- **feat（Android 在线提速与交互升级）**：Android 在线点歌与 HITS 电台大幅提速——QQ 音乐直连检索升级为 `smartbox` + `shc6` 并发竞速，直连通道新增 Top-2 候选推测并发竞速（保留 30 秒 VIP 试听拦截），`DefaultLoadControl` 收紧至 900ms 快速起播，HITS 电台支持零阻塞即时冷启动与延迟 2 槽位后台预热；顶部悬浮通知条升级为约 1.8 秒自动渐隐收起（支持平滑滑入/淡出、减弱动态效果适配及手动 `×` 关闭）。
- **fix**：新增 GDStudio `HTTP 521` / `5xx` 源站宕机熔断器（`30s→60s→120s` 指数退避，跨播放、电台、搜索与封面兜底 0ms 跳过，同步 0ms 跳过已熔断的纯 GDStudio 音源组）并修复 `SourcePriority` 冷却过期排序复位问题；Android `Glyph.Refresh` 替换为贴合 iOS SF Symbols `arrow.clockwise` 比例的顺时针圆弧刷新图标；移除 `PrismOrganicAmbientArt` 可变 `Bitmap.setPixels` 双缓冲复写与手动 `Bitmap.recycle()`，改为每帧不可变 `ImageBitmap` 原子切换与不透明基底色，彻底消除 Android 全屏播放页（FullPlay）开场瞬时紫黑棋盘格 GPU 闪屏。

### v0.2.0-beta.11 更新回顾

- **feat**：Android 新增零外部依赖纯 Kotlin 位精确 **ALAC（Apple Lossless）软件解码器与 Media3 `AlacAudioRenderer`**（完整支持 16/20/24/32-bit 单/立体声/多声道 `.m4a` 无损音频并直连 10 段均衡器），`PrismEqualizerAudioProcessor` 扩展支持全部 8 种线性 PCM 格式；Android 搜索页新增 450ms 自动防抖在线搜索、`全部 / 本地曲库 / 在线歌曲` 胶囊、`搜在线` 按钮、「曲库」一键跳转在线搜索，以及网易云 / QQ（`smartbox` + `shc6`）/ 酷我 / 受熔断保护 GDStudio 大陆优先流式并发搜索。
- **fix**：彻底修复 Android 播放 `.m4a` 进度条在走但完全无声的问题（补齐 ALAC 软解、开启 `DefaultRenderersFactory.setEnableDecoderFallback(true)` 与 CBR 寻址、增加无可用音轨检测提示）；修复中文拼音输入法点击搜索失焦清空在线搜索状态导致只能搜本地的问题，并修复流式搜索并发乱序丢曲竞态。

### v0.2.0-beta.10 更新回顾

- **feat**：iOS 新增 120Hz ProMotion Hero-Cover 进出全屏动效（`CADisplayLink` 帧调度、单标量进度与解析阴影淡变）、关闭液态玻璃时的半透明磨砂媒体覆盖按钮与磨砂白 Top 100 播放按钮，以及接入 `prismwave-hits` 的 24/7 云端优先 HITS 电台（50% 精选经典 / 50% 每日实时热歌）；Android 新增大陆弱网加速链路，覆盖首页与趋势的 jsDelivr CDN 镜像竞速、网易云 / QQ / 酷我 / LX 并发播放竞速，以及解锁网易云 / QQ / iTunes 高清封面救援。
- **fix**：双端关闭 HITS 电台播放失败自动跳歌，保留当前失败节目位并支持手动重试；Android 为 GDStudio 加入全局并发上限与 HTTP 429 熔断保护，并修复搜索页本地结果折叠与 120Hz 滑动重叠问题。

### 早期版本回顾（v0.2.0-beta.1 – beta.9）

- 双端 Liquid Glass 液态玻璃界面（iOS 26 原生 `.glassEffect` 与 Android Backdrop GPU 玻璃）、悬浮底部播放栏与全屏流体封面背景。
- 全局 10 段参数均衡器，支持与桌面版 PrismWave 互通 `PW-EQ1:` 预设分享码。
- 双语逐字 TTML / YRC / QRC 歌词、外语中文译文回填与按音源独立开关。
- 网易云音乐 VIP 登录（扫码与 Cookie 导入）、落雪音乐（LX Music）自定义 `.js`/`.json` 音源、iOS 可选 Apple Music 联动、真磁盘音频缓存与下一首预加载，以及多语言界面（简体中文 / 繁體中文 / English）。

## 功能

- 本地音乐库扫描与文件/目录导入：增量指纹扫描、内嵌与侧边封面/歌词解析（MP3 ID3v2、M4A/ALAC、FLAC、OGG、WAV），以及在线曲目持久化加入曲库
- 在线首页接入 [prismwave-hits](https://github.com/shanbei2033/prismwave-hits)（TOP 100 今日趋势、推荐、每日专辑、流派与频道），支持 jsDelivr CDN 镜像竞速与本地/在线统一搜索
- 中国大陆多源播放与资料补齐：网易云、QQ、酷我、酷狗、咪咕、GDStudio 与沙盒运行落雪音乐 `.js`/`.json` 音源，支持 30 秒 VIP 试听拦截、网易云 VIP 登录与高清封面救援
- 24/7 云端优先 HITS 电台与 4 频道精选 FM（`prism-radio-v1`），与桌面版 PrismWave 同步节目单，支持下一档预热、真实播出进度与手动重试
- 120Hz ProMotion / 高刷 Liquid Glass 界面：悬浮播放栏、Hero-Cover 全屏转场、封面取色有机流体背景，以及通透队列与歌词叠加层
- 双语逐字歌词舞台：本地/内嵌歌词优先，在线聚合 AMLL TTML、LunaBeat、Zennmn、网易云 YRC、QQ、酷狗与 LRCLIB，支持逐源开关、中文译文回填、字号与时间偏移微调
- 全局 10 段参数均衡器（`31 Hz`–`16 kHz`）：内置 6 组预设、自定义预设管理，以及与桌面版 PrismWave 互通的 `PW-EQ1:` 分享码
- 真磁盘在线音频缓存与下一首后台预缓存，再次播放与离线回放瞬时起播
- iOS 可选 Apple Music 双模式联动（iTunes/Apple Music 资料补齐兜底与 `MPMusicPlayerController` 系统播控联动，无需付费开发者账号）
- 多语言界面（简体中文 / 繁體中文 / English）与系统浅色/深色主题自适应

## 技术栈

- **Android**：Kotlin、Jetpack Compose + Material 3、AndroidX Media3（ExoPlayer / MediaSession / `SimpleCache`）、Coil、Kyant0 Backdrop（`io.github.kyant0:backdrop:1.0.6`）、QuickJS（`quickjs-kt`），要求 Android 10+（API 29+，compileSdk 36）
- **iOS**：Swift 5.9、SwiftUI（`@Observable`、iOS 26 原生 `.glassEffect` Liquid Glass）、AVFoundation（`AVPlayer` / `MTAudioProcessingTap` / CoreAudio 兜底）、`JavaScriptCore`、`MediaPlayer`、XcodeGen，要求 iOS 17+
- **共享目录与电台**：[prismwave-hits](https://github.com/shanbei2033/prismwave-hits) 每日数据与 jsDelivr CDN 镜像、`shared/radio/radio-catalog-v1.json`（`prism-radio-v1`），以及与 [PrismWave](https://github.com/shanbei2033/PrismWave) 共享的 `PW-EQ1:` 均衡器预设格式

## 分支与项目结构

| 分支 | 说明 |
| :--- | :--- |
| [`main`](https://github.com/shanbei2033/PrismFlow/tree/main) | 统一集成分支，包含 Android 与 iOS 双端代码、共享电台目录、文档与 CI 工作流 |
| [`android`](https://github.com/shanbei2033/PrismFlow/tree/android) | 独立 Android 代码库（`app/`、Gradle 构建脚本、`shared/radio/` 与 Android CI） |
| [`ios`](https://github.com/shanbei2033/PrismFlow/tree/ios) | 独立 iOS 代码库（`ios/`、`shared/radio/` 与 iOS CI） |

```text
PrismFlow/
  app/                   Android 工程（Kotlin、Jetpack Compose、Media3、10 段 EQ、单元测试）
  ios/                   iOS 工程（Swift、SwiftUI、AVFoundation、XcodeGen project.yml、XCTest）
  shared/radio/          跨端 prism-radio-v1 电台目录与规范（与 PrismWave 共享）
  .github/workflows/     GitHub Actions 自动构建（Android .apk 与 iOS .ipa）
  assets/                品牌图标与矢量 Logo 素材
  docs/                  歌词与音源研究报告、桌面端同步指南与第三方声明
  tools/                 测试音频素材脚本
```

## 构建与测试

### Android

环境要求：JDK 21（目标字节码 JVM 17）、Gradle 8.13、Android SDK Platform 36、Build Tools 36.0.0。

```powershell
git checkout android
gradle :app:testDebugUnitTest :app:assembleDebug
```

### iOS

环境要求：macOS、Xcode 16 / 26（使用 iOS 26 SDK 编译时自动启用原生 `.glassEffect` Liquid Glass）与 [XcodeGen](https://github.com/yonaskolb/XcodeGen)。

```sh
git checkout ios
cd ios
xcodegen generate

# 运行 iOS 模拟器单元测试
xcodebuild test \
  -project PrismFlow.xcodeproj \
  -scheme PrismFlow \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  CODE_SIGNING_ALLOWED=NO

# 构建未签名 Release 真机应用
xcodebuild build \
  -project PrismFlow.xcodeproj \
  -scheme PrismFlow \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=""
```

仓库通过 [`.github/workflows/android-build.yml`](https://github.com/shanbei2033/PrismFlow/blob/android/.github/workflows/android-build.yml) 与 [`.github/workflows/ios-build.yml`](.github/workflows/ios-build.yml) 在 GitHub Actions 中自动执行测试与打包。

## 最新测试版 v0.2.0-beta.12（Beta）

下载请前往 [v0.2.0-beta.12 Release 页面](https://github.com/shanbei2033/PrismFlow/releases/tag/v0.2.0-beta.12)：

- **Android（`.apk`）**：直接下载 `.apk` 安装，要求 Android 10（API 29）及以上。
- **iOS（`.ipa`）**：未签名 Release `.ipa`，要求 iOS 17.0 及以上（iOS 26 自动启用原生 Liquid Glass），可通过 **SideStore**、**Sideloadly**、**AltStore**、**TrollStore** 或个人证书签名安装。

完整改动请查看[版本说明](docs/releases/v0.2.0-beta.12.md)。

## 音频说明

- **Android**：播放后端基于 **AndroidX Media3**（ExoPlayer + MediaSession + `SimpleCache` 磁盘缓存），内置 `BaseAudioProcessor` 实时 10 段双二阶峰值均衡器（`31 Hz`–`16 kHz`，`-12 ~ +12 dB`）与防削波余量补偿（`-maxGain dB`）。
- **iOS**：播放后端基于 **AVFoundation**（`AVPlayer`），通过 `MTAudioProcessingTap` 实现实时 10 段双二阶 EQ DSP，支持 `AVURLAssetOverrideMIMETypeKey` FLAC 精准寻址、流式磁盘缓存（`AudioCacheManager`），并在本地封装异常或扩展名错配时自动回落至 **CoreAudio**（`AVAudioPlayer`）。
- **桌面端互通**：双端内置与桌面版 [PrismWave](https://github.com/shanbei2033/PrismWave) 一致的 6 组预设，并通过 `PW-EQ1:` 分享码互相导入导出自定义预设。启用 iOS 系统 Apple Music 联动（`MPMusicPlayerController`）时，音频由系统 Music 守护进程播放，不经过本地 EQ 与磁盘缓存。

## 鸣谢

- [PrismWave](https://github.com/shanbei2033/PrismWave)：桌面端主项目、核心架构与 `PW-EQ1:` 均衡器预设规范；详见 [PrismWave 桌面端同步指南](docs/PRISMWAVE-DESKTOP-SYNC-GUIDE.md)。
- [GlowMusic](https://github.com/yulongc659-del/GlowMusic)：多源 TTML / 逐字歌词与音源研究参考；详见 [GlowMusic 音源与歌词源技术分析报告](docs/GLOWMUSIC-SOURCE-LYRICS-REPORT.md)。
- [QQMusicDecoder](https://github.com/WXRIW/QQMusicDecoder)：QQ `QRC` 逐字歌词解密与解压流程参考。
- [LDDC](https://github.com/chenmozhijin/LDDC)：逐字 / 同步歌词格式解析、容错与边界处理参考。
- [AMLL TTML DB](https://github.com/Steve-xmh/amll-ttml-db)：社区 TTML 逐字歌词数据库。
- [AndroidLiquidGlass](https://github.com/Kyant0/AndroidLiquidGlass)：Android 端 Backdrop 液态玻璃渲染参考；详见 [docs/BACKDROP-NOTICE.md](https://github.com/shanbei2033/PrismFlow/blob/android/docs/BACKDROP-NOTICE.md)。

## 许可证

采用 [GPL-3.0](LICENSE) 开源许可，第三方依赖与版权声明见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。本软件许可本身不授予任何第三方音频流、封面、歌词或在线接口的使用权。
