# PrismFlow

**PrismFlow 是 PrismWave 的安卓版。** 它用 Kotlin、Jetpack Compose 和 Media3 重写手机界面和播放流程，最低支持 Android 10（API 29，系统验收待完成）。桌面对照为 [PrismWave v2.4.0](https://github.com/shanbei2033/PrismWave/releases/tag/v2.4.0)；无需编译 Windows 版。

当前源码对应 `0.1.0-prismflow-internal.4`（v4 内测）。APK 已签名，48 项宿主单元测试通过；Android 11 云模拟器在安装时系统崩溃，本包未完成安装、启动或截图。在线歌词来源未配置。具体实测范围、回归步骤和剩余问题见 [交接文档](HANDOFF.md)，后续门禁见 [路线图](ROADMAP.md)。

## 本地开发

准备 JDK 21、Gradle 8.13、Android SDK Platform 36、Build Tools 36.0.0 和 Platform Tools。用 Android Studio 配置 SDK，或设置 `ANDROID_HOME`；不提交本机 SDK 路径。源码不含 Gradle Wrapper，命令使用本机 Gradle。

```sh
gradle :app:testDebugUnitTest
gradle :app:assembleDebug
adb devices -l
adb -s <设备序列号> install app/build/outputs/apk/debug/app-debug.apk
```

安装后从启动器打开 PrismFlow。本地编译用各自的调试签名，请在干净的测试设备或独立测试环境运行。不要卸载已有版、清数据或尝试用本地构建覆盖不同签名的 QA 包。v4 与旧原生版并行安装，旧版保存的曲库、收藏、歌单和授权不会自动迁入。

在「设置 → 本地曲库 → 添加文件夹」选择有权读取的音乐文件夹。「导入音乐文件」适合选单个或多个文件；自动找同目录 LRC 需要文件夹授权。无需给应用整个存储空间的权限。日志可主动从「设置 → 诊断 → 保存日志到下载」导出至「文件 → 下载 → PrismWave」。

## 使用范围

手机布局采用首页横幅、曲库和艺人列表、歌单大卡片以及独立的播放 Dock。点 Dock 进入 Full Play：封面页左滑到歌词，右滑到播放队列。兼容的 Android 13+ 硬件由 [Kyant0 Backdrop](https://github.com/Kyant0/AndroidLiquidGlass) 提供液态玻璃；Android 10–12 用有色半透明效果，控件一致。Android 使用系统媒体输出，没有 Windows WASAPI 模式。真实在线播放取决于来源提供的可播地址及使用权限。

## 许可

项目沿用上游 GPL-3.0；见 [LICENSE](LICENSE)、[第三方声明](THIRD_PARTY_NOTICES.md) 和 [Backdrop 声明](docs/BACKDROP-NOTICE.md)。源码不含个人音频、账号数据或签名密钥。项目许可不授予第三方歌曲、封面、歌词或在线音源的使用权。
