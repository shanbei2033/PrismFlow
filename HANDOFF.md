# PrismFlow 当前交接｜2026-12-21（`v0.2.0-beta.5`：方案 A 趋势卡片 + Apple Music 有机流光 + 趋势高清救援 + 换一批整批轮换 + 在线入库 + 电台后续队列 + 全屏液态玻璃与清爽弹窗）

> 本节是当前唯一有效交接摘要。其后保留 `v0.2.0-beta.4`、`v0.2.0-beta.3`、`v0.2.0-beta.2`、`v0.2.0-beta.1`、v18 与 v10 历史资料作演进背景；与本节冲突时一律以本节为准。工作区保护：`F:\Project\PrismFlow` 仍留在历史分支 `work/v11-enrichment-artwork`，`C:\Users\Admin\orca\workspaces\PrismFlow\prismflow-sidecar-covers` 保持干净 v18 基线；本轮最新双端开发目录为独立 worktree `F:\Project\PrismFlow-ios`（分支 `feat/ios-and-android-fixes`）。

## 当前状态（`v0.2.0-beta.5` Pre-Release 准备就绪）

- **活跃开发目录与分支**：`F:\Project\PrismFlow-ios`，分支 `feat/ios-and-android-fixes`（基于 `origin/main` v18 `c9966dd` 演进）。
- **iOS 产物与云构建（Round 11 终版，首次推送即一次全绿，Release `-O` WMO 全模块优化）**：
  - 提交：`8c15da75a64ea1fe60a8e0928055b9b87a455b22`（`ios/` + `docs/PRISMWAVE-DESKTOP-SYNC-GUIDE.md` §8）
  - GitHub Actions：`macos-26` · Xcode 26.6 · Swift 6.3.3 · iOS 26.5 SDK · [Run #50762114501](https://github.com/shanbei2033/PrismFlow/actions/runs/50762114501)（**0 Swift 警告**，Debug 模拟器单测 + Release 真机 `-O` WMO 均 0 警告）
  - 单测基线：**116 / 116 XCTest 通过，0 失败**（覆盖 13 组测试套件，新增 `Round11HomeAndLibraryTests` 及高清救援测试）。
  - 单一纯净包：`PrismFlow-iOS.ipa`（`4,384,776` bytes，SHA-256：`ea3d45c4333bb8cb865f8f1e3c2f324efdefac2643867b8655e0c51c307f90dd`）。
- **Android 产物、单测与真模拟器验收（Round 11 终版）**：
  - 最新构建产物：`F:\Project\PrismFlow-ios\app\build\outputs\apk\localtest\app-localtest.apk`
  - 大小：`46,004,108` bytes｜SHA-256：`a9bc3b95dea67616294f629fffac974a278aa8065a0a253019c11b0e293a66ad`
  - 宿主测试基线（Gradle 8.13 `--rerun-tasks` + 4 个 owner 属性）：**298 / 298 活跃测试通过（299 项总计，1 项缺外部大样本目录的可选跳过 `EmbeddedAudioTagsTest`），0 失败、0 错误、0 Kotlin 编译警告**。
  - **真模拟器验收（`Pixel_8_API_35`，Android 15 `zh-Hans-CN`，同签名 `adb install -r` 保留用户数据）**：
    - 冷启动 `1774ms`，全程 `logcat` **0 闪退 / 0 ANR / 0 异常**。
    - 实测通过：方案 A 趋势大卡片（柔光背景 + `TOP 100 · 今日趋势` + Top 3 热歌预览 + 3D 斜向错落专辑扇形堆叠 + 播放键）；「为你推荐」连续 3 批「换一批」**0/4 重叠**整批轮换；趋势曲目「添加到曲库」入库落盘 `saved-online-tracks-v1.json`、曲库 `137 → 138`、圆形图标全部播放键、`全部 / 本地 / 在线` 筛选与云端角标；浅色模式 FullPlay 弹窗纯白 `#FFFFFF` 无紫底；斜向有机强调色流光背景；HITS 电台右滑队列实显「电台节目表」（`● 直播中` + `HH:mm` 后续播出时间）。

## Round 11（`v0.2.0-beta.5`）核心修复与交付清单

1. **「为你推荐」点击「换一批」整批轮换修复（双端）**
   - 修正 `HomeDiscovery` 排序优先级：将 `previous`（最近 3 批滚动窗口，耗尽自动重置）置于 `score / 5` 分桶之前，配合 SplitMix64 / 批次哈希确保每次点「换一批」整批推荐都换新。
2. **趋势榜 / 海外模糊封面国内高清救援（双端）**
   - 针对 `latest_home.json` 趋势曲目全走海外 `api.deezer.com` 导致 `?size=xl` 超时卡死 `250px` 缩略图的根因，新增单飞聚合的 `resolveHighResCover`（`<= 2.6s` 并发竞速 Apple iTunes `1200x1200bb` + 网易云 `1000×1000` + QQ `800×800`，版本标签隔离且瞬时网络错不污染负缓存），全屏解码 `<600px` 或海外超时即自动救援并覆写磁盘缓存。
3. **iOS 全屏播放页液态玻璃圆钮恢复 + 进出零闪烁**
   - 恢复 FullPlay 返回 / 更多 / 上一首 / 下一首的真 iOS 26 `.glassEffect(.clear.interactive(), in: Circle())`（严格位于 `.background`，前景图标锐利无雾）；飞行阶段精确匹配 `.clear` 光学盘与 Hero Cover `1024px`/背景/阴影 1:1 原子交接，彻底消除封面与控件入场闪屏。
4. **双端 Apple Music 风格有机流动强调色背景**
   - **iOS (`AmbientFluidBackdrop.swift`)**：彻底告别 3×3 竖条纹 `MeshGradient`，离主线程 `CIContext` 烘焙 `72×72` 柔焦丝绸封面纹理（`24 / 2 MB` 缓存）做 3 层非周期反向慢旋 + 2 枚提取强调色径向光团沿利萨茹轨道缓慢漂移，支持 `accumulatedElapsed` 防下拉角度跳变与 `0.85s` 丝滑切歌融合。
   - **Android (`PrismOrganicAmbientArt.kt`)**：升级斜向无竖条纹流体 + 双反相强调色光团，保持 0 内循环分配与 WCAG 亮度上限。
5. **iOS 全屏「播放选项」平滑弹窗 + 清爽浅/深色歌词弹窗**
   - `.confirmationDialog` 升级为平滑弹簧 `PlaybackOptionsSheet`（含 `onDismiss` 确定性衔接二级弹窗）；全屏打开的所有 Sheet 遵循 App 真实浅/深色主题（浅色纯白无紫底），并移除 `PrismSheets.swift` 中与 iOS 26 原生液态玻璃冲突的实底 `.background(colors.surface)`。
6. **双端「添加到曲库」（在线歌曲持久化入库） + 曲库纯图标「全部播放」**
   - 持久化 `saved-online-tracks-v1.json`（不随本地重扫丢失，严格剔除电台/伴随态与敏感签名 URL），融合进曲库/艺人/专辑展示并附云端角标，存在已存在线曲时显示 `全部 / 本地 / 在线` 筛选胶囊；曲库右上角「全部播放」改为简洁圆形纯图标按钮。
7. **双端底部 Dock 方向切歌动效 + 电台模式后续节目单队列 + 方案 A 趋势大卡片**
   - 底部播放栏切歌新增方向感知滑入淡出动效（解耦 `presented*` 零双闪且不破坏 `0.00pt` 封面锚点）；电台模式右滑播放队列显示只读实时后续节目表与 `HH:mm` 预计播出时间；首页「趋势」卡片全面落地 **方案 A（斜向错落 Top 3 专辑扇形堆叠 + 柔焦底光 + `TOP 100 · 今日趋势` + Top 3 热歌预览 + 播放键）**。
8. **PC 同步施工指南已同步补充 §8**
   - [docs/PRISMWAVE-DESKTOP-SYNC-GUIDE.md](docs/PRISMWAVE-DESKTOP-SYNC-GUIDE.md) 新增 §8（36/36 `PrismWave` C# 真实路径核验通过），将上述 6 项 Round 11 新能力完整同步给 PC 端参考。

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
