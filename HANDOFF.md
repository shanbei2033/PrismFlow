# PrismFlow 当前交接｜2026-12-22（`v0.2.0-beta.12`：`Pw × Pf` 双端品牌图标焕新 + Android 在线/电台秒播提速、GDStudio 521 熔断、通知自动收起、SF 刷新图标与 FullPlay 紫黑闪屏根治）

> 本节是当前唯一有效交接摘要。其后保留 `v0.2.0-beta.11` 至 `v0.2.0-beta.1`、v18 与 v10 历史资料作演进背景；与本节冲突时一律以本节为准。工作区保护：`F:\Project\PrismFlow` 仍留在历史分支 `work/v11-enrichment-artwork`，`C:\Users\Admin\orca\workspaces\PrismFlow\prismflow-sidecar-covers` 保持干净 v18 基线；最新双端统一代码库位于 `shanbei2033/PrismFlow` 主线 `main`（本地活跃 worktree `F:\Project\PrismFlow-ios`，同步分支 `feat/ios-and-android-fixes`），并维护独立 [`android`](https://github.com/shanbei2033/PrismFlow/tree/android) 与 [`ios`](https://github.com/shanbei2033/PrismFlow/tree/ios) 双端纯净分支；云端电台仓库位于 `F:\Project\prismwave-hits`（`shanbei2033/prismwave-hits` `main`）。

## 当前状态（`v0.2.0-beta.12 (Beta)` Latest Release 已上线）

- **Latest Release**：[PrismFlow v0.2.0-beta.12 (Beta)](https://github.com/shanbei2033/PrismFlow/releases/tag/v0.2.0-beta.12)（版本说明见 [docs/releases/v0.2.0-beta.12.md](docs/releases/v0.2.0-beta.12.md)）。
- **Android 产物、CI 与真机模拟实测（Round 18 终版，`versionCode = 19`）**：
  - 宿主全量测试（Gradle 8.13 clean `--no-daemon`）：**360 / 360 活跃用例通过（62 套件 / 361 总计，1 项可选跳过 `EmbeddedAudioTagsTest`，0 失败、0 错误、0 Kotlin 警告**）；`aapt2 dump badging` 确认 `versionCode='19'`、`versionName='0.2.0-beta.12'`、`application-icon='res/mipmap-anydpi-v26/ic_launcher.xml'`。
  - GitHub Actions 独立 `android` 分支 CI：[Run #51070315764](https://github.com/shanbei2033/PrismFlow/actions/runs/51070315764) 全绿（`ubuntu-latest`，`3m8s`，0 警告）。
  - 模拟器实机验收（`Pixel_8_API_35`，`adb install -r`）：
    - **SF Symbols `arrow.clockwise` 刷新图标**：首页「为你推荐」、设置「重新扫描」与电台顶栏全部切换为顺时针圆弧箭头，彻底消除旧折钩图标。
    - **顶部通知条自动收起**：点击「重新扫描」后顶部提示胶囊自动滑入并在 **~1.8s** 后自动淡出消失，同时保留右侧 `×` 手动关闭。
    - **FullPlay 零紫黑棋盘格 GPU 闪屏**：快速连续两次开关全屏播放页，有机流光背景平滑稳定，Logcat **0 回收位图/Skia 错误、0 紫黑棋盘格**。
    - **在线点歌 / HITS 电台提速与 GDStudio 521/5xx 熔断**：打开「华语金曲 FM」设备侧 **1.97s** 进入 `PLAYING(3)`（缓冲 `64.7s → 111.8s`），GDStudio 仅 1 次 `503`（`534ms`）即触发熔断、0 次重试风暴、0 崩溃。
  - 最新构建产物：`PrismFlow-Android-v0.2.0-beta.12.apk`（`46,728,631` bytes，SHA-256：`9d82bcbe663099690caeb526db642e5585017e4821ac395bc68375bea05dcc6e`）。
- **iOS 产物与云构建（Build `28`，全新 `Pw × Pf` 零 Alpha AppIcon）**：
  - GitHub Actions 独立 `ios` 分支 `macos-26` / Xcode 26.6：[Run #51070296428](https://github.com/shanbei2033/PrismFlow/actions/runs/51070296428) 全绿（`10m3s`）— **154 / 154 XCTest 通过，0 Swift 警告，0 `actool` 告警**，`ios-latest` 预发布已同步。
  - 图标合规审计：Light / Dark / Tinted 全部 3 张 `1024×1024` 经 Pillow + PNG IHDR 双重校验为纯 RGB（`color_type=2`，**零 Alpha 通道**），字形边界严格同帧 `(261, 304, 765, 705)`，`LaunchBackground` 浅色校准为 `#FFFFFF`。
  - 最新构建产物：`PrismFlow-iOS.ipa`（Build `28`，`4,818,433` bytes，SHA-256：`21326688c1ba41defa62649767238d1c28bddfd3dc498103a64d3d401e1f090f`）。

## Round 18（`v0.2.0-beta.12`）核心修复与交付清单

1. **双端 `Pw × Pf` 同网格品牌图标焕新（`PrismFlow-Icon-Handoff`）**
   - **iOS（Build 28）**：替换 `ios/PrismFlow/Resources/Assets.xcassets/AppIcon.appiconset/` 三变体（Light 直出 `pf-icon-ios-1024-opaque.png`，Dark `#111216/#FFFFFF` 与 Tinted `#121212/#F5F5F5` 线性墨色反演、均纯 RGB 无 Alpha），更新 `LaunchBackground.colorset` 浅色为 `#FFFFFF`，升级 `ios/project.yml` `CURRENT_PROJECT_VERSION: "28"`。
   - **Android（v19）**：新增 `values/ic_launcher_background.xml`（`#FFFFFF`）、`drawable-nodpi/ic_launcher_{foreground,monochrome}.png`（66% 安全区前景 + Android 13+ Material You 单色层）、`mipmap-anydpi-v26/ic_launcher{,_round}.xml` 与全套 5 密度（`mdpi`–`xxxhdpi`）方形/圆形旧版兜底图标；更新 `AndroidManifest.xml` 并清理 4 份旧 `prismwave_icon`/`prismflow_icon_foreground` 冗余文件；升级 `app/build.gradle.kts` 至 `versionCode = 19`、`versionName = "0.2.0-beta.12"`（保持 `applicationId` 不变）。
   - **仓库视觉与文档**：同步根 `assets/pf-icon-rounded-1024.png`、`assets/pf-mark.svg` 与 `assets/logo.svg`，升级中英双语 README 头图（`width="128"`）与家族口号，零泄漏 `assets/reference/*` 或内部交接文档；同步更新 `docs/PRISMWAVE-DESKTOP-SYNC-GUIDE.md`（修正 §9 严格实时电台槽位口径，并新增 §10 对照 `PrismWave 2.7.1` 实审的 4 项 Round 18 桌面端待同步优化）。
2. **Android 在线点歌与 HITS 电台全链路提速 + GDStudio `HTTP 521/5xx` 宕机熔断**
   - `GdStudioApi.kt`：新增 `502..504` 与 Cloudflare `520..526`（含 `521`）指数退避宕机熔断器（`30s→60s→120s`，`2xx` 自动清零，熔断期间跨播放/电台/搜索/封面 **0ms 短路**，并即时终止 `resolveUrl` 码率循环）。
   - `OnlinePlaybackResolver.kt` & `MusicSourcesRepository.kt` & `OnlineSourceModels.kt` & `PublicSearchRepository.kt`：QQ 音乐检索改为 `smartbox_new.fcg` + `shc6.y.qq.com` 并发竞速（移除死链 `c.y.qq.com/soso/...`）；新增 Top-2 直连推测竞速与非 VIP `150ms` 放行；0ms 跳过已熔断纯 GDStudio 音源组、压缩健康组错峰至 `80ms*i`（上限 `320ms`）、冷却 HTTP `401/403`（如失效 Meting）、收紧探活超时、修复 `SourcePriority.rank` 过期冷却被误推至 `-1.0` 首位的问题（改为 `2_500.0`），并隔离 4 线程后台封面 `QuietSearchPool`。
   - `PrismPlaybackService.kt` & `NativeAudioCache.kt` & `StationController.kt`：新增 `createPrismLoadControl()`（`bufferForPlaybackMs = 900ms` / `rebuffer = 1800ms`，严守 `enableFloatOutput = false` 保护 10 段 EQ）与 `5000ms` 连接超时；HITS 电台冷启 0ms 读缓存/内置目录后后台同步云端、`preview()` 轻预解析、`retry()` 补齐 `resetActiveSlot()`，并将 2 槽位后台预热严格延后至 `Player.STATE_READY` 避免首播抢带宽。
3. **Android UI 细节与 FullPlay GPU 紫黑棋盘格闪屏根治**
   - `PrismNativeApp.kt` & `PrismUiContract.kt`：顶部悬浮提示条新增 `PRISM_NOTICE_AUTO_DISMISS_MS = 1_800L`、`noticeId` 去重重置与 `AnimatedVisibility` 滑入/淡出，保留手动 `×`；重绘 `Glyph.Refresh` / `Glyph.RadioRefresh` 为 iOS SF Symbols `arrow.clockwise` 风格圆弧箭头。
   - `PrismOrganicAmbientArt.kt` & `PrismFullPlay.kt`：彻底移除可变 `Bitmap.setPixels` 双缓冲复写、`DisposableEffect` `Bitmap.recycle()` 与 `nativeCanvas.drawBitmap`，改为每帧不可变 Compose `ImageBitmap`（~29.9 KB）+ `prepareToDraw()` + 先行绘制不透明丝绒底色，同时加固 API 31–32 `LyricsPage` 合并 `graphicsLayer` 与 `TileMode.Clamp`。

## Round 17（`v0.2.0-beta.11`）历史摘要（已全部继承）

1. **Android 纯 Kotlin 位精确 ALAC `.m4a` 解码 + 8-PCM 均衡器 + 解码回退**
   - 新增零依赖 `AlacDecoder.kt` + `AlacAudioRenderer.kt`（支持 24/28/36/48B `ALACSpecificConfig`、`ID_SCE/CPE/LFE/DSE/FIL/END`、16/20/24/32-bit 压缩与未压缩帧、6/7/8 声道映射与 OOM/截断守卫），插入 `PrismPlaybackService` 首个音频渲染器位（保留 `enableFloatOutput = false` 绝不绕过 `PrismEqualizerAudioProcessor`），开启 `.setEnableDecoderFallback(true)` 与 CBR 寻址；`PrismEqualizerAudioProcessor` 扩展支持全部 8 种 Media3 线性 PCM；`NativePlayback.onTracksChanged` 补齐无可用音轨错误提示及状态清理。
2. **Android 在线搜索 IME 防清空 + 450ms 自动防抖 + 大陆流式并发**
   - 修复 `PrismSearchField` 失焦触发输入法提交回调误清 `submitted` 的 Bug（先回调 `onSearch` 再 `clearFocus()`，且仅在 `newQuery.trim() != submitted` 时清空）；补齐 450ms 自动防抖、`全部 / 本地曲库 / 在线歌曲` 范围胶囊、`搜在线` 按钮与「曲库」一键跳转全网搜索；`PublicSearchRepository` 升级 `searchStreaming`（网易云 + QQ `smartbox`/`shc6` + 酷我 + 熔断保护 GDStudio + 限时 2.2s Audius），锁内顺序发射防止并发丢曲。

## Round 16（`v0.2.0-beta.10`）历史摘要（已全部继承）

1. **iOS 液态玻璃关闭样式优化 + FullPlay 120Hz 退场顺滑度提升**
   - 方案 A：关闭液态玻璃时 FullPlay 返回/更多/上一首/下一首 `.mediaOverlay` 按钮改为通透白色光感底（`Color.white.opacity(0.14)` + 白色菲涅耳高光边，彻底消除纯黑底，同时保留 `reduceTransparency` 可读性与开启液态玻璃时的 iOS 26 原生 `.glassEffect`）；首页 Top 100 趋势卡片播放按钮统一为磨砂白圆形（`Color.white.opacity(0.92)` + 深炭黑三角 + 弹性按压），关闭液态玻璃不再发黑。
   - FullPlay 进出转场改为固定解析阴影 + 独立透明度渐变、可插值 `FullPlayVeilOpacityAnimatableModifier` 与更清脆的 ProMotion 弹簧参数，提升 120Hz 退场跟手度。
2. **Android 中国大陆弱网加速与在线封面救援全链路打通**
   - `PublicHomeRepository` 升级 4 节点中国大陆镜像竞速（`cdn.jsdelivr.net → fastly.jsdelivr.net → raw.githubusercontent.com → api.github.com`）；`GdStudioApi` 引入全局 `Semaphore(3)` 并发限流与 `15s→30s→45s` HTTP 429 熔断器（独立歌词冷却通道）；`OnlinePlaybackResolver` 并发竞速网易云 / QQ / 酷我直连 + LX + 受限 GDStudio，并封堵 `target.durationMs == 0L` 时 30s VIP 试听绕过漏洞。
   - `ArtworkSourcePolicy` 与 `TitleMetadataRepository` 解锁免 `PERSONAL_ARTWORK` 的网易云 / QQ / iTunes 首波高清封面（消除 `provider=netease failure=permission`），二波 Deezer/MusicBrainz 设短超时与 60s 熔断；`PrismArtwork` / `RemoteArtwork` 面向全部在线曲目与电台节目全面接通中国大陆高清封面救援（严守本地曲目文件名隐私）。
3. **Android 搜索本地折叠与 120Hz 重叠根治**
   - `SectionTitle` 拆分为两个无歧义重载，根治尾随 Lambda 错绑 `@Composable trailing` 导致折叠按钮消失并在组合期每帧翻转状态引发的条目重叠；补齐 `local.size >= 3` 自动折叠与 `distinctBy(PrismTrack::id)` 唯一键。
4. **双端 HITS 电台取消播放失败自动跳歌**
   - iOS 与 Android `StationController` 在当前节目无源或播放失败时均停止旧音频并停留在当前失败槽位，展示明确中文提示与手动「重试」按钮（重试与失败时强制失效解析器与磁盘缓存、严防切槽尾音与旧曲目异步错误串台），到点自然切换下一档并保留热切换不中断当前播放。
5. **仓库整理、独立双端分支与 PrismWave 同款双语 README**
   - 严格参照 `PrismWave` 重写英文 `README.md` 与中文 `README_zh.md`（明确 PrismFlow 为 PrismWave 官方移动版，保留 GlowMusic / QQMusicDecoder / LDDC / AMLL / AndroidLiquidGlass 致谢）；清理 7 份旧内部 QA 临时文档并修复死链、补齐 `quickjs-kt` 第三方声明；拆分并验证 `main` / `android` / `ios` 三分支与双端 GitHub Actions CI。

## Round 15（`v0.2.0-beta.9`）历史摘要（已全部继承）

- iOS CI Run `#50965565015`（153/153 XCTests，0 警告），Android 319/319 活跃测试；实现 iOS Apple Music 共享封面缩小归位播放栏（`44×44 r=10 ↔ FullPlay r=18`）、6 大 120Hz 顿挫根治（单标量 `progress` + `liveProgress` + `transitionEpoch` + `CADisplayLink` Frame 0 + 锚点归零下拉 + `AmbientFluidBackdrop` 静态光栅化 + 浅色状态栏单次锁存）、底栏上移 `+6pt` 与 `prismwave-hits` 50/50 云端电台三端同步。

## Round 14（`v0.2.0-beta.8`）历史摘要（已全部继承）

- iOS CI Run `#50838567776`（146/146 XCTests，0 警告），Android 314/315 测试 + `Pixel_8_API_35` 实机验收；完成三端通用 4 频道策展电台引擎（`PRISM-RADIO-V1`）、移除背景缩放解决底栏跳动、顶栏返回/更多按钮弹性回弹、双端首页顶栏羽化渐隐、在线歌词可编辑搜艺人及列表式语言选择。

## Round 13（`v0.2.0-beta.7`）历史摘要（已全部继承）

- iOS CI Run `#50811714146`（138/138 XCTests，0 警告），Android 309/310 测试；修复 iOS FullPlay 下拉时 `PrismStatusBarBackdrop` 随缩放遮挡顶栏与浅色模式状态栏白字隐形，并双端按方案 A 重做居中三封面 3D `Top 100 趋势` 卡片。

## Round 12（`v0.2.0-beta.6`）历史摘要（已全部继承）

- iOS CI Run `#50781340192`（137/137 XCTests，0 警告），Android 307/308 测试；完成 iOS FullPlay 原子级零闪烁重写与单树 120Hz 三页水平分页器根治切歌按钮变纯黑、双端 GlowMusic 风格浅色封面自适应丝绒亮度压缩（≥5.63:1）与 100% 纯白景深歌词、iOS 底部菜单 Apple Music `.glassEffect(.clear)` 折射玻璃水滴滑块、双端首页顶栏/搜索修复与为你推荐方案 B 刷新图标、以及双端设置页 简/繁/英 实时多语言切换。

## Round 11（`v0.2.0-beta.5`）历史摘要（已全部继承）

- iOS CI Run `#50762114501`（116/116 XCTests，0 警告），Android 298/298 测试；完成「为你推荐」整批轮换修复、国内并发高清封面救援终结趋势榜模糊封面、Apple Music 有机流光背景、平滑 `PlaybackOptionsSheet` 与浅色纯白歌词弹窗、在线歌曲持久化入库（`saved-online-tracks-v1.json`）与纯图标全部播放、Dock 方向切歌动效、电台后续节目单队列、方案 A 趋势卡片及 `docs/PRISMWAVE-DESKTOP-SYNC-GUIDE.md` §8。

## Round 10（`v0.2.0-beta.4`）历史摘要（已全部继承）

- iOS CI Run `#50752100553`（112/112 XCTests，0 警告），Android 286/286 测试；完成在线全屏封面防缩略图覆写、iOS `PrismFloatingChromeBar` 修复底栏按钮模糊回归、双端 FullPlay 歌词/队列去黑幕三页同色、iOS 原生 Apple Music 双开关（在线兜底 + 系统双向联动，纯 `MediaPlayer`）、实网大修 LunaBeat/Zennmn/`amll-dev`（含 `ncm-lyrics`/`qq-lyrics`）+ 多区 iTunes TTML 命中率，以及交付 `docs/PRISMWAVE-DESKTOP-SYNC-GUIDE.md`。

## Round 9（`v0.2.0-beta.3`）历史摘要（已全部继承）

- iOS CI Run `#50742235869`（102/102 XCTests，Release `-O` WMO 0 警告），Android 272/272 测试；完成双端 120Hz ProMotion 架构重构、0 KB 在线音频缓存根治与下一首/电台无缝预热、大陆优先 HITS 电台与真实播放时间/隐藏循环按钮、设置页 `EQ`/`10段EQ`/独立「歌词来源与显示」、GlowMusic 分析报告（`docs/GLOWMUSIC-SOURCE-LYRICS-REPORT.md`）与 `README.md` 致谢表。

## Round 8（`v0.2.0-beta.2`）历史摘要（已全部继承）

- iOS CI Run `#50729581076`（94/94 XCTests，0 警告），Android 253/253 测试；完成 iOS 26 液态玻璃底栏贴合、移除迷你 Dock 进度条、双端 FullPlay 背景提鲜、「为你推荐」虚拟 `online://` 完整播放队列、双端切歌封面零闪烁根治及 6 轨专家安全审计。

## `v0.2.0-beta.1` 双端基础能力基线（已完整保留）

1. **全新原生 iOS 液态玻璃版（`ios/`，69 个 App 文件 + 10 组测试）**
   - 完整对齐 Android 五标签（首页 / 艺人 / 曲库 / 歌单 / 更多）+ 悬浮 Liquid Glass Dock 与 Apple Music 风格可拖动玻璃滑块底栏（iOS 26 原生 `.glassEffect` + iOS 17/18 `.ultraThinMaterial` 回退，图标严格置于前景最上层无白雾遮挡）。
   - 5 个一级标签各自独立 `NavigationStack` 并常驻 `ZStack` 保活（回首页 0ms 不重刷封面、进出子页全原生 120Hz 推拉与安全边缘侧滑返回）；开启 `CADisableMinimumFrameDurationOnPhone = true` 120Hz ProMotion，高频进度条拆出独立 `PlaybackProgressState` 避免全局重绘。
   - 本地扫描与音频引擎：纯 Swift MP3/M4A/FLAC/OGG/WAV(RIFF+ID3v2) 标签提取 + `AVURLAsset` 封面兜底 + `Application Support/PrismFlow/Covers/` 真实扩展名持久化；文件头魔数嗅探自动修正错配 `.m4a` + CoreAudio `AVAudioPlayer` 自动兜底；`SandboxPathRebaser` 自动修复覆盖安装后的沙盒 UUID 轮换。
   - 已按要求彻底移除沉浸式灵动岛（删除 `ios/PrismFlowLiveActivity/`、`LiveActivityModels.swift`、`ImmersiveDynamicIslandPill.swift`、`PrismLiveActivityManager.swift` 及相关配置）。
2. **双端 10 段参数均衡器（完全兼容 Windows 桌面版 `PrismWave` `Equalizer.cs`）**
   - 频点 `[31, 63, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]` Hz，范围 `-12..+12 dB`，`-max(0, maxGain) dB` 防削波衰减（自动排除奈奎斯特旁路频段），6 组原厂预设（平直 / 低音增强 / 清晰人声 / 流行 / 摇滚 / 古典），自定义预设增删，以及 `PW-EQ1:{"Name":"...","Gains":[...]}` 分享码与桌面端互通。
   - **iOS DSP**：`Audio/EqualizerAudioProcessor.swift`（零锁/零堆分配无等待 `MTAudioProcessingTap` 10 段双二阶峰值级联，默认关闭时懒挂载保持硬件解码省电，支持 NaN 过滤与 seek 延迟线清零）。
   - **Android DSP**：`playback/PrismEqualizerAudioProcessor.kt`（Media3 `BaseAudioProcessor`，支持 `PCM_16BIT` / `PCM_FLOAT`，在 `PrismPlaybackService.kt` 自定义 `DefaultRenderersFactory.buildAudioSink` 接入）。
3. **双端网易云音乐 VIP 扫码/Cookie 登录 + 大陆秒播音源体系**
   - 对齐桌面版 `OnlineAccountService.cs` 修复二维码接口：`POST https://interface.music.163.com/api/login/qrcode/unikey` 与 `client/login` 必须传表单 **`type=3`**（非 `type=1`），并在 `803` 成功时同时合并 JSON `cookie` 与全部 `Set-Cookie` 响应头，已实网验证 HTTP 200 + `801 等待扫码`；Android 内置纯 Kotlin ISO/IEC 18004 二维码编码器，iOS 使用 `CIQRCodeGenerator` + Keychain 安全存储。
   - 绑定网易云 VIP 后享有 **600ms 最高优先级直连会员无损/高品流**与搜索置顶；未登录/无权限时严格拦截 30 秒 VIP 试听（`freeTrialInfo`、返回时长 ≤45s、以及 `< 520 KB` 探活下限），并走桌面同款 **300ms 投机跨平台并发竞速**（网易云 / 酷我 / 咪咕 / 酷狗 / QQ 原厂直连 + GDStudio + 8 组大陆预设 + 落雪 LX Music `.js`/`.json` 沙盒音源 + 独立「在线音源管理」页面 + 多首知名曲目一键测速）。
4. **双端动效、视觉与缓存打磨**
   - **FullPlay 方向性切歌动效 + 消除打开卡顿**：上下曲方向感知封面平滑滑入缩放 + 歌名/艺人错峰微滑 + 背景流光平滑变色，预热前后曲封面；移除底部转圈防止重排跳动；iOS 打开 FullPlay 延迟挂载隐藏的 `TabView`/队列/歌词与 `AVRoutePickerView` 并使用 `.global` 0.00pt 精确封面缩放飞行。
   - **深浅主题平滑切换**：iOS 窗口级 `transitionCrossDissolve`（绑定有效外观变更），Android 360ms `animateColorAsState` 全语义色板与玻璃层插值。
   - **首页/曲库/搜索细节**：新 `Pf` 双端图标已全部替换；`PrismFlow` 下方改为「首页」；搜索页「本地歌曲」支持一键/自动折叠；艺人头像与首页趋势封面双端实现冷启首帧同步命中本地磁盘缓存零闪烁；在线收藏与歌单持久化完整曲目快照；全自动封面与歌词修复合作主艺人归并（如 `Avicii, Audra Mae` ↔ `Avicii`）、翻唱过滤与多发行版消歧。

## 硬性防踩坑约束（给后续 AI / 开发者）

1. **Android ICU4C 正则与 AOSP `org.json`**：
   - 字符类外禁止裸 `{` / `}` / `]`，禁止 `\p{IsHan}`（用显式 Unicode 码点区间），改动任何 `Regex(...)` 必须在 Android 真机或模拟器冷启验证。
   - 禁止直接对可选 JSON 字段裸调 `JSONObject.optString(key)`（AOSP 对 `null` 返回字面量 `"null"`），统一用 `optNonNullString()`。
2. **iOS `MTAudioProcessingTap` 与实时音频线程**：
   - 现代 Swift SDK 中 `MTAudioProcessingTapCreate` 的 `tapOut` 为 ARC 托管 `UnsafeMutablePointer<MTAudioProcessingTap?>`（**绝不能**传 `Unmanaged<MTAudioProcessingTap>?`）。
   - `eqTapProcessCallback` 处于 CoreAudio 实时渲染线程，禁止堆分配、ARC 桥接和阻塞锁。
3. **网易云二维码接口协议**：`unikey` 与 `client/login` 必须使用 `POST application/x-www-form-urlencoded` 且 **`type=3`**；`803` 必须同时解析 JSON `cookie` 字段和全部 `Set-Cookie` 头（注意 `Expires=Wed, ...` 内含逗号）。
4. **iOS 覆盖安装沙盒路径**：侧载工具覆盖安装会轮换 `Application/<UUID>`，任何持久化的本地 `file://` 路径必须经 `SandboxPathRebaser` 重映射。
5. **双端构建提示**：
   - Android（在 `F:\Project\PrismFlow-ios`）：`& 'D:\Android\tools\gradle-8.13\bin\gradle.bat' :app:testDebugUnitTest :app:assembleLocaltest -PprismflowOwnerWordLyricsDefaults=true -PprismflowPersonalArtwork=true -PprismflowPersonalNetEaseLyrics=true -PprismflowPersonalLyrics=true`
   - iOS：推送至 GitHub 触发 `.github/workflows/ios-build.yml`（`macos-26` / Xcode 26.6 + `xcodegen` + `xcodebuild test` + 未签名 `.ipa`）。

---

# 历史资料：PrismFlow v18｜交接摘要（2026-12-20）

> 以下为 v18 及 v10 阶段的历史交接记录，仅作演进背景参考。

- **v18 提交**：`c9966dd`，`versionCode = 18`（`0.1.0-prismflow-internal.18`），219 项单测通过，APK SHA-256 `60C53E74A74595CD95D0D61709CA00059F252306522493CE8147A715977CE2C1`。
- **v18 核心演进**：Apple iTunes 公开源与两波并发补齐、多源共识消歧、5 路并发曲库扫描与 WAV ID3v2 解析、QQ 音乐艺人头像接入与同名主艺人权重消歧、Full Play 未唱歌词景深模糊与滑动连续压暗层。
- **v10 原始基线**：`18085d6`，`app` 子树 `e57a4e79cd11e9a9bd3ced19e07b127326782175`，历史验收标准见 [docs/V10-ACCEPTANCE.md](docs/V10-ACCEPTANCE.md)。
