<div align="center">
  <img src="assets/logo.svg" alt="PrismFlow Pf" width="112">
  <h1>PrismFlow</h1>
  <p>
    <a href="https://github.com/shanbei2033/PrismWave">PrismWave</a> 移动端音乐播放器 · Android &amp; iOS 原生双端实现
  </p>
  <p>
    <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPLv3-blue" alt="GPLv3"></a>
    <a href="https://github.com/shanbei2033/PrismFlow/releases"><img src="https://img.shields.io/badge/release-v0.2.0--beta.5-green" alt="Pre-Release"></a>
    <img src="https://img.shields.io/badge/Android-10%2B%20(Compose%20%2B%20Media3)-3DDC84" alt="Android">
    <img src="https://img.shields.io/badge/iOS-17%2B%20(SwiftUI%20%2B%20Liquid%20Glass)-000000" alt="iOS">
  </p>
</div>

PrismFlow 把本地音乐库、多源在线流媒体、逐字卡拉 OK 歌词、10 段专业均衡器与沉浸式流光播放页整合进轻量原生移动端。Android 端采用 **Kotlin + Jetpack Compose + Media3**，iOS 端采用 **Swift + SwiftUI + AVFoundation**（完整适配 iOS 26 原生 Liquid Glass 与 120Hz ProMotion），核心网络与匹配策略专门针对**中国大陆网络与弱网环境**调优。

---

## 核心特性

- **120Hz 液态玻璃交互与沉浸式全屏播放**
  - 悬浮式 Liquid Glass 底部播放栏（Dock）与贴合底部安全区的五标签栏（首页 / 艺人 / 曲库 / 歌单 / 更多）；iOS 端开启 Release WMO (`-O`)、`CADisableMinimumFrameDurationOnPhone` 与 `@Observable` 细粒度属性隔离，实现 120Hz ProMotion 丝滑滚动、0 帧死区封面缩放进出全屏与零重绘下拉收起；Android 端引入 `@Immutable` 独立播放时钟与零重组顶栏。
  - Full Play 全屏播放页采用 Apple Music 风格有机流体背景（iOS 离主线程烘焙柔焦丝绸封面多向缓旋 + 双强调色漂浮光团，Android 斜向无条纹强调色水波），队列页 / 封面页 / 歌词页三页统一鲜活背景色无黑幕压暗；iOS 恢复全屏液态玻璃圆钮并消除入场闪屏、底部 Dock 切歌支持方向滑切、弹窗与系统浅/深色主题自然对齐。
- **本地曲库、在线曲目收藏入库与无损标签解析**
  - 支持目录授权与单文件导入，增量指纹扫描（按大小与修改时间跳过未改文件）；支持在全屏播放选项与曲目菜单中将**在线歌曲直接「添加到曲库」**持久化管理（与艺人/专辑融合并支持 `全部 / 本地 / 在线` 筛选与云端角标）。
  - 内置 MP3（ID3v2.2/2.3/2.4）、M4A/MP4/ALAC、FLAC、OGG 与 WAV（RIFF INFO 及内嵌 ID3v2）标签、封面与歌词提取，支持外置侧边封面与同名 LRC / YRC / QRC / TXT 歌词，以及 4 曲歌单 2×2 封面拼图。
  - iOS 端内置文件头魔数嗅探与 CoreAudio `AVAudioPlayer` 自动兜底，兼容扩展名错配或非标封装的 `.m4a` 等本地音频，且覆盖安装时自动重映射沙盒路径防丢库。
- **中国大陆弱网全自动资料补齐**
  - **歌曲元数据与封面**：网易云 + Apple iTunes（HK/TW/US）+ GDStudio 首波并发竞速，MusicBrainz / Deezer / TheAudioDB 回退；合并合作主艺人、过滤翻唱/伴奏/致敬干扰，5 并发优先级队列全自动补齐并持久化落盘。
  - **艺人头像**：网易云 → QQ 音乐 Smartbox（过滤默认占位图并升级 500×500 高清图）→ Deezer → TheAudioDB，带权重消歧与营销号反垃圾守卫，冷启动首帧直接命中本地缓存零闪烁。
  - **逐字 / 逐行歌词与中文译文回填**：本地侧边与内嵌歌词优先；在线支持独立「歌词来源与显示」设置页按源开关，并发竞速 **AMLL 社区 TTML**（`api.amll.dev` + `amll-dev/amll-ttml-db` 静态直连 `ncm-lyrics`/`qq-lyrics`/`am-lyrics`）、**LunaBeat TTML Hub**、**Zennmn `am-lyrics`**（接入多区 iTunes `appleMusicId` 与繁简归一 37-tag 匹配）、**网易云直连 YRC**、**QQ 音乐公开 LRC**、**酷狗公开 LRC**、**LRCLIB** 与 **GDStudio（兜底）**，支持 Apple `<itunes:translations>` 与内联翻译解析及外语逐字歌词 $O(L+T)$ 单调中文译文回填；支持逐字高亮、未唱景深模糊、20–44 pt 字号与时间偏移微调。
- **可用、秒播的在线模式、实时电台、Apple Music 联动与真磁盘音频缓存**
  - 对齐桌面版 [PrismWave](https://github.com/shanbei2033/PrismWave) 音源架构：内置 8 组互补大陆音源预设（网易云直连、GDStudio 多平台、酷我/咪咕/酷狗/QQ 原厂直连与 `shc6` 检索、OIAPI、Xunhuisi、Meting），主源 300 ms 未返回即并发跨平台竞速，严格拦截 30 秒 VIP 试听片段，并支持在线歌单/「为你推荐」/趋势榜虚拟 `online://` 完整「接下来播放」队列。
  - **iOS 原生 Apple Music 双模式开关（免付费开发者账号可用）**：支持「Apple Music 音源补齐 / 在线兜底」与「系统 Apple Music 双向播控联动」（基于 `MPMusicPlayerController.systemMusicPlayer` 离主线程 XPC，与本地 `AVPlayer` 严格互斥，自动同步封面、流体背景与逐字 TTML 歌词）。
  - **真在线音频缓存与下一首无缝预热**：双端均以不可变曲目+音质/VIP 键落盘缓存完整校验音频（iOS 流式落盘至 `AudioCacheManager` 并支持 NetEase FLAC `AVURLAssetOverrideMIMETypeKey` 精准寻址；Android 写入 Media3 `SimpleCache`），设置页实时展示已用容量；当前曲目起播后自动后台预解析并预缓存下一首，再次播放与离线回放 0 ms 秒开。
  - **大陆优化 HITS 实时电台**：优先走大陆音源解析并规避海外 `audius.co` 超时，自动后台预热下一档电台曲目实现无缝衔接；电台全屏页展示真实已播/总时长进度（锁定拖动与切歌）、自动隐藏随机/循环模式按钮，并在右滑播放队列展示实时后续节目单与播出时间。
  - 支持在独立「在线音源管理」页面切换音质（128k / 320k / FLAC）、一键多曲测速、导入或 HTTPS 订阅**落雪音乐（LX Music）`.js` / `.json` 音源**（iOS 原生 `JavaScriptCore`、Android `QuickJS` 沙盒运行）。
  - 支持**网易云音乐账号扫码登录（`type=3`）与 Cookie 导入**；绑定黑胶 VIP 后在线搜索与播放享有 600 ms 最高优先级直连会员音质。
  - 首页「趋势（方案 A 斜向错落专辑扇形堆叠 + Top 3 热歌预览）/ 推荐（整批轮换换一批）/ 每日专辑 / 频道 / 流派探索」接入 [prismwave-hits](https://github.com/shanbei2033/prismwave-hits) 数据并竞速 jsDelivr 国内镜像，支持首页封面持久化磁盘缓存与海外趋势封面国内高清救援（iTunes 1200 / 网易云 1000 / QQ 800）。
- **10 段参数均衡器（EQ / 10段EQ，与桌面版 PrismWave 互通）**
  - 完整 10 频段（`31 / 63 / 125 / 250 / 500 / 1k / 2k / 4k / 8k / 16k Hz`，`-12 ~ +12 dB`）实时双二阶峰值滤波与防削波余量补偿（`-maxGain dB`）：iOS 端基于 `MTAudioProcessingTap` 实时 DSP，Android 端基于 Media3 `BaseAudioProcessor`。
  - 内置 6 组桌面同款预设（平直 / 低音增强 / 清晰人声 / 流行 / 摇滚 / 古典），支持自定义预设保存/删除以及 **`PW-EQ1:` 分享码**与 Windows 版 PrismWave 直接导入导出。

---

## 下载与安装

前往 [GitHub Releases](https://github.com/shanbei2033/PrismFlow/releases) 下载最新 Pre-Release（如 `v0.2.0-beta.5`）：

- **Android（`.apk`）**：直接下载 `PrismFlow-Android-*.apk` 安装（要求 Android 10 / API 29 及以上）。
- **iOS（`.ipa`）**：下载 `PrismFlow-iOS.ipa`（未签名 Release 包，要求 iOS 17.0 及以上，iOS 26 自动启用原生 Liquid Glass），可通过 **Sideloadly**、**SideStore**、**AltStore**、**TrollStore** 或个人开发者证书签名安装。

---

## 项目结构

```text
PrismFlow/
├── app/                     # Android 工程（Kotlin / Jetpack Compose / Media3）
│   ├── src/main/java/       # 曲库、播放与 Media3 10 段 EQ、音源、歌词、网易云登录、UI
│   ├── src/main/res/        # 应用图标与资源
│   └── src/test/            # JVM 宿主单元测试
├── ios/                     # iOS 工程（Swift / SwiftUI / AVFoundation）
│   ├── project.yml          # XcodeGen 工程配置
│   ├── PrismFlow/           # Models / Catalog / Audio(EQ DSP) / Storage / Network / Lyrics / Online / Theme / Components / Views / App
│   └── PrismFlowTests/      # XCTest 单元测试（CoreTests / NetworkTests）
├── .github/workflows/       # macOS Xcode 云构建与自动发布流水线
├── assets/                  # Pf 标志素材
├── docs/                    # 歌词源说明、第三方许可与验收文档
└── tools/                   # 测试音频素材生成脚本
```

---

## 构建与测试

### Android

环境要求：JDK 21（目标字节码 JVM 17）、Gradle 8.13、Android SDK Platform 36、Build Tools 36.0.0。

```powershell
# 标准 Debug 测试与打包
gradle :app:testDebugUnitTest :app:assembleDebug

# 个人内测完整开关（localtest）
gradle :app:testDebugUnitTest :app:assembleLocaltest `
  -PprismflowOwnerWordLyricsDefaults=true `
  -PprismflowPersonalArtwork=true `
  -PprismflowPersonalNetEaseLyrics=true `
  -PprismflowPersonalLyrics=true
```

### iOS

环境要求：macOS + Xcode 16 / 26（iOS 26 SDK 编译时自动启用原生 `.glassEffect` Liquid Glass）+ [XcodeGen](https://github.com/yonaskolb/XcodeGen)。

```sh
cd ios
xcodegen generate

# 运行 iOS 模拟器单元测试
xcodebuild test \
  -project PrismFlow.xcodeproj \
  -scheme PrismFlow \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  CODE_SIGNING_ALLOWED=NO

# 构建未签名 Release 真机包并生成 .ipa
xcodebuild build \
  -project PrismFlow.xcodeproj \
  -scheme PrismFlow \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=""
```

仓库已配置 [.github/workflows/ios-build.yml](.github/workflows/ios-build.yml)，推送代码或手动触发即可在 GitHub Actions `macos-26` 云端自动跑完 XCTest 并输出 `PrismFlow-iOS.ipa`。

---

## 贡献与鸣谢表

| 项目 | 仓库 | 对 PrismFlow 的参考与贡献 |
| :--- | :--- | :--- |
| **PrismWave** | [shanbei2033/PrismWave](https://github.com/shanbei2033/PrismWave) | 桌面端核心架构、10 段 EQ 分享码（`PW-EQ1:`）、网易云登录与大陆音源解析基线；移动端反哺 PC 的同步开发指南见 [PrismWave PC 同步施工指南](docs/PRISMWAVE-DESKTOP-SYNC-GUIDE.md)。 |
| **GlowMusic** | [yulongc659-del/GlowMusic](https://github.com/yulongc659-del/GlowMusic) | 多源逐字歌词路由（LunaBeat TTML Hub、Zennmn `am-lyrics`、AMLL 静态镜像、双格式 TTML 翻译与 $O(L+T)$ 中文译文回填）、QQ `shc6` 检索、iOS FLAC `AVURLAssetOverrideMIMETypeKey` 寻址及跨平台音源研究参考；详见 [GlowMusic 音源与歌词源技术分析报告](docs/GLOWMUSIC-SOURCE-LYRICS-REPORT.md)。 |
| **AndroidLiquidGlass** | [Kyant0/AndroidLiquidGlass](https://github.com/Kyant0/AndroidLiquidGlass) | Android 端 Backdrop 液态玻璃渲染组件参考。 |

## 许可证

本项目采用 [GPL-3.0](LICENSE) 开源许可，第三方依赖声明见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) 与 [docs/BACKDROP-NOTICE.md](docs/BACKDROP-NOTICE.md)。软件许可本身不授予任何第三方歌曲、封面、歌词或接口的使用权。
