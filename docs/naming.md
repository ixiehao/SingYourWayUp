# 名称与升级兼容

工程和当前构建产物统一使用 SingYourWayUp：

| 对象 | 当前名称 |
| --- | --- |
| Swift Package、可执行模块与产品 | `SingYourWayUp` |
| 核心模块与源码目录 | `SingYourWayUpCore`、`Sources/SingYourWayUpCore/` |
| 测试模块与目录 | `SingYourWayUpCoreTests`、`Tests/SingYourWayUpCoreTests/` |
| 应用、入口、图标 | `SingYourWayUp.app`、`SingYourWayUpApp.swift`、`SingYourWayUp.icns` |
| 配置环境变量 | `SINGYOURWAYUP_*` |
| 生成的歌词签名 | `[singyourwayup:1:…]` |

普通业务概念 `Phrase` 表示“练习句”，不是旧品牌；保留其类型和歌词字段，避免更改数据格式。UI 通用组件改为 `PracticeButtonStyle` 与 `PracticePopUp`。

以下旧字符串仅用于升级兼容，不用于工程命名：

- `dev.phrasesing.app` 是 macOS 应用标识，保留以延续已有偏好、权限和系统应用身份。
- 已有 `~/Library/Application Support/PhraseSing/` 数据继续原地读取，不重命名、不复制或覆盖用户库；新安装使用 `SingYourWayUp/`。新目录没有曲库而旧目录有曲库时优先旧库。两边都有库时使用新库；可用 `SINGYOURWAYUP_DATA_DIR` 明确指定。
- `PHRASESING_*` 环境变量由兼容入口读取，新变量优先（包括显式空值）。源码、脚本和文档中的新配置统一用新前缀。
- 旧 `[phrasesing:1:…]` 歌词签名继续校验原录音和内容摘要；新写入使用新签名。旧文件不会因为项目改名而失效。
- 既有 Sketch 设计归档的图层名与基准测试互斥锁名称保留在脚本兼容模块中，以便读取原设计、与旧版测试进程互斥。

兼容常量集中在 `Sources/SingYourWayUpCore/ApplicationIdentity.swift`、`scripts/legacy_compat.py` 与 `scripts/legacy-environment.sh`；系统应用标识位于 `Resources/Info.plist`。历史包、验包记录和用户文件不批量替换文字。
