<div align="center">
  <h1>PrismFlow</h1>
  <img src="assets/logo.svg" alt="PrismFlow Pf 标志" width="128">
  <br>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPLv3-blue" alt="GPLv3"></a>
  <a href="HANDOFF.md"><img src="https://img.shields.io/badge/source-internal.10-blue" alt="v10 内测源码"></a>
  <a href="https://kotlinlang.org/"><img src="https://img.shields.io/badge/Kotlin-2.3.10-blue" alt="Kotlin"></a>
  <a href="https://developer.android.com/compose"><img src="https://img.shields.io/badge/Compose-1.10-blueviolet" alt="Jetpack Compose"></a>
</div>

[PrismWave 桌面版说明](https://github.com/shanbei2033/PrismWave/blob/d2f7b8335a518c38200051664cb74ed3d7fde0f4/README_zh.md)

PrismFlow 是 PrismWave 的 Android 版。用 Kotlin、Jetpack Compose 和 Media3 管理本地曲库、播放队列、专辑、艺人及歌词。支持 Android 10 起步（API 29）；不需要构建 Windows 版。

## v10 私人内测

受托制作的个人专用 Debug 包在未保存偏好时，默认开启自动查词、AMLL 和网易云。此前关闭的选项保持关闭。可在设置或长按歌词后调整。仅查询当前歌曲，按 ID 或歌名和艺人检索，优先使用逐字时间戳，没有逐字时退回逐行或纯文本。按 QQ 歌曲编号查询到的社区歌词仍标为 AMLL，不代表 QQ 官方接口可用。

## 源码沿革

`0.1.0-prismflow-internal.8` 是从保留下来的 v5 源码继续恢复的版本。v6 安装包仍保留，但原 v6 源码没有找回。v8 不是该 APK 的反编译，也不是原 v6 提交的恢复。新版本的实际功能、失败项目和设备验证以 [交接文档](HANDOFF.md) 为准。

v10 从保留的 v9 私测源码继续，改进原图与六色背景、图片复用、艺人换图、自动查词和歌词阅读。验收标准见[逐项清单](docs/V10-ACCEPTANCE.md)。

## 功能

- 本地音乐扫描、文件夹授权、文件导入；按艺人、专辑和歌单浏览。
- 首页有趋势、推荐、每日专辑、频道与流派探索；HITS 电台读取独立节目表。两类公开数据都由 [prismwave-hits](https://github.com/shanbei2033/prismwave-hits) 发布。曲目有封面或简介不代表一定可播。
- 独立 Dock 支持播放／暂停、下一首与打开 Full Play。Full Play 封面页左滑到歌词，右滑到队列。
- 手选歌词优先；本地读取已授权的 QRC/YRC 明文、LRC、TXT 和可读的内嵌歌词。除 LRCLIB 外，个人专用 Debug 提供 [AMLL](docs/AMLL-LYRICS.md) 和网易云。Unison 另需私人构建参数和主动开启，不随逐字默认值启用。QQ 官方歌词未接通。详见[移植说明](docs/DESKTOP-LYRICS.md)。
- 播放时可调整歌词偏移与字号。界面支持深浅主题，提供音频缓存设置与主动诊断日志导出。在「设置 → 液态玻璃」可开关底栏效果。当前系统、硬件或减少动效设置不支持折射时，保留可读的兼容样式，并在设置内标明原因。

## 技术栈

- Kotlin 2.3.10、JDK 21
- Jetpack Compose 1.10.3 和 AndroidX Media3 1.8.1
- Android 存储访问框架、Coil 2.7.0、Kyant0 Backdrop 1.0.6

## 项目结构

```text
PrismFlow/
  app/src/main/java/     界面、曲库、播放、歌词和电台
  app/src/main/res/      Android 图标与界面资源
  app/src/test/          宿主测试
  assets/                README 标志
  docs/                  依赖许可和声明
  tools/                 可重建测试素材的脚本
  HANDOFF.md             交接与验收
  ROADMAP.md             路线图
```

## 运行

用 Android Studio 打开源码，选择 Android 10 或更新版本的测试设备，运行 `app`。首次从「设置 → 本地曲库」添加文件夹。单独导入歌曲时需另选对应 LRC，或授权它所在的文件夹；不需要给应用整个存储空间的权限。

## 构建与测试

准备 JDK 21、Gradle 8.13、Android SDK Platform 36、Build Tools 36.0.0。用 Android Studio 配置 SDK，或设置 `ANDROID_HOME`。源码不包含 Gradle Wrapper；在根目录运行：

```sh
gradle :app:testDebugUnitTest :app:assembleDebug
```

只有获得授权的个人内测使用 `-PprismflowOwnerWordLyricsDefaults=true -PprismflowPersonalNetEaseLyrics=true -PprismflowPersonalArtwork=true`。前两项组合仅为本人的私测包设置初始查词偏好，第三项提供网易云音乐和 TheAudioDB 的备用图库入口，需用户在应用内单独开启。原有艺人头像查询另有开关，图片权利不随公开榜单转移。普通 Debug 不套用专用包默认值，Release 关闭这些扩展入口。

## 版本与下载

[GitHub Releases](https://github.com/shanbei2033/PrismFlow/releases) 暂无正式发布。私有内测包和源码备份交付给项目所有者。各包的指纹、设备实测与未测项目按版本单独记录，不用旧包的实测替代新包。

## 本地打包

```sh
gradle :app:assembleDebug
adb devices -l
adb -s YOUR_DEVICE_SERIAL install app/build/outputs/apk/debug/app-debug.apk
```

把 `YOUR_DEVICE_SERIAL` 替换成独立测试设备序列号。源码包不含内测签名私钥，用本地签名生成的包不能覆盖不同签名的安装。遇到签名冲突请换干净测试环境，不要卸载已有版或清数据。验证覆盖升级时，只在存有合成测试数据的设备上进行。

## 音频说明

Media3 使用 Android 的音频输出和媒体会话，沿用系统的扬声器、有线耳机与蓝牙。不提供 Windows WASAPI 模式。

## 鸣谢

- [PrismWave](https://github.com/shanbei2033/PrismWave)：桌面版播放器、项目标志及交互参考。
- [Kyant0 AndroidLiquidGlass](https://github.com/Kyant0/AndroidLiquidGlass)：Backdrop 液态玻璃组件。

## 许可证

[GPL-3.0](LICENSE)。详见 [第三方声明](THIRD_PARTY_NOTICES.md) 及 [Backdrop 声明](docs/BACKDROP-NOTICE.md)。这里的软件许可不授予歌曲、封面、歌词或第三方接口使用权。
