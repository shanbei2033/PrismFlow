# PrismFlow 当前交接｜2026-12-21（`v0.2.0-beta.4`：高清封面防降级 + 底栏锐利恢复 + 无闪进出 FullPlay + 三页无黑幕流光 + iOS Apple Music 双开关 + TTML 命中率大修 + PC 同步指南）

> 本节是当前唯一有效交接摘要。其后保留 `v0.2.0-beta.3`、`v0.2.0-beta.2`、`v0.2.0-beta.1`、v18 与 v10 历史资料作演进背景；与本节冲突时一律以本节为准。工作区保护：`F:\Project\PrismFlow` 仍留在历史分支 `work/v11-enrichment-artwork`，`C:\Users\Admin\orca\workspaces\PrismFlow\prismflow-sidecar-covers` 保持干净 v18 基线；本轮最新双端开发目录为独立 worktree `F:\Project\PrismFlow-ios`（分支 `feat/ios-and-android-fixes`）。

## 当前状态（`v0.2.0-beta.4` Pre-Release 准备就绪）

- **活跃开发目录与分支**：`F:\Project\PrismFlow-ios`，分支 `feat/ios-and-android-fixes`（基于 `origin/main` v18 `c9966dd` 演进）。
- **iOS 产物与云构建（Round 10 终版，Release `-O` WMO 全模块优化）**：
  - 提交：`30bc2a66f022161e1d2fc474c864c8338f7bd3aa`（`ios/` + `docs/PRISMWAVE-DESKTOP-SYNC-GUIDE.md`）
  - GitHub Actions：`macos-26` · Xcode 26.6 · Swift 6.3.3 · iOS 26.5 SDK · [Run #50752100553](https://github.com/shanbei2033/PrismFlow/actions/runs/50752100553)（**0 Swift 警告**，Debug 模拟器单测 + Release 真机 `-O` WMO 含 `LiveAppleMusicTransport` 均 0 警告）
  - 单测基线：**112 / 112 XCTest 通过，0 失败**（覆盖 12 组测试套件，新增 `Round10AppleMusicBridgeTests` 与高清封面/TTML 实网协议回归测试）。
  - 单一纯净包：`PrismFlow-iOS.ipa`（`4,209,705` bytes，SHA-256：`562a9fce85cde4b089eafd2b5e9df8608abef10ccc8dba77e51a2dc4796b9580`；已配 `NSAppleMusicUsageDescription`，零 `StoreKit`/`MusicKit` 付费证书依赖，SideStore 自签可用）。
- **Android 产物、单测与真模拟器验收（Round 10 终版）**：
  - 最新构建产物：`F:\Project\PrismFlow-ios\app\build\outputs\apk\localtest\app-localtest.apk`
  - 大小：`45,725,580` bytes｜SHA-256：`f84371b74327ba8801f67c33c615ccb91727cbd73cbba6975a9045d716927eb6`
  - 宿主测试基线（Gradle 8.13 `--rerun-tasks` + 4 个 owner 属性）：**286 / 286 活跃测试通过（287 项总计，1 项缺外部大样本目录的可选跳过 `EmbeddedAudioTagsTest`），0 失败、0 错误、0 Kotlin 编译警告**。
  - **真模拟器验收（`Pixel_8_API_35`，Android 15 `zh-Hans-CN`，同签名 `adb install -r` 保留用户数据）**：
    - 冷启动 `1462ms`，全程 `logcat` **0 闪退 / 0 ANR / 0 `PatternSyntaxException` / 0 `Transliterator` 崩溃**。
    - 实测通过：FullPlay 封面页 / 歌词页 / 100 首队列页三页统一鲜活流光背景（零黑幕压暗）+ 阴影双语逐字卡拉 OK；「为你推荐」与趋势封面磁盘实测自动从 `384x384` 升级至 **`1024x1024`（`223.3 KB`）** 高清原图零像素模糊；HITS 电台真实时间进度 `2:10 / 2:17`、隐藏模式按钮、自动无缝滚动切入预热下一档曲目；设置页 `9/9` 歌词来源与实时 `67.6 MB` 在线音频缓存。

## Round 10（`v0.2.0-beta.4`）核心修复与交付清单

1. **双端在线全屏封面高清防模糊（根治「为你推荐」缩略图覆写缓存）**
   - **iOS (`ArtworkCacheManager.swift` / `ArtworkImageView.swift` / `PrismAppState.swift`)**：全覆盖 9 大 CDN 高清 URL 升级（保留带签名参数的网易云 URL，绝不降级 `>=1200px` `mzstatic` 原图），`storeRemoteCover` 加锁校验磁盘现有像素绝不以低清缩略图覆盖高清图，`PrismArtworkLoader` 命中 `<600px` 缓存时仅入 `256` 内存桶防闪屏并后台静默升级 `1024px` 高清图（失败不锁死，离线优雅兜底）。
   - **Android (`PublicArtwork.kt` / `PrismRemoteArtwork.kt` / `PrismPlayerArt.kt`)**：统一单源 `upgradeHdArtworkUrl`、`RemoteCoverDiskCache` 增加 `minEdge` 与 `inJustDecodeBounds` 防降级及 `HARDWARE → ARGB_8888` 升级规则，真机实测 `384px` 行图自动升至 `1024px` 高清全屏封面。
2. **iOS 底部菜单按钮锐利回归修复 + 保持单次 120Hz 玻璃采样 (`PrismFloatingChromeBar`)**
   - 抽离双层 `PrismFloatingChromeBar`：Layer 0 背景层用 `PrismGlassContainer(spacing: 0)` 仅包两枚纯 `Color.clear` 几何胶囊（保持 1 次共享 GPU 采样）；Layer 1 前景层将 Dock 与 5 枚底部菜单按钮/图标/滑块 100% 置于 `GlassEffectContainer` 之外与之上，彻底消除按钮蒙雾变淡回归。
3. **iOS 进入/退出 FullPlay 前/下按钮零闪烁**
   - 移除底栏玻璃容器 `.opacity` 淡出（改为 FullPlay 不透明流光层平滑覆上，并修正 `hideArtwork: isHeroCoverFlying` 使下拉偷看 Dock 不留白洞）；合并 `controlsOpacity` 为单阶段弹簧，状态栏保护渐变平滑联动；`mediaOverlay` 改为纯光学圆盘零 `CABackdropLayer` 闪烁；`AirPlayRoutePickerView` 改为 `.opacity(0.02)` 透明点击覆盖层消除 380ms 替换闪动。
4. **双端 FullPlay 歌词页与播放队列页去黑幕（三页统一鲜活背景）**
   - 双端将 `lyricsScrimAlpha` 与 `queueScrimAlpha` 统一归零（`0.0`），队列/封面/歌词三页呈现完全一致的鲜活流光色彩；通过文字阴影与 `0.54` / `0.86` 对比度确保亮色封面下文字依旧清晰锐利（Android 单测锁死 `0.38f` 峰值亮度对比度）。
5. **iOS 原生 Apple Music 双模式开关（音源兜底 + 系统双向联动，Android 诚实说明免密钥边界）**
   - 纯 `MediaPlayer` 实现（`AppleMusicBridge.swift` + `AppleMusicModels.swift` + `Info.plist` `NSAppleMusicUsageDescription`，零 `StoreKit`/`MusicKit` 警告，SideStore 自签可用）：① 开启「Apple Music 音源补齐 / 在线兜底」后在大陆源均不可用时（排除 HITS 电台）通过 `systemMusicPlayer.setQueue(with: [storeId])` 播歌并支持队列自动连播；② 开启「系统 Apple Music 播控联动」后实时侦测系统音乐 App 播放，自动互斥暂停 `AVPlayer`/电台并同步进度、封面与逐字歌词（全 XPC 离主线程，冷启零打扰，后台自动停轮询）。
6. **双端 Apple Music / iTunes 高清目录与 TTML 逐字歌词命中率大修（根治 `558.txt` `no_match`）**
   - 实网修正全部 4 大 schema 与匹配漏洞：Zennmn `index.json` 根节点 `entries[]` + `alternateIds[]` + `titles[]`/`artists[]`、LunaBeat `manifest["index"]` 基于 `/api/v1/` 解析 + 嵌套 `sourceIds.appleMusicId[]`、`amll-dev/amll-ttml-db@main` 0ms 并发直连 `ncm-lyrics`/`qq-lyrics`/`am-lyrics`、多区并发 iTunes 检索（取前 6 `orderedIds` + CN `/lookup` 简中本地化 + 繁简归一 + 37-tag 版本守卫）与后台脱离调用取消的 7 天索引预热。
7. **PC 端 `PrismWave` 完整同步施工指南已交付**
   - 发布 [docs/PRISMWAVE-DESKTOP-SYNC-GUIDE.md](docs/PRISMWAVE-DESKTOP-SYNC-GUIDE.md)（23/23 `PrismWave.Core` / `WinUI` / `Avalonia` 真实 C# 路径核验通过，覆盖全部高清目录、TTML 补强、`QqQrcDecoder.cs` 非标 DES/S-Box 修复、音源、缓存、电台与 UI 对齐蓝图），并已挂载至 `README.md`。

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
