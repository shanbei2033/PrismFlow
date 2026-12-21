package io.github.shanbei2033.prismwave.nativeapp.ui

import android.icu.text.Transliterator
import android.os.Build
import androidx.compose.runtime.compositionLocalOf
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap

/**
 * Resolved active UI language provided to the entire Compose hierarchy.
 * Always resolves [PrismAppLanguage.System] to a concrete language before providing.
 */
val LocalPrismLanguage = compositionLocalOf { PrismAppLanguage.ZhHans }

/**
 * Reactive 3-way localization helper supporting Simplified Chinese (`zh-Hans`),
 * Traditional Chinese HK/TW (`zh-Hant`), and English (`en`) with deterministic
 * JVM-testable Simplified-to-Traditional conversion and bounded O(1) memoization.
 */
object PrismLocalization {
    private const val MAX_CACHE_ENTRIES = 1024
    private const val MAX_CACHED_LENGTH = 256

    private val traditionalCache = ConcurrentHashMap<String, String>(128)

    private val icuSimplifiedToTraditional: Transliterator? by lazy(LazyThreadSafetyMode.PUBLICATION) {
        try {
            if (Build.VERSION.SDK_INT >= 29) {
                Transliterator.getInstance("Simplified-Traditional")
            } else {
                null
            }
        } catch (_: Throwable) {
            null
        }
    }

    /**
     * Curated HK/TW music-player phrase glossary (applied via greedy longest-match
     * before single-character conversion so regional idioms stay authentic and protected).
     */
    private val curatedGlossary: List<Pair<String, String>> = listOf(
        // Multi-word music-player & UI phrases (longest matches first)
        "减弱动态效果" to "減弱動態效果",
        "减少动态效果" to "減少動態效果",
        "添加到曲库" to "加入曲庫",
        "添加到队列" to "加入佇列",
        "添加到歌单" to "加入歌單",
        "播放队列" to "播放佇列",
        "逐字歌词" to "逐字歌詞",
        "液态玻璃" to "液態玻璃",
        "跟随系统" to "跟隨系統",
        "简体中文" to "簡體中文",
        "繁体中文" to "繁體中文",
        "本地曲库" to "本機曲庫",
        "单曲循环" to "單曲循環",
        "列表循环" to "列表循環",
        "随机播放" to "隨機播放",
        "顺序播放" to "順序播放",
        "为你推荐" to "為你推薦",
        "文件夹" to "資料夾",
        "均衡器" to "等化器",
        "换一批" to "換一批",
        "剪贴板" to "剪貼簿",
        "多平台" to "多平台",
        "曲库里" to "曲庫裡",
        "网易云" to "網易雲",
        "在线" to "線上",
        "离线" to "離線",
        "默认" to "預設",
        "搜索" to "搜尋",
        "登录" to "登入",
        "刷新" to "重新整理",
        "保存" to "儲存",
        "扫描" to "掃描",
        "设置" to "設定",
        "导入" to "匯入",
        "导出" to "匯出",
        "音频" to "音訊",
        "缓存" to "快取",
        "网络" to "網路",
        "连接" to "連線",
        "质量" to "品質",
        "无损" to "無損",
        "首页" to "首頁",
        "艺人" to "藝人",
        "曲库" to "曲庫",
        "歌单" to "歌單",
        "专辑" to "專輯",
        "趋势" to "趨勢",
        "歌词" to "歌詞",
        "电台" to "電台",
        "频道" to "頻道",
        "语言" to "語言",
        "诊断" to "診斷",
        "日志" to "日誌",
        "信息" to "資訊",
        "账号" to "帳號",
        "会员" to "會員",
        "删除" to "刪除",
        "确认" to "確認",
        "关闭" to "關閉",
        "开启" to "開啟",
        "启用" to "啟用",
        "切换" to "切換",
        "重试" to "重試",
        // Complementary regional terms & context-disambiguated compounds
        "自定义" to "自訂",
        "兼容" to "相容",
        "队列" to "佇列",
        "硬件" to "硬體",
        "软件" to "軟體",
        "文件" to "檔案",
        "链接" to "連結",
        "粘贴" to "貼上",
        "复制" to "複製",
        "重复" to "重複",
        "复杂" to "複雜",
        "联系" to "聯繫",
        "标志" to "標誌",
        "平台" to "平台",
        "这里" to "這裡",
        "哪里" to "哪裡",
        "里面" to "裡面",
        "窗口" to "視窗",
        "手机" to "手機",
        "内嵌" to "內嵌",
    )

    private val glossaryByFirstChar: Map<Char, List<Pair<String, String>>> = curatedGlossary
        .groupBy { it.first[0] }
        .mapValues { (_, entries) -> entries.sortedByDescending { it.first.length } }

    /**
     * Pure-Kotlin Simplified -> Traditional character fallback table covering all
     * UI characters across the app (100% deterministic in JVM unit tests and Android).
     * Pairs are encoded as consecutive (simplified, traditional) character pairs.
     */
    private const val SIMPLIFIED_TO_TRADITIONAL_PAIRS: String =
        "与與专專丢丟个個为為义義乐樂于於云雲仅僅从從优優会會传傳体體储儲" +
            "关關内內准準减減凭憑击擊删刪别別务務动動势勢区區华華单單发發变變号號" +
            "后後听聽启啟响響国國图圖块塊声聲处處备備复復头頭夹夾实實宫宮对對" +
            "寻尋导導将將带帶并並库庫应應开開异異张張强強当當录錄态態户戶扫掃" +
            "择擇损損换換据據摇搖数數断斷无無时時显顯暂暫术術机機权權来來极極" +
            "标標栏欄样樣检檢没沒浅淺测測滚滾灯燈点點爱愛状狀环環现現电電码碼" +
            "确確离離称稱竞競签籤纯純线線终終绑綁绘繪络絡绝絕统統继繼续續维維" +
            "缓緩编編缩縮网網联聯胶膠脚腳艺藝节節荐薦获獲补補观觀览覽触觸订訂" +
            "认認设設访訪证證识識诊診词詞译譯试試询詢该該语語请請读讀调調败敗" +
            "账帳质質贴貼费費资資趋趨轴軸轻輕载載辑輯输輸过過还還这這进進连連" +
            "选選链鏈键鍵镜鏡闭閉问問间間阅閱队隊随隨页頁项項顺順预預频頻风風" +
            "验驗齐齊" +
            // Extended common Simplified -> Traditional characters for complete coverage
            "万萬业業两兩严嚴临臨举舉么麼习習乡鄉书書买買卖賣乱亂争爭产產亲親" +
            "亿億们們价價众眾伟偉伤傷伦倫伪偽侦偵侧側侨僑俩倆俭儉债債倾傾偿償" +
            "儿兒兑兌党黨兰蘭兴興养養兽獸册冊写寫军軍农農冲沖决決况況冻凍净淨" +
            "凉涼凑湊凤鳳凯凱划劃刘劉则則刚剛创創剂劑剑劍剥剝剧劇劝勸办辦励勵" +
            "劲勁劳勞勋勳汇匯协協卢盧卫衛却卻厂廠厅廳历歷厉厲压壓厌厭厕廁厢廂" +
            "厦廈厨廚县縣参參双雙叙敘叠疊叶葉叹嘆吓嚇吗嗎吨噸吴吳员員哑啞哗嘩" +
            "唤喚啸嘯喷噴嘱囑团團园園围圍圆圓圣聖场場坏壞坚堅坛壇坝壩坞塢坠墜" +
            "垒壘垦墾垫墊报報执執扩擴扬揚扰擾抚撫抢搶护護担擔拟擬拢攏拣揀拥擁" +
            "拦攔拧擰拨撥挡擋挣掙挤擠挥揮捞撈捣搗搁擱掷擲摊攤摆擺摄攝敌敵敛斂" +
            "斋齋斩斬旧舊旷曠昼晝晋晉晒曬晓曉晕暈杀殺杂雜条條杨楊杰傑构構枪槍" +
            "枫楓柜櫃柠檸栈棧栋棟树樹栖棲档檔桥橋桦樺桨槳桩樁梦夢椭橢楼樓榄欖" +
            "樱櫻橱櫥欢歡欧歐岁歲残殘毁毀毕畢气氣氢氫汉漢汤湯汹洶沟溝沥瀝沦淪" +
            "沧滄沪滬泪淚泽澤洁潔洒灑浊濁济濟浏瀏浑渾浓濃涂塗涌湧涛濤涝澇涟漣" +
            "涡渦涣渙涤滌润潤涧澗涨漲涩澀渊淵渐漸渔漁渗滲温溫湾灣湿濕溃潰溅濺" +
            "滞滯满滿滤濾滥濫滨濱滩灘潜潛濒瀕灭滅灵靈灾災灿燦炉爐炖燉烂爛炼煉" +
            "炽熾烁爍烛燭烟煙烦煩烧燒烫燙热熱焕煥焖燜爷爺牵牽牺犧犹猶独獨狭狹" +
            "狮獅狱獄猎獵猪豬猫貓献獻玛瑪琐瑣瑶瑤莹瑩琼瓊画畫畅暢畴疇疗療疯瘋" +
            "痒癢痪瘓痴癡瘾癮瘫癱皱皺盐鹽监監盖蓋盗盜盘盤瞒瞞瞩矚矫矯矿礦砖磚" +
            "砚硯础礎硕碩碍礙碱鹼礼禮祸禍禅禪种種积積税稅稳穩穷窮窃竊窍竅窑窯" +
            "窜竄窝窩窥窺笔筆笋筍筑築筛篩筝箏筹籌简簡箫簫篮籃篱籬类類粮糧纠糾" +
            "红紅纤纖约約级級纪紀纬緯纱紗纲綱纳納纵縱纷紛纸紙纹紋纺紡纽紐组組" +
            "绅紳细細织織绊絆经經绒絨结結绕繞给給绚絢绞絞绢絹绣繡绩績绪緒绮綺" +
            "绯緋绰綽绳繩绵綿绷繃绸綢综綜绽綻绿綠缀綴缅緬缆纜缉緝缎緞缔締缕縷" +
            "缘緣缚縛缝縫缠纏缴繳罗羅罚罰罢罷翘翹耸聳耻恥职職聪聰肃肅肠腸肤膚" +
            "肾腎肿腫胀脹胁脅胆膽胜勝脉脈脏臟脑腦脓膿脱脫脸臉腊臘腻膩腾騰舰艦" +
            "舱艙艰艱艳豔芦蘆苏蘇苍蒼苇葦范範茧繭荡蕩荣榮药藥莺鶯莱萊莲蓮萝蘿" +
            "营營萧蕭萨薩葱蔥蓝藍蕴蘊虚虛虫蟲虽雖虾蝦蚁蟻蚀蝕蛮蠻蛰蟄蜕蛻蜡蠟" +
            "蝇蠅蝉蟬衬襯袄襖袜襪袭襲装裝裤褲见見规規觅覓视視觉覺誉譽计計讥譏" +
            "讨討让讓训訓议議讯訊记記讲講许許论論讼訟讽諷诀訣评評诅詛诈詐诉訴" +
            "诗詩诚誠话話诞誕诡詭详詳误誤诱誘诲誨说說诵誦诸諸诺諾诽誹课課谁誰" +
            "谅諒谈談谊誼谋謀谍諜谎謊谐諧谓謂谜謎谚諺谢謝谣謠谤謗谦謙谨謹谬謬" +
            "谭譚谱譜谴譴赞讚贝貝贞貞负負贡貢财財责責贤賢货貨贩販贪貪贫貧贬貶" +
            "购購贮貯贯貫贱賤贵貴贷貸贸貿贺賀贼賊贾賈贿賄赋賦赌賭赎贖赏賞赐賜" +
            "赔賠赖賴赘贅赚賺赛賽赠贈赢贏赶趕赵趙跃躍践踐踊踴踌躊踪蹤躯軀车車" +
            "轧軋轨軌轩軒转轉轮輪软軟轰轟轿轎较較辅輔辆輛辈輩辉輝辊輥辖轄辞辭" +
            "辩辯辫辮边邊辽遼达達迁遷迈邁运運远遠违違迟遲迹跡适適逊遜递遞逻邏" +
            "遗遺遥遙邓鄧邮郵邻鄰郑鄭酿釀释釋钉釘针針钓釣钙鈣钝鈍钞鈔钟鐘钠鈉" +
            "钢鋼钥鑰钦欽钧鈞钩鉤钮鈕钱錢钳鉗钻鑽铁鐵铃鈴铅鉛铜銅铝鋁铭銘铬鉻" +
            "银銀铸鑄铺鋪销銷锁鎖锅鍋锋鋒错錯锡錫锦錦镇鎮长長门門闪閃闯闖闰閏" +
            "闲閒闷悶闸閘闹鬧闺閨闻聞闽閩阀閥阁閣阔闊阳陽阴陰阵陣阶階际際陆陸" +
            "陈陳陕陝陨隕险險隐隱隶隸难難雏雛雾霧静靜韧韌韩韓韵韻顶頂顷頃须須" +
            "顽頑顾顧顿頓颁頒颂頌颅顱领領颇頗颈頸颊頰颗顆题題颜顏额額颠顛颤顫" +
            "飘飄飞飛饥饑饭飯饮飲饰飾饱飽饲飼饶饒饺餃饼餅饿餓馅餡馆館马馬驭馭" +
            "驰馳驱驅驳駁驴驢驶駛驻駐驼駝驾駕骂罵骄驕骆駱骇駭骏駿骑騎骗騙骚騷" +
            "骤驟鱼魚鲁魯鲜鮮鲸鯨鸟鳥鸡雞鸣鳴鸥鷗鸦鴉鸭鴨鸿鴻鸽鴿鹅鵝鹊鵲鹏鵬" +
            "鹤鶴鹰鷹麦麥黄黃齿齒龄齡龙龍龟龜"

    internal val simplifiedToTraditionalChars: Map<Char, Char> = buildMap(SIMPLIFIED_TO_TRADITIONAL_PAIRS.length / 2) {
        var i = 0
        while (i + 1 < SIMPLIFIED_TO_TRADITIONAL_PAIRS.length) {
            put(SIMPLIFIED_TO_TRADITIONAL_PAIRS[i], SIMPLIFIED_TO_TRADITIONAL_PAIRS[i + 1])
            i += 2
        }
    }

    /**
     * Resolves [PrismAppLanguage.System] using [locale]:
     * - `zh-Hant` script or `TW` / `HK` / `MO` region -> [PrismAppLanguage.ZhHant]
     * - `zh` -> [PrismAppLanguage.ZhHans]
     * - all other locales -> [PrismAppLanguage.En]
     */
    fun resolveSystemLanguage(locale: Locale = Locale.getDefault()): PrismAppLanguage {
        val language = locale.language.lowercase(Locale.ROOT)
        if (language != "zh") return PrismAppLanguage.En
        val script = locale.script.lowercase(Locale.ROOT)
        if (script == "hant") return PrismAppLanguage.ZhHant
        if (script == "hans") return PrismAppLanguage.ZhHans
        val country = locale.country.uppercase(Locale.ROOT)
        if (country == "TW" || country == "HK" || country == "MO") {
            return PrismAppLanguage.ZhHant
        }
        val tag = locale.toLanguageTag().lowercase(Locale.ROOT)
        if (tag.contains("-hant") || tag.endsWith("-tw") || tag.endsWith("-hk") || tag.endsWith("-mo")) {
            return PrismAppLanguage.ZhHant
        }
        return PrismAppLanguage.ZhHans
    }

    /** Resolves user language preference to a concrete non-System language. */
    fun resolveLanguage(
        preference: PrismAppLanguage,
        systemLocale: Locale = Locale.getDefault(),
    ): PrismAppLanguage = when (preference) {
        PrismAppLanguage.System -> resolveSystemLanguage(systemLocale)
        PrismAppLanguage.ZhHans -> PrismAppLanguage.ZhHans
        PrismAppLanguage.ZhHant -> PrismAppLanguage.ZhHant
        PrismAppLanguage.En -> PrismAppLanguage.En
    }

    /** Resolves a 2-way `(zh, en)` string pair for [language], auto-converting `zh` for `zh-Hant`. */
    fun translate(zh: String, en: String, language: PrismAppLanguage): String =
        when (resolveLanguage(language)) {
            PrismAppLanguage.ZhHans -> zh
            PrismAppLanguage.ZhHant -> toTraditionalChinese(zh)
            PrismAppLanguage.En -> en
            PrismAppLanguage.System -> zh
        }

    /** Resolves an explicit 3-way `(zhHans, zhHant, en)` string triple for [language]. */
    fun translate(
        zhHans: String,
        zhHant: String,
        en: String,
        language: PrismAppLanguage,
    ): String = when (resolveLanguage(language)) {
        PrismAppLanguage.ZhHans -> zhHans
        PrismAppLanguage.ZhHant -> zhHant
        PrismAppLanguage.En -> en
        PrismAppLanguage.System -> zhHans
    }

    /** Converts a Simplified Chinese string to Traditional Chinese only when [language] resolves to `zh-Hant`. */
    fun localizeZh(text: String, language: PrismAppLanguage): String =
        if (resolveLanguage(language) == PrismAppLanguage.ZhHant) toTraditionalChinese(text) else text

    /**
     * Converts Simplified Chinese UI copy to authentic HK/TW Traditional Chinese.
     * Uses a bounded thread-safe [ConcurrentHashMap] memo cache for O(1) Compose reads.
     */
    fun toTraditionalChinese(zh: String): String {
        if (zh.isEmpty() || zh.all { it.code < 128 }) return zh
        traditionalCache[zh]?.let { return it }

        val converted = convertUncached(zh)
        if (zh.length <= MAX_CACHED_LENGTH) {
            if (traditionalCache.size >= MAX_CACHE_ENTRIES) {
                traditionalCache.clear()
            }
            traditionalCache.putIfAbsent(zh, converted)
        }
        return converted
    }

    internal fun clearCacheForTests() {
        traditionalCache.clear()
    }

    internal fun cacheSizeForTests(): Int = traditionalCache.size

    private fun convertUncached(zh: String): String {
        val sb = StringBuilder(zh.length)
        var i = 0
        val n = zh.length
        while (i < n) {
            val ch = zh[i]
            val candidates = glossaryByFirstChar[ch]
            var matched: Pair<String, String>? = null
            if (candidates != null) {
                for (entry in candidates) {
                    if (zh.startsWith(entry.first, startIndex = i)) {
                        matched = entry
                        break
                    }
                }
            }
            if (matched != null) {
                sb.append(matched.second)
                i += matched.first.length
            } else {
                val mapped = simplifiedToTraditionalChars[ch]
                if (mapped != null) {
                    sb.append(mapped)
                } else if (ch in '\u4E00'..'\u9FFF') {
                    sb.append(transliterateSingleCjkFallback(ch))
                } else {
                    sb.append(ch)
                }
                i += 1
            }
        }
        return sb.toString()
    }

    private fun transliterateSingleCjkFallback(ch: Char): String {
        // Keep modern HK/TW forms of context-sensitive characters untouched by ICU single-char fallback.
        if (ch == '台' || ch == '里' || ch == '制' || ch == '志' || ch == '系' ||
            ch == '只' || ch == '面' || ch == '表' || ch == '回' || ch == '折' || ch == '曲'
        ) {
            return ch.toString()
        }
        val transliterator = icuSimplifiedToTraditional ?: return ch.toString()
        return try {
            transliterator.transliterate(ch.toString()).ifEmpty { ch.toString() }
        } catch (_: Throwable) {
            ch.toString()
        }
    }
}
