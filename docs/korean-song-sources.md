# 韩语歌曲资料与注音

更新于 2026 年 12 月 15 日。曲库索引可用于选样、核对发行版和定位歌词。音乐平台的总收录量包含其他语言，卡拉 OK 曲号和流媒体录音标识各有自己的统计口径。

## 曲库与采样入口

| 来源 | 公开范围 | 项目用途 |
| --- | --- | --- |
| Bugs / 벅스 | 运营方展示约 7,400 万首全球曲目，页面数字会更新。 | 按录音核对曲名、歌手、专辑、发行日期、词曲署名和少量原词上下文。 [运营方曲库页](https://music.bugs.co.kr/event/promotion/10million) |
| Melon / 멜론 | 韩国国内和跨语种发行，提供年度榜单，也可查抒情、说唱、摇滚、民谣等曲风的月榜。 | 抽选不同年代和曲风，核对正式发行信息。 [分类月榜](https://www.melon.com/chart/month/) · [2025 年榜解读](https://www.melon.com/musicstory/detail.htm?mstorySeq=16681) |
| TJ Media / TJ미디어 | 运营方 2025 年 3 月公布约 7 万首伴奏曲，含语言和版本分类。 | 查曲号与练唱热度，选取流行、抒情、影视歌曲和不同年代的长期热门曲。 [配信说明](https://www.tjmedia.com/story/story_view?idx=11) · [榜单](https://tjmedia.com/chart/top100) |
| KY Entertainment / 금영 | 运营方提供曲号和伴奏检索，产品覆盖新歌和不同类别的曲库。 | 用第二个卡拉 OK 来源核对曲名、演唱者和在用伴奏版本。 [官方检索指引](https://www.kyentertainment.kr/bbs/board.php?bo_table=faq&wr_id=221) |
| Circle Chart / 써클차트 | 提供全球 K-pop、韩国数字流通、实体专辑和练歌房等榜单。 | 为当前 K-pop 和经典练唱曲分别选样。 [榜单](https://circlechart.kr/) · [统计口径](https://circlechart.kr/page_community/faq.circle) |
| KOMCA、韩国著作权委员会 | KOMCA 可查管理作品与创作者，공유마당 按单件标明可用的开放或公有领域素材。 | 核对作品与录音各自的权利范围。选用音频时保留具体版本、署名和许可。 [KOMCA 查询说明](https://www.komca.or.kr/CTLJSP?EVENTID=info_05_list&MENUID=1000005023005&SYSID=PATHFINDER&S_PAGENUMBER=1&S_ROWS=10) · [공유마당](https://gongu.copyright.or.kr/gongu/main/contents.do?menuNo=200046) |

## 读音用例

以下读音按韩国国立国语院的发音规则与词典核对标准读法，词例均为常见普通词或通用词尾，不取自具体商业歌词。歌手的拖腔、方言、变体和跨词连读需要按对应录音另行核对。 [标准发音法](https://www.korean.go.kr/front/page/pageView.do?mn_id=95&page_id=P000097) · [韩国语基础词典](https://krdict.korean.go.kr/kor/dicMarinerSearch/search) · [词典授权及 API](https://krdict.korean.go.kr/kor/openApi/openApiRegister)

`싶다` → `siptta`，`떨어져요` → `tteoreojeoyo`，`지울게` → `jiulkke`，`반딧불` → `bandippureul`，`보낼게요` → `bonaelkkeyo`，`띄울게요` → `ttiulkkeyo`，`꽃잎` → `kkonnip`，`꽃이` → `kkochi`，`먹고` → `meokkko`，`기다릴게` → `gidarilkke`，`한여름` → `hannyeoreum`

## 程序采用的读法

- 已内置 8 个复合词和 9 个带承诺词尾的常见词形。复合词带助词时继续按连音规则处理。`반딧불` 采用词典列出的首个读法 `[반디뿔]`。承诺语尾按核对过的词形处理，普通 `길게` 和 `알게` 保留对应的平音。 [内置读法](../Sources/SingYourWayUpCore/KoreanLyricReadings.swift) · [꽃잎](https://krdict.korean.go.kr/kor/dicSearch/SearchView?ParaWordNo=38273) · [풀잎](https://krdict.korean.go.kr/kor/dicSearch/SearchView?ParaWordNo=83648) · [솔잎](https://www.korean.go.kr/common/download.do?c_file_name=94f3dbab-ed26-469f-b3d8-743c88e37a32_0.pdf&file_path=etcData&o_file_name=%EB%B0%94%EB%A5%B8+%EA%B5%AD%EC%96%B4+%EC%83%9D%ED%99%9C-%EA%B5%90%EC%82%AC+%EC%A7%81%EB%AC%B4%EC%97%B0%EC%88%98%EA%B5%90%EC%9E%AC.pdf#page=152) · [나뭇잎](https://www.korean.go.kr/front/onlineQna/onlineQnaView.do?mn_id=261&pageIndex=1&qna_seq=335182) · [깻잎](https://www.korean.go.kr/front/onlineQna/onlineQnaView.do?mn_id=216&pageIndex=1&qna_seq=328557) · [반딧불](https://krdict.korean.go.kr/kor/dicSearch/SearchView?ParaWordNo=56884) · [한여름](https://m.korean.go.kr/nkview/nknews/200307/60_5.html) · [늦여름](https://krdict.korean.go.kr/kor/dicSearch/SearchView?ParaWordNo=90468) · [承诺词尾](https://korean.go.kr/front/onlineQna/onlineQnaView.do?mn_id=98&pageIndex=1&qna_seq=325075)
- 跟唱提示使用修订罗马字的字母对应，同时标出能听见的紧音和部分元音变化。保留歌词原文、标点、换行与混唱语言。韩语提示在显示时本地生成，导出及重新导入 LRC 后根据原文重新计算。 [罗马字标注实现](../Sources/SingYourWayUpCore/KoreanRomanization.swift) · [标准罗马字规范](https://www.korean.go.kr/front/page/pageView.do?mn_id=96&page_id=P000150) · [元音规则](https://www.korean.go.kr/front/page/pageView.do?mn_id=95&page_id=P000098) · [겹받침 `ㅄ` 发音](https://krdict.korean.go.kr/eng/dicSearch/SearchView?ParaNationCode=6&ParaWordNo=89917&nationCode=6)
- 新增读法须核对词形和来源。回归用例覆盖发音、适用范围、对照词、Unicode 分解形式、韩日英混唱与 LRC 往返。 [韩语注音测试](../Tests/SingYourWayUpCoreTests/KoreanRomanizationTests.swift) · [歌词入口与 LRC 测试](../Tests/SingYourWayUpCoreTests/LyricPronunciationTests.swift)
