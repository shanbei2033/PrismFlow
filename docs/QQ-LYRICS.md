# PrismFlow · QQ 歌词移植边界

桌面基线：[PrismWave LyricsService.cs](https://github.com/shanbei2033/PrismWave/blob/d2f7b8335a518c38200051664cb74ed3d7fde0f4/src/PrismWave.Core/Services/Implementations/LyricsService.cs#L767-L1085) 和 [LyricsParser.cs](https://github.com/shanbei2033/PrismWave/blob/d2f7b8335a518c38200051664cb74ed3d7fde0f4/src/PrismWave.Core/Services/Implementations/LyricsParser.cs#L157-L233)。

- 已写入安卓源码：按 MID 合并候选，规范化艺人组与歌名，比较专辑、时长，逐字优先于逐行和纯文本，同名异人不擅自选。只处理明文 QRC、LyricContent 属性和 CDATA，用真实起止时间生成 TimedLyric.words。
- **没有联网接通 QQ 歌词**。桌面搜索接口可匿名返回候选，但同一首固定公开曲目的逐行请求在不伪造来源、不带凭据时，HTTP 200、业务错误码 -1310、无歌词。不能把该类错误当成无歌词。另两条桌面路径处理加密 QRC；未移植密钥和解密流程。
- 接入点：只在获得授权和用户同意后，注入 QqLyricsTransport；不在 APK 放合作方密钥。search 传清洗后的歌名、可选艺人，返回建议与目录候选（数字 ID、字母数字 MID、歌名、艺人、可选专辑与秒数）；lyrics 根据 ID / MID 返回已授权的明文歌词。确认有词级授权才设置 supportsWords=true，否则只调 line。上游业务拒绝、速率限制、登录过期、超时必须映射为非确定性故障，不能返回空的成功列表。
- DesktopQqLyrics.word / line 分别供多源逐字和逐行阶段使用。get 是独立查询入口。外部调用需沿用当前曲目请求限制、切歌取消与无凭据日志原则。测试代码仅使用自造合成内容，不代表已验证安卓联网。
