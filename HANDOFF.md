# PrismFlow 当前交接｜2026-12-22（`v0.2.0-beta.8`：三端通用 4 频道策展电台 + iOS FullPlay 120Hz 零底栏跳动与下拉封面缩放 + 顶栏羽化渐隐 + 在线歌词搜艺人 + 列表式语言选择）

> 本节是当前唯一有效交接摘要。其后保留 `v0.2.0-beta.7`、`v0.2.0-beta.6`、`v0.2.0-beta.5`、`v0.2.0-beta.4`、`v0.2.0-beta.3`、`v0.2.0-beta.2`、`v0.2.0-beta.1`、v18 与 v10 历史资料作演进背景；与本节冲突时一律以本节为准。工作区保护：`F:\Project\PrismFlow` 仍留在历史分支 `work/v11-enrichment-artwork`，`C:\Users\Admin\orca\workspaces\PrismFlow\prismflow-sidecar-covers` 保持干净 v18 基线；本轮最新双端开发目录为独立 worktree `F:\Project\PrismFlow-ios`（分支 `feat/ios-and-android-fixes`）。

## 当前状态（`v0.2.0-beta.8` Pre-Release 已发布）

- **活跃开发目录与分支**：`F:\Project\PrismFlow-ios`，分支 `feat/ios-and-android-fixes`（已发布 [v0.2.0-beta.8](https://github.com/shanbei2033/PrismFlow/releases/tag/v0.2.0-beta.8)）。
- **三端通用电台曲库资产**：`shared/radio/radio-catalog-v1.json`、`ios/PrismFlow/Resources/radio-catalog-v1.json`、`app/src/main/assets/radio-catalog-v1.json`（及 `.ipa`/`.apk` 包内副本）五份 **逐字节一致**（`65,683` bytes，SHA-256：`1f7bd581c499c67cbb17b70887fadffcdf73cfb200da8a7f6a87ec3ad8de7b0d`，206 首高辨识度曲目、0 条 `audius`/外链），配套规范 [shared/radio/PRISM-RADIO-V1-SPEC.md](shared/radio/PRISM-RADIO-V1-SPEC.md)（含 `.NET 10` 0 警告编译通过的 Windows C# 参考实现与 4 频道黄金向量）及 [docs/PRISMWAVE-DESKTOP-SYNC-GUIDE.md](docs/PRISMWAVE-DESKTOP-SYNC-GUIDE.md) §9。
- **iOS 产物与云构建（Round 14 终版，首次推送一次全绿，Xcode 26.6 Release `-O` WMO 0 警告）**：
  - 提交：`83931fc1598c79f92bbc801ae9bc03397c06df1a`（Build `25`）
  - GitHub Actions：`macos-26` · Xcode 26.6 (`17F113`) · Swift 6.3.3 · iOS 26.5 SDK · [Run #50838567776](https://github.com/shanbei2033/PrismFlow/actions/runs/50838567776)（**0 Swift 警告**，Debug + Release `-O` WMO 均 0 警告）
  - 单测基线：**146 / 146 XCTest 通过，0 失败**（覆盖 17 组套件，新增 `Round14RadioAndLyricTests` 6/6 与 `FullPlayAndBackdropTests` 9/9）。
  - 单一纯净包：`PrismFlow-iOS.ipa`（Build `25`，`4,723,150` bytes，SHA-256：`6fad1ed274d65c941fb6d2002d1dfaffe9ec4f8012b91214f3dde4fb517c2d35`，已验证内含 `Payload/PrismFlow.app/radio-catalog-v1.json`）。
- **Android 产物、单测与真模拟器验收（Round 14 终版）**：
  - 最新构建产物：`PrismFlow-Android-v0.2.0-beta.8.apk`（`46,359,286` bytes，SHA-256：`2d747a389fa98851c4751f2926c4fb2f8af68388fe9e9a4a1b0f4700aa5a4388`，已验证内含 `assets/radio-catalog-v1.json`）。
  - 宿主测试基线（Gradle 8.13 `--rerun-tasks`）：**314 / 315 通过（0 失败、0 错误、1 项可选跳过 `EmbeddedAudioTagsTest`，0 Kotlin 编译警告**，`PrismRadioCatalogV1Test` 5/5 全过）。
  - **真模拟器验收（`Pixel_8_API_35`，Android 15，同签名 `adb install -r` 保留用户数据）**：实测 4 频道切换与跨 00:00 CST 午夜换日排播、设置单行列表式语言勾选弹窗（简/繁/英实时切换）及首页羽化渐隐，全程 `logcat` **0 闪退 / 0 ANR / 0 `audius` 日志**。

## Round 14（`v0.2.0-beta.8`）核心修复与交付清单

1. **三端通用 4 频道精品电台（`PRISM-RADIO-V1` · iOS / Android / Windows 规范）**
   - 内置 4 频道策展曲库 `radio-catalog-v1.json`（`精选综合 FM` 按北京时间早/午/傍晚/深夜自动换氛围、`华语金曲 FM`、`欧美流行 FM`、`深夜微醺 FM`，206 首耐听经典、彻底移除 `audius` 死链）；三端共享按北京时间确定性洗牌与 3 曲艺人防扎堆算法（`FNV-1a-64` + `SplitMix64`），并在 iOS/Android 实现播放失败自动静默跳过（上限 6 首）及下一首音频与高清封面静默预解析/预缓存。
2. **iOS FullPlay 120fps 性能、零底栏跳动、下拉封面缩放与按钮弹性回弹**
   - 移除 `PrismBackgroundRecedeModifier` 的全屏 `.scaleEffect(0.96)`（彻底解决退场时底部菜单栏与播放栏先抬起再跳回原位并大幅减负 GPU）；将 `Queue`/`Lyrics`/`AirPlay` 延迟至动画停稳后（或用户手动触发时）挂载消除 360ms 开场中途卡顿；恢复手指下拉实时跟手封面缩小（`1.0 → 0.54`，松手无缝收至 `0.42`）；为顶栏「返回」与「更多」按钮加入 `PrismBouncyPressButtonStyle`（`0.86` 缩放、阻尼 `0.52` + 轻触觉）且在下拉手势中严格排除按钮区。
3. **双端首页顶栏柔和羽化渐隐（保留方案 A 趋势卡片不动）**
   - iOS `HomeView` 改用悬浮 `floatingHomeHeader` + `24pt` 非拦截底部羽化渐变（Android `PrismHome` 同步加 `24dp` 滚动激活渐隐），向上滚动时 `Top 100 趋势` 卡片柔和淡入顶栏下方，不再被生硬斩断。
4. **双端在线歌词挑选弹窗新增「可编辑搜索 + 一键仅搜艺人歌词」**
   - 解决日语/外语歌名被翻译成英文搜不到歌词的痛点：支持直接修改歌名/艺人重搜，或一键「仅搜艺人歌词」跨网易云/QQ/酷狗/LRCLIB 检索该艺人全部候选并按时长亲和度置顶原语言版本。
5. **双端设置页「语言」改为原生列表式勾选**
   - 移除原先 4 枚胶囊按钮，改为单行 `语言` 入口点开 4 行带勾列表（跟随系统 / 简体中文 / 繁體中文 / English）。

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
