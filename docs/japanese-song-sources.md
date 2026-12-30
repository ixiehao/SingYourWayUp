# 日语歌曲资料与测试素材

更新于 2026 年 12 月 15 日。曲库数字沿用运营方公布的统计口径。歌词记录数、可检索曲目数和卡拉 OK 配信数各自反映不同的覆盖范围。

## 歌曲和版本索引

| 来源 | 公开规模与范围 | 项目用途 |
| --- | --- | --- |
| プチリリ / SyncPower | 约 420 万条歌词数据，截至 2026 年 10 月，含运营方、合作方和用户投稿 | 同步歌词与发行版查询。商业数据授权由运营方提供。 [统计公告](https://syncpower.jp/ja/news/2026/1027/1) · [授权合作案例](https://syncpower.jp/ja/news/2025/0219/1) |
| UtaTen | 2026 年 7 月运营公告称超过 40 万首 | 核对歌手、书写、假名与罗马字。 [运营方公告](https://prtimes.jp/main/html/rd/p/000000023.000027059.html) · [注音功能](https://utaten.com/specialArticle/index/3018) |
| 歌ネット / Page One | 超过 39.6 万首、约 4.15 万位艺人，截至 2026 年 9 月底 | 核对由歌词正文标出的特殊唱法，也可按曲名和歌手假名查找。 [运营方资料](https://www.pageone.co.jp/utanet/) · [服务条款](https://www.uta-net.com/info/kiyaku.html) |
| JOYSOUND | 超过 45 万首卡拉 OK 配信曲目，截至 2026 年 11 月，含多语种 | 按年代和类别选样，补充动画歌、流行歌及其他类型。 [运营方公告](https://xing.co.jp/archives/31023) · [曲库检索](https://www.joysound.com/web/search) |
| LIVE DAM WAO! | 超过 34 万首卡拉 OK 配信曲目，2025 年 3 月发布口径，含多语种 | 核对卡拉 OK 版本与曲库覆盖。 [官方曲库说明](https://www.clubdam.com/damlineup/livedam_wao/) |
| MusicBrainz、日本国会图书馆 | MusicBrainz 核心数据为 CC0，日本国会图书馆按数据集公布开放范围 | 用发行日期、唱片编号和录音关系区分原唱、翻唱与现场版。逐项核对开放范围。 [MusicBrainz 数据许可](https://musicbrainz.org/doc/About/Data_License) · [国会图书馆开放数据](https://www.ndl.go.jp/dlib/standards/opendataset) |

榜单可用来抽选不同年代、动画和当代流行作品。将曲名、艺人、版本和证据链接记入复核记录。购买或授权接入资料时，按来源确认文本、音频和时间标记的使用范围。 [Billboard JAPAN 年榜](https://www.billboard-japan.com/charts/year_end) · [JOYSOUND 各类别年榜](https://xing.co.jp/archives/31023)

## 唱法核对来源

导入歌曲时，歌词里明确标出的唱法（`漢字《かな》`、`漢字(かな)` 或 `〔漢字｜かな〕`）优先于自动注音；自动注音只依据 JMdict 读音、通用活用与接续规则。项目不再把具体商业歌曲的歌词片段写入规则表或测试素材。

核对曲目版本和唱法时，按上表的曲库、歌词服务与开放数据来源确认写作、假名、罗马字和生产署名，并把证据链接留在个人的核对记录中，不把商业歌词正文复制进本项目。[注音纠错规范](alignment.md#注音纠错规范)

## 测试素材

| 资源 | 可用于 | 本轮状态及许可 |
| --- | --- | --- |
| 《さくらさくら》 | 导入同名音频和 SRT、预览七句、显示歌词里的日语注音与罗马字 | 音频及字幕已存本地素材库。录音 CC BY-SA 3.0，字幕 CC BY-SA 4.0，具体署名随素材保存。字幕时间为公开参考。 [录音](https://commons.wikimedia.org/wiki/File:Sakura_Sakura.song.ogg) · [字幕](https://commons.wikimedia.org/wiki/TimedText:Sakura_Sakura.song.ogg.ja.srt) |
| 《かごめかごめ》 | 导入同名音频和无时间码的六句 TXT，从原录音估计句界 | 音频及纯文本歌词已存本地素材库。录音 CC BY-SA 3.0，字幕改编 CC BY-SA 4.0。 [录音](https://commons.wikimedia.org/wiki/File:Kagome_Kagome.song.ogg) · [分行参考](https://commons.wikimedia.org/wiki/TimedText:Kagome_Kagome.song.ogg.ja.srt) |
| PJS | 100 首原创短曲及对应朗读，配音素时间、乐谱和 MIDI，适合作为发音及句界实验样本 | 已核对来源。发布者标注 CC BY-SA 4.0，另有第三方人工复标版可用于交叉复核。 [原始语料](https://sites.google.com/site/shinnosuketakamichi/research-topics/pjs_corpus) · [人工复标](https://github.com/UtaUtaUtau/pjs-manual-labels) |
| RWC Music Database v2 | 流行子集有 80 首原创日语歌和 20 首英文歌，适合普通混音的非商业评测 | 已核对来源。录音与维护版标注发布为 CC BY-NC 4.0。精确的句界仍需独立标注。 [曲库介绍](https://staff.aist.go.jp/m.goto/RWC-MDB/rwc-mdb-p.html) · [录音许可](https://zenodo.org/records/18656623) · [标注](https://github.com/rwc-music/rwc-annotations) |
| IdolSongsJp | 15 首原创 J-pop，提供混音、多位歌手录音、歌词及假名，可核对同词不同唱法 | 已核对来源。按专用许可用于非商业学术研究或非商业娱乐。商业产品集成及衍生歌曲分发需另行许可。 [数据说明](https://huggingface.co/datasets/imprt/idol-songs-jp/blob/main/README.md) · [许可](https://huggingface.co/datasets/imprt/idol-songs-jp/blob/main/LICENSE.md) |
