# 本机歌词校准回归

从仓库根目录使用 Python 3.10 或更新版本运行 `scripts/benchmark-local-lyrics.py`。只扫描用户授权的本机目录。命令默认把报告写入 `.build/lyrics-benchmark/benchmark-*/report.json`。

## 检查输入

```sh
python3 scripts/benchmark-local-lyrics.py inventory --audio-dir /path/to/test-audio --recursive
```

默认按与 App 相同的优先顺序寻找同目录、同名的 LRC、TXT、SRT、VTT、MD 或 MARKDOWN。用 `--lyric-extension txt` 等选项测试指定导入格式。用 `--audio-extension wav`、`--audio-extension mp3` 选择音频格式。全曲只含显式纯音乐占位符时跳过。录音与歌词均有相同完整文件 SHA-256 时，重复项目只测一次。不同录音共用同一份无签名歌词会报告冲突。已签名 LRC 只会和签名一致的录音配对。

默认报告使用曲目编号。用 `--show-files` 可以在本机报告查看相对路径及音频 SHA-256。音频根目录与输出目录必须分开。

## 运行真实对齐

先按 [维护文档](README.md) 构建 App 和 XCTest。用以下命令构建测试包，路径中的架构和配置以本机产物为准。

```sh
swift build --build-tests --disable-sandbox --manifest-cache local
find .build \( -name SingYourWayUpPackageTests.xctest -o -name SingYourWayUpCoreTests.xctest \)
```

```sh
python3 scripts/benchmark-local-lyrics.py run \
  --audio-dir /path/to/test-audio \
  --test-bundle /path/to/the/test-bundle.xctest \
  --app .build/SingYourWayUp.app
```

脚本逐首调用现有生产 XCTest，在单独的曲库和音频副本上走导入、自动校准、自动保存路径。默认跑原混音。要测和 App 相同的人声分离路线，显式加 `--vocal-model "$HOME/Library/Application Support/SingYourWayUp/Dependencies/1/Spleeter2StemsVocalMask-F1536-fp16.mlmodelc"`。Whisper 模型默认用 App 已下载的本机权重，可以用 `--model` 指定已下载文件。脚本从指定的 App 读取随包助手，也接受现有的 `SINGYOURWAYUP_WHISPER` 等环境变量。运行中不会下载模型。

临时测试资料默认在每曲结束后清除。用 `--keep-work` 保留隔离 `Library.json`、测试日志和媒体副本，以便诊断。原音频、原歌词和真实 App 曲库都只作为独立输入。带 `--show-files` 或 `--keep-work` 的产物适合本机检查。

## 比对句首和句尾

准备独立真值目录并通过 `--truth-dir` 传入。真值文件名采用音频相对路径加 `.json`。例如音频为 `Set/Example.wav`，真值文件应为 `Set/Example.wav.json`。录音 SHA-256 可从输入检查的本机报告获得。以下为原创示例，起点和终点单位都是秒。

```json
{
  "audioSHA256": "<完整音频文件的 SHA-256>",
  "phrases": [
    {"text": "A silver lantern lights the shore", "start": 1.1, "end": 3.8},
    {"text": "We hear the distant ocean roar", "start": 4.9, "end": 7.2}
  ]
}
```

没有 `line` 时，按原文顺序匹配全曲参考。比较会忽略标点、空白、分组注音和大小写。只核查若干行或遇到多次重复副歌时，在真值的每一行写出从 1 开始的 App 行号 `line`，并保留对应正文，避免同句错配到另一次副歌。手工核定的时间可独立保存，避免把待测 LRC 的时间当成答案。

真实录音的回归用例可以在参考 JSON 增加 `lyricSHA256`，固定待导入的原始歌词版本。提供此字段时，使用后来校准的 LRC 会判为输入不匹配。基准报告会列出每个受检句的实际起止、参考起止及有符号误差。

已留存的隔离曲库可以直接评分，无需再次调用模型。

```sh
python3 scripts/benchmark-local-lyrics.py score \
  --audio-dir /path/to/test-audio \
  --profiles /path/to/isolated/Library.json \
  --truth-dir /path/to/verified-timing --require-truth
```

报告包含有效句界覆盖率、超过 10 毫秒的相邻重叠、低置信度及待复核标记，以及有真值时的首句有符号误差和全曲起点、终点的平均绝对误差、第 95 百分位与最大误差。默认允许句首误差 0.40 秒、句尾误差 0.50 秒。没有真值的项目只报告结构检查，状态为 `checked-without-truth`。录音签名冲突、超出容差、重叠或漏标均使命令返回 1。全部项目都跳过时，`run` 与 `score` 也返回 1。
