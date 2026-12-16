# PrismFlow 开发交接 | v4 内测

## 1. 交付标识

| 项目 | 值 |
| --- | --- |
| APK | `PrismFlow-0.1.0-internal-4.apk`，38,438,007 字节 |
| APK SHA-256 | `b8ab3160ef5c27af7f6d1862fc607cb9195958459fd92f8fa34800e3248b0671` |
| QA 证书 SHA-256 | `9c2135183f1431150062a29c68f807762853fe4e0b9c12af666e9e784e6fb7e1` |
| 应用 | PrismFlow；`io.github.shanbei2033.prismwave.nativeapp.prismflowqa` |
| 版本 | `0.1.0-prismflow-internal.4`，versionCode 4，minSdk 29，targetSdk 36 |
| 构建基线 | JDK 21 / Gradle 8.13 / AGP 8.13.2 / Kotlin 2.3.10 / Compose 1.10.3 / Media3 1.8.1；SDK Platform 36、Build Tools 36.0.0 |
| 桌面对照 | [PrismWave v2.4.0](https://github.com/shanbei2033/PrismWave/releases/tag/v2.4.0)，源码参照提交 `d2f7b8335a518c38200051664cb74ed3d7fde0f4` |

## 2. 实测到哪一步

- **v4 宿主检查完成：** 48/48 项单元测试通过，无跳过。APK 对齐、V2 签名、Manifest 和上述文件指纹已核对。纯逻辑检查涉及元数据合并、队列模式、本地歌词解析、首页数据和 UI 策略。目录、框架、触控和实际播放未由宿主测试覆盖。
- **v4 Android 11 未运行：** APK 已传入云模拟器，设备内文件的 SHA-256 与交付 APK 一致。安装过程中 Android 系统进程崩溃，PackageManager 返回 `Broken pipe (32)`。没有确认安装成功，没有启动应用，没有 v4 截图。135 首扫描、实际切歌、歌词滚动、动效、性能和 Android 在线请求都未在 v4 上跑通。Android 10 和硬件加速的 Android 13+ 路径也未运行。
- **更早的 v3 Android 11 验证单独记录：** 曾通过系统选择器导入两首本地音乐、观察播放进度、打开 Full Play 两侧页面并切换深浅主题。旧版实测不能代替 v4。
- **真实数据源探测：** 云端分别请求官方公开首页原始地址和 GitHub Contents 接口，两处返回字节相同的 schema 8 响应（223,973 字节，榜单 100 条，全响应中有 33 个流媒体地址）。这是云端一次探测，不是用户手机的联网或播放结果。公开元数据不等于每首都有可播来源。
- **实际合成媒体：** 宿主 `ffprobe` 检查了 130 首 MP3/FLAC/M4A：文件编号 054–063 特意只留标题，其他 120 首有艺人、专辑和嵌入封面。另有五首较长音频，其中中间一首带同名 LRC。云模拟器在本轮安装失败时未挂载共享音乐存储，这批文件没有被 v4 导入。

## 3. 代码中已落地的改动

| 模块 | v4 源码现在做什么 | 后续须实测 / 明确缺口 |
| --- | --- | --- |
| 首页、联网 | 进入时有已验证网络就开首页，无网进曲库；无在线开关、无「继续听」。「今日趋势」使用同一官方数据的两条访问路径，有超时/响应/格式等错误分类；保留最近可用榜单，每日专辑独立加载。横幅后为「为你推荐」「每日专辑」「频道」「流派探索」。 | 用用户网络重测「今日趋势」；核对「流派探索」与桌面探索模块的数据和文案。目前没有伪造推荐，新装或缺数据时「为你推荐」可实际为空。 |
| 曲库与封面 | 扫描按稳定歌曲身份合并。旧标签已知时，稀疏读取不清空；可复用有效缓存封面。手动和目录扫描重新读取已授权文件。曲目操作由长按菜单提供，保留可访问入口；专辑留在曲库。 | 区分原文件真的缺标签、权限/解码读取失败与应用丢标签。未确认用户观察的第 55 首附近的原因；用真实设备验证冷缓存、重扫、排序和长列表性能。 |
| 搜索、艺人、歌单 | 首页放大镜在设置左侧；原底部搜索位置改为艺人，使用大圆图。歌单用大卡片，默认首位「我最爱的」映射收藏，移除重复入口。封面支持取色/拼贴；无任何封面可取时用确定的渐变占位。 | 验证旧逻辑内的收藏去重、清空/再次加歌以及大字体布局；旧包数据不自动迁移。 |
| 播放、队列 | 点歌按当前视图的过滤和显示顺序建立队列，所点歌曲为起点；使用 Media3 时间线切歌。单按钮依次切换顺序 → 列表循环 → 单曲循环 → 随机。快照恢复不主动开始播放。 | 用较长文件验证前后切歌、启动恢复、锁屏、队列首尾和切模式不重播。 |
| Dock 与 Full Play | Dock 放封面、播放/暂停和下一首，队列在 Full Play。封面页左滑歌词，右滑队列；合适尺寸的横屏支持选择并排。加入进入/退出过渡、封面触控回弹、两到三种封面色的慢速流光和换歌渐变；白色细进度条扩大触摸区域。 | 运行后拍深浅主题、横竖屏；录短片看流光、进入/退出、触摸冲突、关动效后表现。折射仅走 API 33+ 硬件路径，旧系统是半透明降级。 |
| 歌词 | 优先使用手选 LRC，再尝试支持的带时间戳的嵌入 ID3 歌词（USLT 中 LRC 或 SYLT），然后匹配已授权同目录同名 LRC。歌词长按可打开工具、选择来源、调时间偏移。 | 「搜索歌词」会提示尚未配置在线歌词来源；不能当作能在线搜索。未验证设备读取，同名查找只访问系统已授权目录。 |
| 设置 | 文件管理集中在设置，固定在线缓存目录，用数字设置上限，可单独清除在线缓存。日志可手动保存于下载目录。深浅主题加入过渡；音频输出仍由 Android 管理，本轮不改路线。 | 到系统文件应用核对日志能取得且无敏感信息；验证清缓存不会影响曲库与歌单；检查小屏和中文文案。 |

### 维护入口

- `MainActivity.kt` 接应用启动、系统文件选择、应用动作和状态；`NativeConnectivity.kt` 处理网络状态，`NativeDiagnostics.kt` 管诊断。
- `catalog/` 管授权导入、标签与歌词解析、首页和公开搜索；`playback/` 管 Media3 会话、队列、缓存与续播快照；`hits/` 对接公开电台时刻表。
- `ui/PrismNativeApp.kt` 管导航和 Dock；`PrismMobilePages.kt` 管首页/曲库/歌单/设置；`PrismFullPlay.kt`、`PrismAmbientArt.kt`、`PrismPalette.kt`、`PrismGlassSurface.kt` 管全屏、取色和玻璃。配套宿主测试在 `app/src/test/`。许可和第三方归属见仓库根目录。

## 4. 接手后怎么在设备跑

1. **验包。** 核对 SHA-256（macOS/Linux 用 `shasum -a 256` 或 `sha256sum`；Windows PowerShell 用 `Get-FileHash -Algorithm SHA256`）。用 Android SDK Build Tools 的 `apksigner verify --verbose --print-certs 文件名.apk` 核对证书。选择独立 QA 设备或干净模拟器，显式指定序列号；安装后从启动器开 PrismFlow。设备系统崩溃则换健康环境或实际手机，不把文件传输成功写成应用已运行。
2. **首页。** 已能访问 Internet 时首次冷启动进首页；保存「今日趋势」横幅、推荐、每日专辑和错误/重试的实际表现。用可用的公开来源实际点播并确认进度前进。关闭 Wi-Fi/移动数据冷启动应进曲库；播放中断网不强行跳页；恢复网络后手动重试或重新进入首页。仅能加载列表、不支持播放的条目标明原因。
3. **135 首。** 按下一节制作无个人数据的样本。先用「设置 → 本地曲库 → 导入音乐文件」选少量，再添加整组文件夹。排序要记录：核对按文件编号识别的 053、054–063、064 和 100+，不能拿「第几行」代替文件身份。已嵌艺人、专辑、封面的行全部应读出；有意缺标签的行应如实显示。切换排序、停止后重开、重新扫描。再次加入同一来源时检查无重复、收藏和已有元数据未丢；在小屏快速滑，记录首次/二次见封面耗时与滚动卡顿。
4. **从列表到播放。** 把长样本筛出来，点中间的 `Queue-03`，全屏右滑核对队列和起点。通过 Full Play 或系统媒体通知切到上/下一首，验证切到 `Queue-02` / `Queue-04` 和实际声音/进度；再测过滤顺序、队列尾部、四种模式、锁屏控制。暂停后重启，恢复进度但不自动播。进入 HITS 再返回，核对原队列恢复。
5. **歌词两种入口。** 从单选文件导入 `queue-03.mp3` 时，不期待自动能读邻居。进入 Full Play 左滑歌词，长按歌词工具并通过系统选择器手选 `queue-03.lrc`，查看同步、高亮、长按和偏移。再用另一个干净测试 profile 添加包含两者的文件夹，确认无需手选即可读同名 LRC；老记录不能侧扫时，重新授予文件夹并重扫。同一个测试 profile 若保留手选过的关联，会优先命中手选，不能拿它证明自动发现。单独加入有已知时间戳的嵌入 ID3 样本测试优先级和快速切歌。无歌词、文件损坏或权限撤回应给可理解结果，不跨授权目录搜。
6. **界面及留档。** 收集首页、曲库、艺人、歌单、Dock，以及 Full Play 封面、歌词、队列的同版本实拍；验证亮/暗、小屏/大字、旋转、TalkBack 与系统减少动效。测试 Android 10/11 的玻璃降级和 Android 13+ 真机折射，实测帧耗后再评价性能。记录设备型号、系统、包 SHA、结果；真实截图和片段不得露出测试者账号、音乐库或设备隐私。按 [路线图](ROADMAP.md) 标记失败或未测项。

### 可重建的 135 首样本

以下方案重建相同的边界与格式分布，生成全新的音频字节，不需要旧 QA 样本。需要 Python 3 和带 `libmp3lame` 的 FFmpeg/ffprobe。生成 130 首短测试音（其中 054–063 无艺人/专辑/封面），另加五首足够完成切歌的长测试音、封面两套色和中间曲目的 `.lrc`。在空工作目录运行，把生成的 `PrismFlow-QA135` 复制到手机的「Music」下，再通过系统文件选择器授权这个目录。不要把样本目录或用户歌曲提交到仓库。

```sh
python3 - <<'PY'
import json
import subprocess as sp
import struct
import tempfile
import zlib
from pathlib import Path

out = Path("PrismFlow-QA135")
out.mkdir()  # 已有同名目录时停下，避免覆盖
fmt = {"flac": "flac", "m4a": "aac", "mp3": "libmp3lame"}

def png(path, base):
    def chunk(kind, body):
        return (struct.pack(">I", len(body)) + kind + body
                + struct.pack(">I", zlib.crc32(kind + body)))
    rows = bytearray()
    for y in range(96):
        rows.append(0)
        for x in range(96):
            rows.extend(min(255, c + x // 3 + y // 4) for c in base)
    path.write_bytes(b"\x89PNG\r\n\x1a\n"
                     + chunk(b"IHDR", struct.pack(">IIBBBBB", 96, 96, 8, 2, 0, 0, 0))
                     + chunk(b"IDAT", zlib.compress(rows))
                     + chunk(b"IEND", b""))

def write(target, duration, title, group=None, cover=None, codec=None):
    cmd = ["ffmpeg", "-hide_banner", "-loglevel", "error", "-nostdin",
           "-f", "lavfi", "-i", f"sine=frequency=330:sample_rate=44100:duration={duration}"]
    if cover:
        cmd += ["-i", str(cover)]
    cmd += ["-map", "0:a:0", "-map_metadata", "-1", "-c:a",
            codec or fmt[target.suffix[1:]], "-metadata", f"title={title}"]
    if cover:
        cmd += ["-map", "1:v:0", "-c:v", "copy", "-disposition:v:0", "attached_pic",
                "-metadata", f"artist=QA {group} Artist", "-metadata", f"album=QA {group} Album"]
    sp.run(cmd + [str(target)], check=True)

with tempfile.TemporaryDirectory() as d:
    blue, violet = Path(d) / "blue.png", Path(d) / "violet.png"
    png(blue, (8, 55, 125))
    png(violet, (116, 22, 94))
    for n in range(1, 131):
        ext = ("flac", "m4a", "mp3")[(n - 1) % 3]
        tagged = not 54 <= n <= 63
        write(out / f"{n:03}.{ext}", .18, f"Fixture {n:03}",
              "Blue" if tagged else None, blue if tagged else None)
    for n, (ext, codec) in enumerate(
            (("m4a", "alac"), ("flac", "flac"), ("mp3", "libmp3lame"),
             ("m4a", "aac"), ("mp3", "libmp3lame")), 1):
        group, cover = ("Blue", blue) if n in (1, 2, 4) else ("Violet", violet)
        write(out / f"queue-{n:02}.{ext}", 55, f"Queue-{n:02}", group, cover, codec)
    (out / "queue-03.lrc").write_text(
        "[00:01.00]Synthetic lyric one\n[00:08.50]Synthetic lyric two\n"
        "[00:24.00]Synthetic lyric three\n", encoding="utf-8")

files = sorted(p for p in out.iterdir() if p.suffix[1:] in fmt)
assert len(files) == 135
for p in files:
    m = json.loads(sp.check_output(["ffprobe", "-v", "error", "-of", "json",
                                   "-show_format", "-show_streams", str(p)]))
    tags = {k.lower(): v for k, v in m["format"]["tags"].items()}
    number = int(p.stem) if p.stem.isdigit() else 0
    tagged = not 54 <= number <= 63
    assert tags.get("title"), p
    assert bool(tags.get("artist")) == bool(tags.get("album")) == tagged, p
    assert any(s.get("disposition", {}).get("attached_pic") for s in m["streams"]) == tagged, p
print(f"{len(files)} audio files; 10 deliberately sparse tags; 1 matching LRC")
PY
```

## 5. 签名、并行安装和数据

旧原生 v3 的应用 ID 是 `io.github.shanbei2033.prismwave.nativeapp`，旧 QA 签名私钥不可用。v4 使用新的应用 ID 和 QA 证书，设计为与旧版并行安装，**不是覆盖升级**。旧应用的曲库索引、歌单、收藏、缓存、账号和 SAF 文件授权都不会自动搬到 v4。保留旧版和原始文件；在新包中通过文件选择器重新授权，需要的歌单/收藏仍留在旧版直到迁移验证通过。不要清除旧版数据、卸载旧包或承诺一个未验证的迁移路径。本地贡献者调试包同为 v4 应用 ID，证书不同，请用干净的测试环境，不能强行覆盖内测包。

正式发布前固定应用 ID、签名、升级与备份策略，在测试副本上证明迁移能保留数据。交付源码只供重建应用内容，不含 QA 私钥、账号、媒体样本、个人路径、构建输出或调试日志。重建的 APK 签名和文件指纹可与本次维护者包不同。
