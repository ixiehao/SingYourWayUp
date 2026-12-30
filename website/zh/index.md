# 歌王练成记 — 一句一句，唱会任何歌。

> 一款免费的 Mac 逐句练唱应用：导入自己的音频和歌词，在本机自动对齐，再逐句循环、放慢、换调，直到能把这一句唱下来。

<https://ixiehao.github.io/SingYourWayUp/zh/>

歌王练成记（Sing Your Way Up）是一款免费、MIT 许可的 macOS 逐句练唱应用。识别、对齐和播放都在本机完成：不需要账号，不上传，也不提供音乐下载。

## 使用流程

1. **导入自己的歌**：放入音频和你已有的歌词——带时间码的 LRC，或纯文本 TXT、Markdown、SRT、VTT。带时间码的歌词导入后就能直接练。
2. **在 Mac 上对齐**：自动校准用 Whisper 在本机听辨演唱，可选先分离人声，并记录每个句界的把握程度；混音太满的地方可以自己动手改。
3. **一句一句唱**：单句播放或循环，放慢速度，留出空档跟唱，再换到能唱上去的调；唱过这一句，再进入下一句。

## 功能一览

- **一句反复**：把选中的句子循环起来，中间留足跟唱的时间；用 ⌘↑ 和 ⌘↓ 逐句前进。
- **本机自动校准**：Whisper 在本机识别演唱（约 190 MB）；混音太满时，可选的人声分离模型 Spleeter 会先把人声分出来（约 39 MB）。两者都只在需要时于应用内下载。
- **外语歌词的读音**：日语歌词上方标注假名，日语和韩语歌词下方标注罗马字，粤语歌词标注带声调的粤拼。
- **唱得上去的调**：把这一句移到你唱得上去的调；应用会显示这一句的音域跨了几个半音，以及已经替你降了多少。
- **可以自己改的校准**：每个句界都画在波形上——拖动、拆分、合并，查看把握程度，先预览再应用，也可以保留原来的时间。
- **曲库留在本机**：歌曲、时间码和练习进度保存在本机曲库。歌词搜索是唯一联网操作，只在主动搜索时向 LRCLIB 发送查询。

## 导入

- 音频：MP3、FLAC、M4A/AAC 直接播放；WAV、AIFF、CAF 原样打开；WMA、APE 通过可选的导入组件支持；NCM 导入不随应用提供。
- 歌词：带时间码的 LRC 打开即可练习；TXT、Markdown、SRT、VTT 由本机 Whisper 模型对齐；双语 LRC 会在每句原文下方显示译文。
- 文本解码支持 UTF-8、GB18030、Shift JIS 和 EUC-KR。

## 练习

- 快捷键：⌘O 添加歌曲，⇧⌘O 打开歌词，空格 播放 / 暂停，⌘↩ 这一句过关，⌘↑/⌘↓ 上一句/下一句，⌘L 循环这一句，⌘E 编辑歌词，⇧⌘E 重新校准这一句，⌥⌘Z 撤销合并。
- 每首歌都会自动标注小白、达人或歌王，仅依据原速下的唱词速度、单句长度、句间停顿和歌词重复程度估算。

## 安装与要求

- Apple 芯片 Mac（arm64），macOS 14 Sonoma 或更高版本。
- 需要自备音频与歌词；应用不附带音乐。
- 0.1.49 正式发布版使用 Developer ID 签名，并已通过 Apple 公证。将应用拖入「应用程序」完成安装。
- 正式发布版 v0.1.49 Swift 测试共 366 项，跳过 37 项，失败 0 项；包含未发布修复的源码 Swift 测试共 383 项，跳过 37 项，失败 0 项。
- 本机组件（读音词典、约 190 MB 的 Whisper small-q5_1 模型、约 39 MB 的 Spleeter 2stems 模型，MIT）在「设置 → 本机组件」中按需安装。

## 下载与源码

- [下载最新正式发布版](https://github.com/ixiehao/SingYourWayUp/releases/latest)
- [源码](https://github.com/ixiehao/SingYourWayUp)——MIT 许可；第三方组件与模型许可列于 NOTICE。
- [Yomigoyomi](https://ixiehao.github.io/Yomigoyomi/)：同一开发者的日语学习应用。

## 其他语言

- [English](https://ixiehao.github.io/SingYourWayUp/index.md)
- [日本語](https://ixiehao.github.io/SingYourWayUp/ja/index.md)
- [한국어](https://ixiehao.github.io/SingYourWayUp/ko/index.md)
