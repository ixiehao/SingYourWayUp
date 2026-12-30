# Sing Your Way Up（歌王练成记）维护

- [项目简介](../README.md)
- [完整使用指南](guide.zh-CN.md)
- [引擎、验证和实验](alignment.md)
- [注音纠错规范](alignment.md#注音纠错规范)
- [日语歌曲资料与测试素材](japanese-song-sources.md)
- [韩语歌曲资料与注音](korean-song-sources.md)
- [本机歌词校准回归](local-lyrics-benchmark.md)
- [GitHub 远端与发布准备](RELEASING.md)
- [官网维护](WEBSITE.md)
- [名称与升级兼容](naming.md)
- [第三方许可文件](../Resources/Licenses)

## 工程

- 应用名按界面语言从 `InfoPlist.strings` 读取：简体中文为「歌王练成记」，英文、日文和韩文为「Sing Your Way Up」。关于窗口的英文副标题为「Practice one line at a time.」，各语言分别本地化；应用标识和数据目录沿用原值。
- Swift Package、可执行产品、应用包、入口和图标统一为 `SingYourWayUp`；核心模块是 `SingYourWayUpCore`，测试目标为 `SingYourWayUpCoreTests`。旧数据与系统标识的兼容边界见[名称约定](naming.md)。
- `SingYourWayUpCore` 保存源歌词、练习句、会话和时轴，并实现格式解析、顺序文字匹配与音高估计。App 通过 SwiftUI 和 AppKit 提供系统窗口及文件面板。
- `AudioTransport` 用 AVAudioEngine、AVAudioPlayerNode、AVAudioUnitTimePitch 构建音频图。短句无停顿的无限循环用 PCM 帧缓冲，其余循环以同一播放器的采样时钟安排下一次播放。等待时音频节点继续运行。相邻句的播放余量只分配一次。
- `LocalAnalysis` 用系统解码器生成短窗口，子进程只读本机模型。纯文本要有可用的演唱匹配才保存校准结果。歌曲最后一句只裁剪原录音确认为数字静音的多余片段，保留手调句界。原曲与人声的逐句复核由单一调度分配到其中一路，句界相近时优先保留明显更强的人声匹配证据，一次校准内相同窗口的 WAV 摘要与活动区复用，命中识别缓存时不再重复解码和计算指纹。人声分离失败时，使用已得到的原曲匹配结果完成延后的逐句复核，保证与未安装人声模型时的原曲校准路径一致。
- `LRCPracticeLines` 的署名过滤适用于未校准的 LRC、TXT、SRT/VTT 和 Markdown 歌词：除制作署名、演唱者提示和版权声明外，冒号后为 5–16 位数字账号的行（如「示例用户：000000000」）或标签含微信、公众号、QQ、微博、邮箱等联系词且值不超过 24 字的行不再进入练习。`TimedLyricCalibration.suggestsVersionMismatch` 在某首自动句没有任何一句被录音确认、且过半自动句仍沿用原歌词时间时，单曲校准和批量报告会提示核对音频与歌词版本；歌词版式版本升到 7，旧歌打开时自动按新规则迁移（手调句保留）。
- `LyricImport.removeLegacyRichLRCMetadata` 清除旧版 rich LRC 署名行后，若 `lyrics.lines` 和 `song.phrases` 均为空会移除空歌词文档；`PracticeModel.discoverLyrics` 遇到 `LyricError.empty` 的邻近歌词文件时跳过，不当作候选反复报错。`LyricAligner` 的辅助匹配（`matchedOnset`、`matchedEnding`、`matchedJoin`、`supportsOnset`、`openingTime`、`chantedTail`）增加 `homophones` 参数，只在原字词未命中时用 `syllableKey` 回退；`LocalAnalysis` 对中文/混唱开启，重复尾句保持专用路径。
- `SpleeterSpectrogram` 用 vDSP 做频谱变换、掩码反变换和重叠叠加，掩码推理交给 Core ML。改动这条路径后用夹具基准核对 40 句句界是否与原实现一致，并比对分离音频（本机上原实现与新实现有 1.4% 的采样点相差 1 个 16 位量化单位）。同一夹具请求下，15.6 秒音频的分离阶段耗时在本机从 3.54 秒降到 1.03 秒。
- `PitchFeedback` 使用约 38–40 ms 窗口。应用把采样时钟映射到原媒体时间，支持延迟修正。参考可信度不足时省略数值比较。参考音高按 `vocalReferenceURL` 优先读取，并与换调同步平移 `pow(2, transpose/12)`。比较只保留置信度足够、时间差不超过 70 ms 的匹配帧，且要求至少 10 帧、6 个独立时间点、跨度 0.40 秒；结论给出偏低／偏高／接近的动作短句，长句按时间聚成最多 3 段「第 N 段偏低」，并注明是整句平均。不满足条件时只说「可比较的片段太少」。
- `PracticeModel` 驱动逐句练习：等待时长由 `Practice.repeatGap(forPlayed:lyric:)` 取按倍速重播实际播放段（含句前留白与句尾余量）与按原速唱完歌词两者中较长者（至少 1 秒），`turnStage` 把等待分成吸气、唱、收住尾音三段。逐句状态、难句标记、换气点、逐句记录和今日计时都是曲库里的可选字段，旧 `Library.json` 缺这些键仍可读。循环计时只在逐句播放选中的句子时累计，每次刷新最多计 2 秒，每进入一次等待重播记 1 遍，切句或暂停归零。参考音高、音域建议和换气点在后台读取，回主线程校验句子未变后再写入。「学习过关」由 `tracksPhrasePass` 偏好控制，默认关闭：关闭时模型忽略逐句在练/已过关轮换、过关标记和未过关筛选，抽句从全部可播句里随机选；在「设置 → 练唱」开启后，抽句优先从还没过关的可播句里随机选（全部过关时回到全部可播句），可播句少于 3 条时改为在全部可播句里抽，且不记录命中率。关闭开关不会删除已保存的逐句状态。
- 逐句练习的辅助面板遵循「有证据才显示」：参考帧不足句长 40% 不给音域，换气点需要词间隔、低声区能量和句内音高至少两路证据一致，导音在没有足够参考音高时置灰。等待期间只采能量不取音高，句尾覆盖不足时给中性的「唱到约 N%」，不推断气短。
- `LyricPronunciationView` 显示日语假名和罗马字、韩语罗马字，以及带声调数字的粤拼。`LyricSpeech` 使用 macOS 对应语种的系统语音。恢复原唱、切句和调整播放头时停止朗读。
- 本地会话用原子写入，音频引用用完整文件 SHA-256 重新关联。开发应用未启用 App Sandbox。可用 `SINGYOURWAYUP_DATA_DIR` 指向隔离会话根目录。需要解码的格式（NCM、WMA、APE 及伪装成 MP3 的 MP4）在 `DecodedAudio/<指纹>/audio.*` 保存解码副本，未发布的源码版本启动时按最近使用淘汰孤儿条目及能够重建的旧副本，默认目标上限 1 GiB，可用 `SINGYOURWAYUP_DECODED_CACHE_LIMIT_MB` 覆盖。只有原文件内容 SHA-256 仍与歌曲指纹一致、所需解码助手可用时才淘汰已收录曲目的副本；当前曲目、无法重建的副本和符号链接根目录都受保护。曲库损坏或缺失时先保留缓存，并在曲库内持久记录孤儿副本保护状态，该配置后续启动均保留未关联条目，待人工确认处理。正常打开或校准已有缓存时刷新最近使用时间。独立依赖按版本写入 `Dependencies/1/core`（词典和对齐程序）与 `Dependencies/1/Spleeter2StemsVocalMask-F1536-fp16.mlmodelc`（人声模型）。下载固定版本并校验 SHA-256；人声模型在交给 Core ML 加载前还会逐个核对固定尺寸与 SHA-256，损坏的架构文件不会进入解析，分离改按失败回退到原曲，加载后再由 Core ML 检查输入输出形状；安装时保留旧版本直到新版本就绪。
- 打开或在暂停时重新选择已校准歌曲，会读取对应录音的同名签名 LRC。时间和待复核标记随文件更新，保留曲库中的原词、注音和进度。若上次写入失败，确认磁盘文件仍为原版本后会自动重试。移动歌曲后发现目录中有不同版本时，保留两份记录并提示。

## macOS 控件

- `PracticeButtonStyle.swift` 统一常规按钮、下拉触发框和短输入框。控件高 34 pt，文字 13 pt Medium，圆角 8 pt，常规左右留白 12 pt。图标按钮为 34 × 34 pt，试听并排按钮使用 8 pt 左右留白。文字动作的宽度随译文伸缩。
- 练唱右栏先显示当前句和播放按钮，其下的等宽「上一句」「下一句」切换到相邻可播放句并开始播放；再下方为「跟读发音」和「修改歌词」，分别打开朗读面板和当前句的校准编辑。学习过关开启时另显示过关按钮。音准及速度、循环、换调、导音参数位于下方，参数以两列显示；重复与留白位于「更多」。校准界面提供波形、句界及歌词编辑工具。设置语言下拉宽 168 pt，校准语言下拉宽 224 pt。窄窗口的歌词工具栏使用紧凑布局，并保留操作的辅助功能名称。
- 歌词行右键菜单依次提供「拆分这句」「与上一句合并」「与下一句合并」「句子语言」，分隔线后是「标为难句」或「取消难句标记」。合并前按演唱顺序显示两句供确认。第一行无法向上合并，最后一行无法向下合并。
- 发音练习从右栏「跟读发音」打开，标题右侧提供整句朗读链接。假名、原文及罗马字在每行对齐。可朗读的词段在悬停、聚焦或朗读时显示状态，长句按词段换行。听唱提示由音频的实际播放及循环等待状态驱动。
- 歌词上方的「显示辅助 → 显示粤拼」同时控制歌词行下方的粤拼和右栏粤语发音练习。遇到明显的粤语用字时自动开启。粤拼通过离线字词表按词组优先匹配，曲库保存每首歌的手动选择。粤拼在界面生成，歌词原文仍以原格式保存。
- 尺寸参考 ezNTFS 的 `ConsoleButtonStyle`。下拉触发器采用澄闻的原生 `NSPopUpButton` 方式，留白参考 Yomigoyomi。图标使用 `Resources/Tabler` 中固定版本的 `chevron-down`。
- 操作图标使用 Tabler Icons Outline 3.58.0，安装包随附 MIT 许可。检查资源时对照官方发布归档，确认包内图标均被界面使用。
- 曲库难度标签依次使用 Tabler 的 `headphones`、`microphone-2`、`crown`。无歌词页提供在线搜索、打开本地歌词和试听原曲，页首使用 `file-text`。
- 曲库底部同排显示难度级别说明和批量校准链接。播放栏的逐句／全曲切换使用系统大尺寸分段控件，麦克风按钮为 38 × 38 pt，图标为 20 pt。
- 中文、英文、日文和韩文共用设置中的语言偏好。校准和安装进度保留文案键与参数，显示时按当前语言翻译。更改提示或错误文案后运行 `python3 scripts/check-localizations.py`，自动核对四语资源的键集合、重复键、非空翻译及 `%@`／`%lld` 参数类型和位置；含占位符的原文键也用于核对参数签名。值为格式串，字面百分号放入 `%@` 参数（曾实测直接写百分号导致「约 78，」），再在实际界面核对显示。新增格式类型时同步更新检查器和负例（`python3 -B scripts/test-check-localizations.py`）。
- 在应用名称菜单可查看「关于」与「许可与致谢」，「帮助」提供「检查依赖」和「隐私与权限」。

## 更新渠道

- 「设置 → 版本与更新」读取当前 App 的版本和构建号。本地预览包没有公开更新源，点击时会提示从原交付渠道获取更新。
- 正式发布后，构建时可用 `SINGYOURWAYUP_RELEASE_REPOSITORY=owner/repository` 配置已确认的公开 GitHub 仓库。配置后「帮助」提供同一个「检查更新」动作。应用在用户点击时请求最新正式 Release，发现更高版本后提供该仓库的发布页。

## 品牌资源

最终标志以既有设计归档的可编辑 Sketch 源文件为准；源文件保留历史名称，导出脚本同时接受历史图层组和新名称。有安装 Sketch 的 Mac 可运行 `./scripts/make-brand.sh /绝对路径/SingYourWayUp-Logo-Editable.sketch` 重新导出。曲库标题和欢迎页复用带紫色圆角底板的应用图标。欢迎页从宽窗口的左右布局切换到窄窗口的上下布局，导入按钮和拖放共用现有文件导入流程。导出的资源存入 `Resources/`，常规构建可直接使用。

## 验证命令

```sh
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/module-cache"
export CLANG_MODULE_CACHE_PATH="$PWD/.build/module-cache"
mkdir -p "$SWIFTPM_MODULECACHE_OVERRIDE"
swift test --disable-sandbox --manifest-cache local
```



连同本地推理测试运行时设置 `SINGYOURWAYUP_QA_FIXTURES`、`SINGYOURWAYUP_MODEL` 和 `SINGYOURWAYUP_WHISPER`。用 `python3 scripts/make-test-material.py` 生成测试夹具，需要已安装的 macOS 四语语音和 FFmpeg。此夹具是原创文本的合成朗读，部分片段混入合成伴奏。同一台机器、空识别缓存下串行跑完 11 个夹具（40 句）的耗时用于前后对照：本轮把分离阶段向量化后从 55.2 秒降到 31.8 秒。模型对照用 `scripts/compare-qwen.py`。Mac 系统音频输出、Metal 性能和实际麦克风权限在桌面会话测量。
