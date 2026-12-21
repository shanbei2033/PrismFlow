# PrismFlow 当前交接｜2026-12-21（`v0.2.0-beta.6`：零闪烁零黑圆 FullPlay 重写 + Apple Music 折射玻璃底栏滑块 + GlowMusic 纯白景深歌词 + 浅色封面丝绒压暗 + 首页/趋势精简 + 双端简/繁/英实时切换）

> 本节是当前唯一有效交接摘要。其后保留 `v0.2.0-beta.5`、`v0.2.0-beta.4`、`v0.2.0-beta.3`、`v0.2.0-beta.2`、`v0.2.0-beta.1`、v18 与 v10 历史资料作演进背景；与本节冲突时一律以本节为准。工作区保护：`F:\Project\PrismFlow` 仍留在历史分支 `work/v11-enrichment-artwork`，`C:\Users\Admin\orca\workspaces\PrismFlow\prismflow-sidecar-covers` 保持干净 v18 基线；本轮最新双端开发目录为独立 worktree `F:\Project\PrismFlow-ios`（分支 `feat/ios-and-android-fixes`）。

## 当前状态（`v0.2.0-beta.6` Pre-Release 已发布）

- **活跃开发目录与分支**：`F:\Project\PrismFlow-ios`，分支 `feat/ios-and-android-fixes`（已发布 [v0.2.0-beta.6](https://github.com/shanbei2033/PrismFlow/releases/tag/v0.2.0-beta.6)）。
- **iOS 产物与云构建（Round 12 终版，Xcode 26.6 Release `-O` WMO 全绿 0 警告）**：
  - 提交：`6f807830c0bfa1bbb8e82f9be160adb3ce4eb8ca`（Round 12 双端主提交，Build `23`）+ `228e3327277d914daab7247eb6d66e9ab1a22e65`（消除 Round 10 `90ms` 定时测试抖动）
  - GitHub Actions：`macos-26` · Xcode 26.6 (`17F113`) · Swift 6.3.3 · iOS 26.5 SDK · [Run #50781340192](https://github.com/shanbei2033/PrismFlow/actions/runs/50781340192)（**0 Swift 警告**，Debug + Release `-O` WMO 均 0 警告）
  - 单测基线：**137 / 137 XCTest 通过，0 失败**（覆盖 16 组套件，新增 `FullPlayAndBackdropTests` 6/6、`LiquidGlassAndHomeTests` 6/6、`PrismL10nTests` 9/9）。
  - 单一纯净包：`PrismFlow-iOS.ipa`（Build `23`，`4,503,901` bytes，SHA-256：`5821c0409599f26d065f7a108f38d110b598a57922bd3127aa47bd204593dead`）。
- **Android 产物、单测与真模拟器验收（Round 12 终版）**：
  - 最新构建产物：`PrismFlow-Android-v0.2.0-beta.6.apk`（`F:\Project\PrismFlow-ios\app\build\outputs\apk\debug\app-debug.apk`）
  - 大小：`46,053,252` bytes｜SHA-256：`0554c07b2eb31ceca495d0a590703e0eb531b59c9bb89d557c130dad76c24d4b`
  - 宿主测试基线（Gradle 8.13 `--rerun-tasks`）：**307 / 308 通过（0 失败、0 错误、1 项可选跳过 `EmbeddedAudioTagsTest`，0 Kotlin 编译警告**，覆盖 56 组套件，新增 `PrismLocalizationTest` 7/7 与 `PrismFullPlayContrastTest` 5/5）。
  - **真模拟器验收（`Pixel_8_API_35`，Android 15，同签名 `adb install -r` 保留用户数据）**：实测通过首页精简顶栏与右上角搜索、无胶囊/无歌单预览的 `Top 100 趋势` 3D 叠放卡片、为你推荐去副标题与方案 B 刷新图标整批轮换、以及设置页 **简体中文 / 繁體中文 / English** 秒级无重启全局实时切换（含音频输出、歌词来源子页、底栏、首页与趋势），全程 `logcat` **0 闪退 / 0 ANR / 0 异常**。

## Round 12（`v0.2.0-beta.6`）核心修复与交付清单

1. **iOS FullPlay 彻底重写（零入场闪烁、零切歌按钮变纯黑）**
   - 彻底废弃旧的 4 层拼接（`isHeroCoverFlying` 脱离主树假封面、`chromeOpacity` 覆盖玻璃、动画后切换 `activateNativeGlass`、延迟 `360ms` 翻转 `.preferredColorScheme`），重写为基于 `@Observable FullPlayPresentationModel` 的单一原子级 GPU 展开/下拉容器，第 0 帧即以 `opacity = 1.0` 挂载真封面、真背景与稳定态 `.glassEffect(.clear.interactive())` 按钮。
   - 移除 `TabView(.page)`（`UIPageViewController` 离屏隔离正是底部「上一首/下一首」在 iOS 26 上变实心黑圆的元凶），改用与 `AmbientFluidBackdrop` 处于同一 `CALayer` 树的自研 120Hz 三页水平分页器（`HorizontalPagePanGestureView` 轴向锁定 + `shouldReceive touch:` 严格保护进度条拖拽与纵向滚动），使顶部「返回/更多」与底部「上一首/下一首」首帧即为完全一致的通透液态玻璃。
2. **双端浅色封面自适应丝绒亮度压缩 + 队列高可读性**
   - 参考 GlowMusic `MetalLyricShaders.metal` 自适应保护曲线，在 iOS `AmbientFluidBackdrop`（含 `SilkLuminanceCache` 指针级弱引用亮度采样与 `deepBaseMaxLuminance = 0.18`）与 Android `PrismOrganicAmbientArt` 中对浅色/黑白高光封面平滑收敛 `.plusLighter`/`.screen` 叠加并施加全屏连续丝绒压暗，保障纯白至浅灰封面（如《Last Christmas》）在封面/队列/歌词三页均 ≥ `5.63:1` WCAG 白字对比度，深色封面维持鲜艳流光；队列当前曲目改用纯白加粗 + `14%` 透明白高亮胶囊。
3. **双端 GlowMusic 风格纯白光学景深歌词沉浸**
   - 彻底清除灰蓝色 `#BFC5D0` / `#C4CAD4` 与生硬黑描边阴影；高亮行、逐字未唱段（`42%` 纯白）、未高亮行（`44%/35%/27%` 纯白）与翻译（`0.80×`）全部采用 **100% 纯白 RGB**，配以渐进光学景深模糊（`1.8 / 2.7 / 3.5`，手指滚动瞬间 `0` 模糊 + `68%` 提亮浏览）与柔和纯白微辉光。
4. **iOS 底部菜单滑块升级 Apple Music 真实折射液态玻璃水滴**
   - 告别平面亚克力白底：`PrismFloatingTabBar` 静止时呈现清透菲涅尔折射晶边胶囊（绝不蒙糊图标），按住滑动或点击切换时在 5 枚按钮上方升起真正的 iOS 26 `.glassEffect(.clear, in: Capsule())` 折射玻璃透镜水滴（含速度拉伸与 `1.15×` 膨大），实时光学折射滑过的文字与图标。
5. **双端首页顶栏/搜索修复 + 趋势大卡片精简 + 为你推荐方案 B**
   - 首页顶栏在 iOS 固定到 `ScrollView` 外部彻底根治搜索放大镜吞点击，左上角 `PrismFlow` 改为「首页」、删去重复的「首页」二级标题与右上角设置齿轮、搜索放大镜移至最右；趋势大卡片保留 3D 倾斜 3 封面叠放与播放键，删除顶部 `TOP 100 · 今日趋势` 小胶囊与左侧 Top 3 歌名列表，左下角标题改为 `Top 100 趋势`；「为你推荐」删去副标题，右侧「换一批」改为带 360° 旋转反馈的刷新图标（方案 B：深色纯白、浅色自适应深色）。
6. **双端设置页新增简/繁/英实时多语言切换**
   - 支持 **跟随系统 / 简体中文 / 繁體中文 / English** 冷启持久化与秒级无重启全局实时刷新（iOS `PrismL10n` + 全视图 `@Environment(\.prismLanguage)` 保留曲库状态与滚动位置；Android `PrismLocalization` + `LocalPrismLanguage` 覆盖音频输出/歌词来源/均衡器/网易云等全页），内置百余条地道港台音乐术语词表 + 系统繁简转换 + 有界 O(1) 缓存。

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
