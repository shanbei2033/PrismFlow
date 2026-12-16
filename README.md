<div align="center">
  <h1>PrismFlow</h1>
  <img src="assets/logo.svg" alt="PrismFlow PF 标志" width="128">
  <br>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPLv3-blue" alt="GPLv3"></a>
  <a href="HANDOFF.md"><img src="https://img.shields.io/badge/source-internal.4-blue" alt="v4 内测源码"></a>
  <a href="https://kotlinlang.org/"><img src="https://img.shields.io/badge/Kotlin-2.3.10-blue" alt="Kotlin"></a>
  <a href="https://developer.android.com/compose"><img src="https://img.shields.io/badge/Compose-1.10-blueviolet" alt="Jetpack Compose"></a>
</div>

[PrismWave 桌面版说明](https://github.com/shanbei2033/PrismWave/blob/d2f7b8335a518c38200051664cb74ed3d7fde0f4/README_zh.md)

PrismFlow 是 **PrismWave 的安卓版**，使用 **Kotlin + Jetpack Compose + Media3**，最低支持 Android 10（API 29）。在手机上管理本地曲库、浏览歌单和艺术家、打开全屏播放页看歌词与队列，不需要构建桌面版。

## v4 内测更新

仓库主分支的源码版本为 `0.1.0-prismflow-internal.4`。以下为该版本的改动：

- 曲库重新扫描时保留已有的艺术家、专辑标签及有效封面，不被空值清掉。长按曲目打开操作菜单。
- 从筛选后的列表点歌，按当前列表顺序建立播放队列；用同一个按钮切换顺序、列表循环、单曲循环和随机。
- 歌单使用大卡片，「我最爱的」对应收藏；封面支持首曲取色或自选歌曲拼贴。
- Full Play 加入封面触摸回弹、随封面取色的背景和可拖动的细进度条；左滑歌词，右滑队列。

## 功能

- 本地音乐库扫描、目录授权和文件导入；曲库包含专辑，底部有独立的艺术家、歌单入口。
- 联网时进入在线首页，离线时进入曲库。首页包含今日趋势 TOP100、为你推荐、每日专辑、频道和流派探索。
  - 首页与 HITS 电台节目表由 [prismwave-hits](https://github.com/shanbei2033/prismwave-hits) 提供。在线播放取决于是否有可播来源。
- 首页放大镜可搜索本地和在线曲目；独立播放 Dock 支持播放／暂停、下一首和进入 Full Play。
- 本地歌词优先使用手选 LRC，再尝试带时间戳的嵌入歌词或已授权同目录的同名 LRC；支持手动调偏移。v4 尚未配置在线歌词来源。
- 深浅主题、在线音频缓存管理和诊断日志导出。兼容设备上的液态玻璃需 Android 13 或更新版本，Android 10–12 使用半透明样式。

## 技术栈

- Kotlin 2.3.10、JDK 21
- Jetpack Compose 1.10.3（界面和动画）
- AndroidX Media3 1.8.1（播放、队列和媒体会话）
- Android 存储访问框架（曲库目录、音频和歌词文件）
- Coil（封面加载）、Kyant0 Backdrop（液态玻璃）

## 项目结构

```text
PrismFlow/
  app/src/main/java/     界面、曲库、播放、歌词和电台
  app/src/main/res/      Android 图标与界面资源
  app/src/test/          宿主单元测试
  assets/                README 标志
  docs/                  依赖许可和声明
  HANDOFF.md             交接与验收
  ROADMAP.md             路线图
```

## 运行

用 Android Studio 打开仓库，选一台 Android 10 或更新版本的测试设备，运行 `app`。首次导入从「设置 → 本地曲库 → 添加文件夹」开始；只导入单文件时，旁边的 LRC 需另行选择，或授权所在目录。

## 构建与测试

准备 JDK 21、Gradle 8.13、Android SDK Platform 36、Build Tools 36.0.0。用 Android Studio 配置 SDK，或设置 `ANDROID_HOME`。仓库不带 Gradle Wrapper，在根目录运行：

```sh
gradle :app:assembleDebug :app:testDebugUnitTest
```

## 版本与下载

[GitHub Releases](https://github.com/shanbei2033/PrismFlow/releases) 暂无正式安装包。主分支为 v4：48 项宿主测试通过，当时的 Android 11 模拟器未能完成安装。单独发放的 v5 内测包已在 Android 11 模拟器验证本地导入、播放和歌词，相关源码尚未合入主分支。v4 的版本和验收记录见 [交接文档](HANDOFF.md)，后续工作见 [路线图](ROADMAP.md)。

## 本地打包

```sh
gradle :app:assembleDebug
adb devices -l
adb -s YOUR_DEVICE_SERIAL install app/build/outputs/apk/debug/app-debug.apk
```

把 `YOUR_DEVICE_SERIAL` 替换成测试设备的序列号。本机构建使用本地调试签名，可能无法覆盖内测包；遇到签名冲突请换干净的测试环境，不要先卸载已有版本。

## 音频说明

播放由 Media3 和 Android 系统管理，沿用系统的扬声器、有线耳机与蓝牙输出；不提供 Windows WASAPI 共享或独占模式。

## 鸣谢

- [PrismWave](https://github.com/shanbei2033/PrismWave)：桌面版播放器、项目标志与交互参考。
- [Kyant0 AndroidLiquidGlass](https://github.com/Kyant0/AndroidLiquidGlass)：Backdrop 液态玻璃组件。

## 许可证

[GPL-3.0](LICENSE)。第三方依赖和许可见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) 与 [Backdrop 声明](docs/BACKDROP-NOTICE.md)。
