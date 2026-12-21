# PrismFlow 当前交接｜2026-12-21（`v0.2.0-beta.3`：双端 120Hz ProMotion 丝滑重构 + 0 KB 音频缓存根治 + 大陆电台预热与 UI + GlowMusic 多源逐字歌词接入与分析报告）

> 本节是当前唯一有效交接摘要。其后保留 `v0.2.0-beta.2`、`v0.2.0-beta.1`、v18 与 v10 历史资料作演进背景；与本节冲突时一律以本节为准。工作区保护：`F:\Project\PrismFlow` 仍留在历史分支 `work/v11-enrichment-artwork`，`C:\Users\Admin\orca\workspaces\PrismFlow\prismflow-sidecar-covers` 保持干净 v18 基线；本轮最新双端开发目录为独立 worktree `F:\Project\PrismFlow-ios`（分支 `feat/ios-and-android-fixes`）。

## 当前状态（`v0.2.0-beta.3` Pre-Release 准备就绪）

- **活跃开发目录与分支**：`F:\Project\PrismFlow-ios`，分支 `feat/ios-and-android-fixes`（基于 `origin/main` v18 `c9966dd` 演进）。
- **iOS 产物与云构建（Round 9 终版，Release `-O` WMO 全模块优化）**：
  - 提交：`71d7a5bab2c0e1d30a432773ffbdb884f29af219`（`ios/` + `docs/GLOWMUSIC-SOURCE-LYRICS-REPORT.md`）
  - GitHub Actions：`macos-26` · Xcode 26.6 · Swift 6.3.3 · iOS 26.5 SDK · [Run #50742235869](https://github.com/shanbei2033/PrismFlow/actions/runs/50742235869)（**0 Swift 警告**，Debug 单测 + Release `-O` `-whole-module-optimization` / `ENABLE_TESTABILITY=NO`）
  - 单测基线：**102 / 102 XCTest 通过，0 失败**（覆盖 11 组测试套件，新增 `Round9AudioCacheAndPerfTests` 与 GlowMusic/TTML/QQ/Kugou/Radio/NetEase 回归测试）。
  - 单一纯净包：`PrismFlow-iOS.ipa`（`3,957,059` bytes，SHA-256：`ba236ba4d65f8ce0fd0b4fee7e47418b48ce74bc5d369585b1d04cf05c9c0d97`；不含灵动岛 Extension）。
- **Android 产物、单测与真模拟器验收（Round 9 终版）**：
  - 最新构建产物：`F:\Project\PrismFlow-ios\app\build\outputs\apk\localtest\app-localtest.apk`
  - 大小：`45,594,508` bytes｜SHA-256：`5bc736b2ff45f416016f772baa95308dbdc03f057de8ac3c616e98220484a318`
  - 宿主测试基线（Gradle 8.13 `--rerun-tasks` + 4 个 owner 属性）：**272 / 272 活跃测试通过（273 项总计，1 项缺外部大样本目录的可选跳过 `EmbeddedAudioTagsTest`），0 失败、0 错误、0 Kotlin 编译警告**。
  - **真模拟器验收（`Pixel_8_API_35`，Android 15 `zh-Hans-CN`，同签名 `adb install -r` 保留用户数据）**：
    - 冷启动 `2920ms`，全程 `logcat` **0 闪退 / 0 ANR / 0 `PatternSyntaxException` / 0 异常**。
    - 实测通过：设置页 `EQ` → `10段EQ` 与独立「歌词来源与显示」页（9/9 Tier-1 来源开关与实时字号预览）；在线音频缓存清除 `43.5 MB → 0 KB` 后播放趋势曲目**免重启实时升至 `4.0 MB`**、切入 HITS 电台预缓存后**实时升至 `17.5 MB`**；GlowMusic 多源双语逐字歌词与中文译文回填（`All I Want for Christmas Is You` 逐字扫光 + 中文译文）；大陆优先 HITS 电台实播（`Fly - Ljazz`、`0:40 / 2:22` 真实时间进度、自动隐藏随机/循环模式按钮、进度条锁定不抢翻页）；艺人/曲库/歌单顺滑滚动与网易云 `type=3` 实时扫码。

## Round 9（`v0.2.0-beta.3`）核心修复与交付清单（三阶段先大纲 → 专家评审 → 实现）

1. **双端 120Hz ProMotion 丝滑滚动与 FullPlay 进出零卡顿重构**
   - **iOS**：`project.yml` 将 `ENABLE_TESTABILITY=YES` 收窄至 Debug，Release 正式启用 `-O` + `wholemodule`；引入 `@MainActor @Observable PrismUIState` + 非订阅 `@Environment(\.prismApp)`，彻底终结 5 个常驻标签共听 43 个 `@Published` 引发的跨页重绘风暴；`ArtistsView` 移除 `.onTapGesture` 改为 `Button(.plain)` 并解耦头像更新（250ms 批量就地更新，不再每格重建全库 `albumGroups`）；`LibraryView` 迁移至原生 `List` + `.borderless` 按钮并移除行内 8 项 `.contextMenu`；`MetadataOverridesStore` / `CollectionsStore` 改为后台串行聚合落盘，`LocalCatalogRepository` 补齐 `ArtworkCache`/`RemoteCovers` 零系统调用快路径，`PlaybackEngine.availableOutputs` 改为后台缓存；`FullPlayPullModel` 实现下拉零 `FullPlayView.body` 重绘，确定性 `FullPlayLayoutMetrics` 首帧 0ms 启动 GPU 缩放飞行（`0.00pt` 精确落位），`PrismGlassContainer(spacing: 0)` 合并 Dock+TabBar 为单次玻璃采样且零融合，`WordLyricView` 解除 60Hz 锁帧。
   - **Android**：拆分 `@Immutable PrismPlaybackClock`（通过 `SideEffect` 更新，消除每 400ms/1s 全局页面重组）；`PrismArtistGrid` 移除每帧 `onGloballyPositioned` 写入 `MutableState`；`PrismFullPlay` 打开期间延迟挂载邻页 + 零重组顶栏 `Canvas` 指示点；列表全量补齐 `contentType`。
2. **双端在线音频缓存 `0 KB` 根治 + 下一首/电台无缝预缓存**
   - **iOS (`AudioCacheManager.swift` / `PlaybackEngine.swift`)**：引入不可变逻辑键 `(track.id, cacheQualityTag)`（含 VIP 后缀），在 `isVirtualOnlineURI` 之前先查本地缓存实现 0ms 秒播/离线回放；通过 Swift 6 `actor AudioPrecacheCoordinator` 流式写盘（严格 HTTP 200、`actualSize >= expectedContentLength`、音频魔数校验、`< 520 KB` / `< 8_500 B/s` 30s VIP 试听拦截、重定向 SSRF 守卫、`urlCache = nil`），O(1) `usageBytesPublisher` 实时刷新设置页占用；当前曲稳定 `1.5s` 后串行缓存本曲并后台静默预解析/预缓存下一首；为 NetEase FLAC 流启用 `AVURLAssetOverrideMIMETypeKey: "audio/flac"`；将本地 `.m4a` `AVAudioPlayer` 兜底及外部文件沙盒暂存全部移出主线程。
   - **Android (`NativeAudioCache.kt` / `PlaybackTrack.kt` / `MainActivity.kt`)**：为 `MediaItem` 与 `precache` 绑定统一不可变 `customCacheKey`，在 `CacheEvictor.onSpanAdded/onSpanRemoved` 实时发射 `usageBytes`，放行大陆 CDN `no-cache`/`max-age=0`（仍拦截 `no-store` 及非音频载荷），实现下一首与电台下一档自动安全预缓存。
3. **双端大陆优先 HITS 电台修复、下一档预热与 FullPlay UI 规范**
   - 统一 iOS `StationController`（移除空闲 1s 全局 ticker，拆离进度回调，缓存优先 0ms 切换）与 Android `StationController`，绕开海外 `api.audius.co` 直链超时，优先经大陆 `OnlinePlaybackResolver` 解析并自动后台预热 `position.next`；电台 FullPlay 进度条显示真实已播时间与总时长（不再显示 `—:—` / `直播`），自动隐藏随机/循环/单曲循环按钮并锁定拖动与歌词点跳。
4. **双端设置页规范调整**
   - `音效与均衡器` → **`EQ`**，`10 段均衡器` → **`10段EQ`**（设置页、EQ 页与 FullPlay 菜单三处同步）；**`歌词来源与显示`** 抽离为独立子页面（iOS `LyricsSettingsView` 接入全部 3 条导航栈，Android `PrismLyricsSettingsScreen` 完整接入返回栈）。
5. **GlowMusic 深度分析报告、Tier-1 公开歌词/音源接入与 README 贡献表**
   - 发布 [docs/GLOWMUSIC-SOURCE-LYRICS-REPORT.md](docs/GLOWMUSIC-SOURCE-LYRICS-REPORT.md)（完整覆盖 GlowMusic Apple Music 联动真相、网易云/QQ/酷狗音源、8 大歌词源及桌面端 `PrismWave.Core` 精确差距与 `QqQrcDecoder.cs` 缺陷定位）。
   - 双端严格按 Tier-1 公开免密钥策略接入 **LunaBeat TTML Hub**、**Zennmn `am-lyrics`**、**AMLL 静态 jsDelivr 镜像**、iTunes `hk→tw→us` `appleMusicId` 查询、双格式 TTML 翻译（`<itunes:translations>` + `x-translation`）、**QQ `shc6` 检索与公开 LRC**、**酷狗公开 LRC**、$O(L+T)$ 外语逐字中文译文回填（1.2s 宽限）、`180s` 节点熔断；同步修复 `1.txt` 中的 `netease-lyrics parse=invalid` 与 `gdstudio-lyrics rate_limit`（降级为兜底并拆分冷却）。
   - 已在 `README.md` 贡献与鸣谢表中正式致谢 **GlowMusic** 并挂载报告链接。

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
