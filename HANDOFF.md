# PrismFlow 当前交接｜2026-12-22（`v0.2.0-beta.9`：iOS FullPlay 真实封面缩小归位播放栏 + 6 大 120Hz 顿挫根治 + 底栏上移 + `prismwave-hits` 50/50 云端电台与三端云同步）

> 本节是当前唯一有效交接摘要。其后保留 `v0.2.0-beta.8`、`v0.2.0-beta.7`、`v0.2.0-beta.6`、`v0.2.0-beta.5`、`v0.2.0-beta.4`、`v0.2.0-beta.3`、`v0.2.0-beta.2`、`v0.2.0-beta.1`、v18 与 v10 历史资料作演进背景；与本节冲突时一律以本节为准。工作区保护：`F:\Project\PrismFlow` 仍留在历史分支 `work/v11-enrichment-artwork`，`C:\Users\Admin\orca\workspaces\PrismFlow\prismflow-sidecar-covers` 保持干净 v18 基线；本轮最新双端开发目录为独立 worktree `F:\Project\PrismFlow-ios`（分支 `feat/ios-and-android-fixes`），云端电台仓库位于 `F:\Project\prismwave-hits`（`shanbei2033/prismwave-hits` `main`）。

## 当前状态（`v0.2.0-beta.9` Pre-Release + `prismwave-hits` 云端 50/50 已全部上线）

- **活跃开发目录与分支**：`F:\Project\PrismFlow-ios`，分支 `feat/ios-and-android-fixes`（已发布 [v0.2.0-beta.9](https://github.com/shanbei2033/PrismFlow/releases/tag/v0.2.0-beta.9)）。
- **云端电台仓库（[shanbei2033/prismwave-hits](https://github.com/shanbei2033/prismwave-hits) `main`）**：
  - 提交 `8da8f7f` + `f785f46` + Actions 发布 `04bba88`（[`Build HITS Schedule` Run #50964517053](https://github.com/shanbei2033/prismwave-hits/actions/runs/50964517053)，22s 全绿，17/17 Python 单测全过）。
  - 彻底移除 Audius，保留首页趋势 `build_home.py` / `build_home.yml` / `home/**` 100% 未动；每日 `23:30 UTC` 自动将 `206` 首精选经典骨架（`data/radio_curated_seed.json`，50.0%）与 `206` 首每日 iTunes 多区 / Deezer / 网易云热歌（50.0%）融合发布至 `radio/radio-catalog-v1.json`（共 **412 首**，`duration_ms` 严格 `170_000..409_000ms` 对齐三端 `±12s` 解析容差，`0` Audius）以及兼容版 `latest.json` + `schedules/YYYY-MM-DD.json`（24/7 不断播，`off_air_windows: []`）。
  - 配套 Windows `.NET 10` 补丁见 [docs/PRISMWAVE-DESKTOP-SYNC-GUIDE.md](docs/PRISMWAVE-DESKTOP-SYNC-GUIDE.md) §9.8 与 [shared/radio/PRISM-RADIO-V1-SPEC.md](shared/radio/PRISM-RADIO-V1-SPEC.md) §7。
- **iOS 产物与云构建（Round 15 终版，首次推送一次全绿，Xcode 26.6 Release `-O` WMO 0 警告）**：
  - 提交：`9edd2eb2aae8e32edb1f4c3538cbc1dce7c3b392`（Build `26`）
  - GitHub Actions：`macos-26` · Xcode 26.6 (`17F113`) · Swift 6.3.3 · iOS 26.5 SDK · [Run #50965565015](https://github.com/shanbei2033/PrismFlow/actions/runs/50965565015)（**0 Swift 警告**，Debug + Release `-O` WMO 均 0 警告）
  - 单测基线：**153 / 153 XCTest 通过，0 失败**（覆盖 17 组套件：`FullPlayAndBackdropTests` 12/12、`LiquidGlassAndHomeTests` 7/7、`Round14RadioAndLyricTests` 9/9）。
  - 单一纯净包：`PrismFlow-iOS.ipa`（Build `26`，`4,799,687` bytes，SHA-256：`69e4f26be290d38c483f45e22f611aec6d270dbd30d1c2fe40126fed651201bb`，内含 `Payload/PrismFlow.app/radio-catalog-v1.json` 兜底母库）。
- **Android 产物与全量单测（Round 15 终版）**：
  - 最新构建产物：`PrismFlow-Android-v0.2.0-beta.9.apk`（`46,408,438` bytes，SHA-256：`59dc217a18705e4e751d7ed2869e4e33ca01f72a5388a167fcf07d94734769c2`，`apksigner verify` PASS 同签名可覆盖升级，内含 `assets/radio-catalog-v1.json`）。
  - 宿主测试基线（Gradle 8.13 `--rerun-tasks`）：**319 / 319 活跃用例通过（320 总计，0 失败、0 错误、1 项可选跳过 `EmbeddedAudioTagsTest`，0 Kotlin 编译警告**，`PrismRadioCatalogV1Test` 10/10 全过）。

## Round 15（`v0.2.0-beta.9`）核心修复与交付清单

1. **iOS FullPlay 真实 Apple Music 共享封面缩小并归位播放栏（`44×44 r=10 ↔ FullPlay 大封面 r=18`）**
   - `LiquidGlassDock` 改在 `.named("PrismRootSpace")` 精准上报 44×44 封面坐标，并以独立 `DockArtworkVisibilityModifier` 控制显隐（0 重绘）；`FullPlayHeroCoverMetrics` + `Animatable` `FullPlayHeroCoverOverlay`（`.zIndex(15)`）通过固定大框 + `scale` + `unscaledCornerRadius = visualR / scale` 实现零布局重算的 120Hz 精准缩放飞行与阴影平滑过渡（数学验证任意进度下歌名始终 ≥16pt 位于封面下方，且队列/歌词页下拉不误触封面）。
2. **彻底根治 iOS 进出与上下滑动 FullPlay 的 6 大 120Hz 顿挫源**
   - 合并为单一标量 `progress` + `liveProgress` + 统一 `transitionEpoch`，彻底删除引发 1 帧跳帧的 `foldTx`，松手使用 `.interpolatingSpring(mass: 1.0, stiffness: 320, damping: 32, initialVelocity:)` 真实继承手指下滑速度，支持中途打断与零跳变抓取；
   - 新增 `@MainActor` 单次 120Hz `CADisplayLink`（`PrismNextFrameScheduler`）确保 Frame 0 提交后再起飞，并用 `.transaction(value: visible) { $0.animation = nil }` 杜绝 `.glassEffect` 发黑；
   - `VerticalPullDownGestureView` 覆盖整个 Cover 页并在 `.began` 归零锚点（消除首帧 14pt 硬跳），轴锁对称 `1.15`；水平分页器门控于 `isSettledOpen`；
   - `AmbientFluidBackdrop` 启用 `.drawingGroup(opaque: true)` + `.interpolation(.medium)` 并在动效/横滑/关闭时暂停；固定圆角常量消除每帧重绘 squircle 蒙版；FullPlay 壳体保活离屏复用且关闭时卸载 5Hz 进度订阅；
   - 浅色模式状态栏改为打开落地后翻白 + 单次拖动锁存（上下反复滑 0 次 `preferredColorScheme` 全窗重绘），暗幕拆为独立兄弟层 `.zIndex(6)`，根部 5 Tab 树 0 重算。
3. **iOS 底部菜单栏与播放栏轻度上移避开系统导航条**
   - `PrismMetrics.chromeBottomMarginFaceID` 由 `17pt` 调至 `23pt`（+6pt，距 13pt Home Indicator 留出 10pt 安全间隙，依然比 34pt 系统安全区低 11pt 保持贴底美感）。
4. **`shanbei2033/prismwave-hits` 50/50 云端电台重构 + 三端「云端优先 + 本地兜底」同步**
   - iOS / Android 均按 `本地磁盘缓存 → 内置母库` 0ms 启动，后台竞速拉取 `cdn.jsdelivr.net → fastly.jsdelivr.net → raw.githubusercontent.com` 的 `radio/radio-catalog-v1.json`（6 小时 TTL、并发去重、严格 schema & 0-Audius 校验、原子落盘），且播放中热切换绝不打断当前正在播的歌曲（自然切歌后平滑切换新排单）；Windows 同步文档 §9.8 同步落盘。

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
