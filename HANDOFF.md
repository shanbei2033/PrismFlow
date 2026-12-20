# PrismFlow v18｜当前交接摘要（2026-12-20）

> 本 worktree（`C:\Users\Admin\orca\workspaces\PrismFlow\prismflow-sidecar-covers`，分支 `shanbei2033/prismflow-sidecar-covers`，并已快进同步至主线 `main` / `origin/main`）包含全部最新源码与构建产物。更早的 v15/v14/v13 文档见 [docs/V15-ONLINE-MATERIALS-RETRY.md](docs/V15-ONLINE-MATERIALS-RETRY.md)、[docs/V14-ONLINE-MATERIALS-QA.md](docs/V14-ONLINE-MATERIALS-QA.md)、[docs/V13-ONLINE-MATERIALS-QA.md](docs/V13-ONLINE-MATERIALS-QA.md)。

- **当前版本与主线状态**：`versionCode = 18`（`0.1.0-prismflow-internal.18`），基于 v17 提交 `e92ae61`；全部 v18 改动已整理提交并推送至 GitHub（主线 `origin/main` 与开发分支 `origin/shanbei2033/prismflow-sidecar-covers` 同步指向本次 v18 提交）。
- **最新 `localtest` APK**：`app/build/outputs/apk/localtest/app-localtest.apk`（`41,906,694` bytes，SHA-256：`60C53E74A74595CD95D0D61709CA00059F252306522493CE8147A715977CE2C1`）。
- **测试状态**：`:app:testDebugUnitTest` + `:app:assembleLocaltest` 全量通过（**219 项测试，0 失败、0 错误、1 项可选跳过**，0 编译警告）。
- **本轮主要改动**：
  1. **歌曲元数据/封面补齐提速、跨源共识消歧与 CN 优化**（`TitleMetadataPolicy.kt`、`TitleMetadataRepository.kt`、`MetadataQueuePolicy.kt`、`MainActivity.kt`）：
     - 新增 Apple iTunes 官方公开源（HK/TW/US，`mzstatic.com` 600/1200px），`NetEase + ITunes` 首波并发竞速 + `MusicBrainz/Deezer/TheAudioDB` 二波回退；5 Worker 并发补齐 + 320ms 防抖落盘 + 会话专辑封面缓存；修复 `mbGate` 持锁与 Deezer 大陆空列表降级。
     - **多源共识消歧**：无艺人标签曲目（如 `Avicii - Levels`，3:21）在 ≥2 个独立源同时命中同一艺人且时长吻合（≤3.5s）而竞争艺人仅单源出现时自动采信共识艺人（单源同名歧义仍保持保守不误填）。
     - **文件名与后缀增强**：修复 `splitDashArtistTitle` 对 `Avicii - Levels - Radio Edit` 多横杠误判，支持紧连横杠 `Avicii-Levels` 及 `Original Version / Extended Mix / Club Mix / Radio Mix` 后缀清洗、多层中英括号清洗、繁简归并、中英混写别名匹配；Media3 补获迟到 `durationMs` 或手动选封面后自动清掉 `NO_MATCH_COOLDOWN` 并重触发补齐。
  2. **本地曲库扫描加速与 WAV ID3v2 支持**（`CatalogRepository.kt`、`EmbeddedAudioTags.kt`）：5 路有界并发扫描；`enumerateTree()` 一次拉齐 SAF 元信息消除每文件 2 次冗余 IPC；内存预索引父目录子项消除外置封面 $O(N^2)$ 目录扫描；`catalog-v1.json` 持久化 `(size, modified)` 增量跳过未改动文件；裁剪 `m4a/aac/wma` 及已提标签 WAV 的无效二次流读取；`EmbeddedAudioTags.readWave()` 新增 RIFF `"id3 "` / `"ID3 "` 块解析提取 WAV 内嵌标题/艺人/专辑与封面；清理 `CatalogRepository.kt:314` 编译警告。
  3. **艺人头像修复与 QQ 音乐新源接入**（`ArtistPortraitRepository.kt`、`PublicArtwork.kt`、`PrismArtistGrid.kt`）：新增 QQ 音乐官方艺人头像源（`smartbox_new.fcg` + `y.gtimg.cn` 500×500，过滤 `_0.jpg` 占位图）；先过滤占位/空头像再计数、支持同名主艺人权重消歧及高权重官方 `trans`/`CJK 核心`/`alias` 覆盖 1～3 专辑假同名（带反垃圾守卫）、补齐空格紧凑/繁简/双语括号匹配；将 `PrismArtistGrid` 状态与在途任务提升到顶层防滚动打断/闪回，右上角刷新重置退避并覆盖全部可见艺人。
  4. **Full Play 歌词视觉层级与滑动过渡优化**（`PrismFullPlay.kt`、`PrismWordLyric.kt`、`PrismFullPlayContrast.kt`、`PrismFullPlayContrastTest.kt`）：未播放/非当前歌词改为柔和模糊冷灰（46% 透明，API 31+ 渐进景深模糊 `2.1dp`/`3.0dp`，手动拖动浏览时自动去模糊提亮方便点击跳转），当前句保持 100% 纯白无模糊高光与微幅放大，逐字歌词未唱底色柔化，列表上下边缘添加平滑淡出遮罩；移除歌词页内 90% 黑底“硬切墙”，改为 `HorizontalPager` 底层全屏连续动态压暗层（歌词 50% / 队列 38%）+ 页面平滑缩放/透明度/微视差与顶部三点指示器。
  5. **全量代码审计与歌词/播放修复**：修复 Android ICU4C 正则冷启动闪退；修复网易云已知艺人时支持原曲名匹配带逐字 YRC 的 `(Radio Edit)` 等软后缀版本（防 Live/Remix 串版）及 LRCLIB 已知时长同艺人重制版误报 `AMBIGUOUS`；修复 AMLL/Unison/本地解析、播放/电台/歌单/缓存与 AmbientArt 渲染多处 Bug。
- **防踩坑提醒（给后续 AI / 开发者的硬性约束）**：
  1. **Android ICU4C 正则语法比桌面 JVM 严格**：Android ART 使用 ICU4C 正则引擎，**禁止在字符类外出现未转义的 `}` / `{` / `]`**（必须写 `\{[^}]*\}`），也**禁止使用 JVM 专有 `\p{IsHan}` 等脚本类**（改用显式 Unicode 区间 `\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff`）。桌面 JVM 跑 `:app:testDebugUnitTest` 会放行，但 Android 启动触发 `<clinit>` 会抛 `PatternSyntaxException` → `ExceptionInInitializerError` 导致**打开即闪退**。
  2. **AOSP `JSONObject.optString` 会把 JSON `null` 转成字面量 `"null"`**：解析可选字符串字段统一使用 `optNonNullString()` 或 `opt(key) as? String`。
  3. **工作区与设备保护**：`F:\Project\PrismFlow` 处于历史分支 `work/v11-enrichment-artwork`，切勿覆盖或混淆；覆盖安装请用同签名 APK 执行 `adb install -r`，不要卸载或清数据。

---

# PrismFlow v10｜交给下一位开发者（历史文档）

**接手入口：** [shanbei2033/PrismFlow · handoff/prismflow-v10](https://github.com/shanbei2033/PrismFlow/tree/handoff/prismflow-v10)，私人内测版，2026-12-17。先核对应用源码，再复现首次冷启动和联网问题。不要从旧版 APK 或默认分支猜测当前实现。

PrismFlow 是 [PrismWave](https://github.com/shanbei2033/PrismWave) 的 Android 版。新功能先核对桌面版对应源码和版本，移植业务规则，界面用 Kotlin / Jetpack Compose 适配触屏。不要改 Windows 工程。首页、趋势和电台数据来自独立的 [prismwave-hits](https://github.com/shanbei2033/prismwave-hits)；排查时先比对数据时间、客户端缓存和回退版本，不在手机端重排榜单。

## 1. 确认你拿到的版本

远端 [v10 源码快照 18085d6](https://github.com/shanbei2033/PrismFlow/commit/18085d6a8ed5d49e04153486e969e25f18118106) 保留仓库主线历史，根树与原始构建快照相同。在已有仓库的干净工作区检出交接分支：

```sh
git fetch origin handoff/prismflow-v10
git switch --detach FETCH_HEAD
git rev-parse HEAD:app
git diff --exit-code 18085d6a8ed5d49e04153486e969e25f18118106 HEAD -- app build.gradle.kts settings.gradle.kts gradle.properties
```

第三条应输出 `e57a4e79cd11e9a9bd3ced19e07b127326782175`。这是交付版 **app 子树**。最后一条检查应用及构建文件，应无差异。开发前用 `git switch -c work/next-iteration` 创建工作分支。更新交接文档会改变仓库根树和提交号，不影响 app 子树。以下指纹用于核对原始交付物，不要求新构建的 APK 逐字节相同。

| 基线 | 标识 |
| --- | --- |
| 原始构建提交（未必在远端历史里） | `9d91b13b53c8f03dec426f01549c668f2f6051c9` |
| 原始源码根树 / 122 个文件 | `f21716437e3034bd959eb9fc293ec68f8bcca18d` |
| 原始源码归档 SHA-256 | `001af17391f7cb428a99ede46778fd0df79303da8d4d4c66586fc455fae85a98` |
| `PrismFlow-v10-private.apk`，39,652,204 字节，SHA-256 | `9745360c76352f20114639bccff9dfe327a7c2cc989b2564a50b87e6cd6a0ca9` |
| QA 签名证书 SHA-256（公开指纹，非私钥） | `9c2135183f1431150062a29c68f807762853fe4e0b9c12af666e9e784e6fb7e1` |
| applicationId / 版本 | `io.github.shanbei2033.prismwave.nativeapp.prismflowqa` · `0.1.0-prismflow-internal.10` · versionCode 10 |

v10 继承 v9，v9 基于 v8 恢复版。v8 从保留下来的 v5 源码继续开发，**没有找回原 v6 源码**，不能把这些版本当作 v6 原分支的连续提交。

## 2. 构建与运行

根目录只有一个 `:app` 模块，无 Gradle Wrapper。使用 JDK 21（编译目标 JVM 17）、Gradle 8.13、Android SDK Platform 36、Build Tools 36.0.0，配置 `ANDROID_HOME`。最低 Android 10 / API 29，目标 API 36。版本以 [app/build.gradle.kts](app/build.gradle.kts) 和 [根构建文件](build.gradle.kts) 为准。

```sh
# 普通 Debug，不开启个人专用默认值
gradle :app:testDebugUnitTest :app:assembleDebug

# 完整宿主测试需要 Python 3、ffmpeg 和 ffprobe；未设变量时大样本用例会跳过
export PRISMFLOW_METADATA_FIXTURES="$(mktemp -d)"
python3 tools/make-metadata-fixtures.py "$PRISMFLOW_METADATA_FIXTURES"

# 仅限已获授权的个人私测：匹配 v10 功能开关，不提供 QA 私钥
gradle --rerun-tasks -PprismflowOwnerWordLyricsDefaults=true \
  -PprismflowPersonalNetEaseLyrics=true -PprismflowPersonalArtwork=true \
  :app:testDebugUnitTest :app:assembleDebug

APK=app/build/outputs/apk/debug/app-debug.apk
"$ANDROID_HOME/build-tools/36.0.0/apksigner" verify --print-certs "$APK"
adb devices -l
# 将 SERIAL 换成独立、空白的 Android 测试设备序列号
adb -s SERIAL install "$APK"
```

以上为 POSIX shell 示例。测试报告见 `app/build/reports/tests/testDebugUnitTest/index.html`。签名配置读取 `PRISMFLOW_QA_KEYSTORE`，未提供时用本地调试签名。**不能用另一把签名覆盖旧包，也不要卸载用户已有安装或清数据。** 仅在专用测试环境用同签名新包执行 `adb -s SERIAL install -r "$APK"`。不提交签名文件、口令、本机配置、用户媒体、歌曲库、原始日志或 APK；私测开关不向 Release 扩展。

## 3. 按问题定位源码

以下路径相对于 [Android 源码目录](app/src/main/java/io/github/shanbei2033/prismwave/nativeapp)。测试位于 [app/src/test](app/src/test)。

| 要查什么 | 先看哪里 |
| --- | --- |
| 启动、权限、状态与弹层 | `MainActivity.kt` 的 `onCreate`、`handle`、`considerEnrichment`、`applyLyrics`；`NativeConnectivity.kt`；`ui/PrismPanels.kt` |
| 曲库、艺人、专辑和封面 | `catalog/` 下的 `CatalogRepository`、`EmbeddedAudioTags`、`TitleMetadataRepository`、`TitleMetadataPolicy`、`ArtistPortraitRepository`、`PublicArtwork`；`ui/` 下的 `PrismRemoteArtwork`、`PrismEditorialArtwork`、`PrismArtworkCache` |
| 歌词匹配、计时、显示 | `catalog/OnlineLyricSources.kt`、`LyricLookupPolicy.kt`、`AmllTtml.kt`、`TimedLyrics.kt`；`ui/PrismWordLyric.kt`、`LyricSizeSetting.kt`、`PrismFullPlay.kt` |
| 播放、队列、恢复、电台 | `playback/` 的 `PrismPlaybackService`（Media3）、`NativePlayback`、`PlaybackQueuePolicy`、`PlaybackSnapshot`、`StationController`；`hits/HitsScheduleRepository.kt` |
| 首页、Dock、播放页动效 | `ui/` 的 `PrismMobilePages`、`PrismNativeApp`、`PrismGlassSurface`、`PrismPlayerMotion`、`PrismPlayerArt`、`PrismFlowMesh`、`PrismWaterRaster` |

### 不要改退的行为

- **歌词**：保留用户手选结果，先读已授权目录的同名歌词和内嵌歌词。缺逐字时并发查已启用来源，真实逐字时间戳优先，其次逐行、纯文本。拿到可信逐行后等 3.8 秒可临时显示，逐字一到就升级。单源请求上限 12.5 秒，不是全流程耗时承诺。自动查询遇网络、超时或服务异常最多再试两次，间隔 1.5 秒、6 秒。切歌、改资料、权限变化和恢复联网不能串歌或永久漏查。超时、限流、歧义不能报「没有歌词」。
- **来源和授权**：LRCLIB、[AMLL 社区源](docs/AMLL-LYRICS.md)、[网易云私测路径](docs/DESKTOP-LYRICS.md) 分开处理。专用 Debug 在未保存偏好时默认开启自动歌词、AMLL 和网易云，不覆盖用户明确关闭的选项。Unison 未开启。**[QQ 官方歌词未接通](docs/QQ-LYRICS.md)**，原请求曾返回业务错误 `-1310`。按 QQ MID 查到的 AMLL 歌词仍署名 AMLL。不能伪造字符时间、绕过许可或把可搜歌误写成可取歌词。
- **补图**：只补缺失信息，不改源文件和手动选择。授权后，当前或可见曲目可查 MusicBrainz / Cover Art Archive、Deezer；艺人头像独立授权，查网易云、Deezer。「备用图库」需私测构建属性和应用内单独同意，再按用途加入网易云、TheAudioDB。搜到地址不等于图片可解码；曲库缺图失败后短退避约 45 秒。勿上传音频、文件路径、账号或整库；撤回授权要停止对应请求。详情见 [第三方声明](THIRD_PARTY_NOTICES.md)。
- **播放页**：全屏按显示宽度单独取图，目标边长 384–1536 px，不放大 Dock 缩略图充当原图。取色参考桌面 `FullPlayArtworkProcessor.ExtractFlowPalette`（`13d6b523`），3×2 分区、512 色桶，背景约 680 ms 过渡。左滑歌词、右滑队列；下拉要露出底层页面并缩回 Dock。歌词高亮固定白色，字号 20–44 sp。应用内选择和编辑使用随主题变化的底部面板；系统文件选择器和权限弹窗除外。

## 4. v10 实测边界与下一步

[13 项验收单](docs/V10-ACCEPTANCE.md)是标准，不是通过记录。以下是原签名包的历史结论，本次交接未重新构建。宿主测试 30 组、147 项通过，失败／错误／跳过均为 0。设备结果来自 Android 11 **软件模拟器**和合成曲库；原始录像和日志未恢复，同一 APK 另补拍了曲库、Full Play、歌词、调整歌词、换封面 5 张静图。不能用静图证明动效或在线服务。

| 优先级 / 清单编号 | 已观察 | 接手后还需验证 |
| --- | --- | --- |
| P0 · 13 启动和更新 | 首次干净安装出现 1 次 `PrismPlaybackService` ANR，随后恢复；两次强停冷启和一次 v9→v10 覆盖后启动未复现，约 17–20 秒。覆盖后 UID、首次安装时间保留。 | 在稳定设备上先重测原包，分别记录首次启动、连续冷启和覆盖安装；查目录授权、曲库、收藏、歌单、手选图及队列，不只看安装成功。 |
| P0 · 01–04 缓存、头像、流派 | 手选头像 A→B 立即生效，清理和重启后保留；只在自动缓存为 0 时试过取消和确认。 | 让首图超时或返回无效图片、次源返回有效图；核对「流行」「R&B／灵魂乐」及其曲目，在线选头像，断网冷开看缓存，清非空缓存后确认只删自动图。单独记录大陆无 VPN 网络，不把云端结果当本地结果。 |
| P0 · 08–09 歌词 | 全新私测安装三项默认开；v9 手动关 AMLL 后升级仍关，未选过的网易云开。模拟器联网超时，在线查词未验。 | 使用公开曲目测完整标签、仅歌名、晚到元数据、快速切歌、断网重连、撤权和旧版主开关关闭。记录首份歌词及逐字升级耗时、来源和请求次数。 |
| P1 · 05–06、13 封面和手势 | 9 首合成 MP3 导入；内嵌大图清晰。多色背景约 15 秒采样有变化；下拉露出曲库，封面从约 340 px 缩至 44 px。 | 测在线大图、手选图、缺图、低饱和封面、快速换歌；录屏检查左上返回、系统返回、短拖回弹与帧时间。Android 11 仅兼容样式；Android 15 需硬件加速、开启动效和玻璃开关，再实看折射。 |
| P1 · 07、10–12 阅读和界面 | 本地逐字及逐行白色高亮、纯文本可读；「播放选项 → 歌词」可开调整面板，30→32 sp、偏移 +0.2 秒重启保留。资料编辑和换封面是底部面板；中文首页为 `PrismFlow`。 | 测英文、小屏、横屏、大字体、键盘和全部入口。核对「首页」分区与「趋势」横幅、频道及流派详情无「仅曲目信息」。在线播放和 HITS 电台另测。 |

**先复现 ANR，再决定是否改启动流程。** 当时系统也有多项 ANR，抓栈时应用主线程正在重组 Dock，不能据此断定根因。另存的延迟创建播放服务实验 `0b7dcf6` 没有合入、构建或实测，不在交付包里。若复现，保存脱敏 ANR 栈与启动时间线，再对比延迟连接方案，特别检查首个播放命令、暂停队列恢复、快速追加和电台重连。

**下一次交付顺序：** 对照桌面实现与[路线图](ROADMAP.md)列出差异 → 改齐并独立审查、修复 → 冻结提交 → 同一签名包统一验收。每项分开写「已验证／部分验证／未验证」，附对应截图、录屏或脱敏日志，及时保存，再发私测包。改运行代码后必须重测，不沿用上一个包的结论。
