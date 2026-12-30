# 离线维护检查工具

`scripts/maintenance-check.py` 使用 Python 3 标准库读取已有测试日志、项目公开文案、安装包摘要和证据清单，输出 JSON 与退出状态。无需网络或额外依赖。

## 复核现有验证结果

从项目根目录运行（路径按实际归档位置填写）：

```sh
python3 scripts/maintenance-check.py review \
  --release-version 0.1.49 --release-tests 366/37/0 \
  --swift-log /path/to/main-swift-test.log \
  --packaging-log /path/to/package-test.log \
  --release-dmg /path/to/SingYourWayUp-0.1.49-Mac-AppleSilicon-Notarized.dmg \
  --candidate-dmg /path/to/SingYourWayUp-0.1.50-Mac-AppleSilicon-Notarized.dmg \
  --candidate-ref 2749259 \
  --manifest /path/to/证据SHA256清单.json
```

- `--release-tests` 是已验证的正式版历史总数 / 跳过 / 失败，源代码计数从本次完整 XCTest 日志解析。检查总表与每个用例的开始、完成状态一致，打包回归从实际 unittest 日志解析；部分日志、多轮拼接及非零、重复、失败或不完整 Swift Testing 结果会报错。
- 同时核对中英文 README、四语 HTML 可见文案、四语 Markdown 镜像、llms.txt 的正式版与源码计数、完整版本号，以及 HTML 中 JSON-LD `SoftwareApplication` 的 `softwareVersion` 和 README 的打包回归数量。文案采用当前项目的四语计数格式。格式发生变化时相应更新检查器及负例。
- 安装包参数可选，验证指定文件名、同名 `.sha256` 中的文件名与文件摘要。候选包版本取工作树中的 `Resources/Info.plist`；`--candidate-ref` 额外比较本地候选提交与 HEAD 的已提交源码树，并报告工作树是否干净。
- `--manifest` 可重复传入。可选 `--online-receipt` 比对留存的九项官网回读摘要与当前本地网站文件。历史线上回读不代表当前线上状态。
- 退出 0 表示所提供检查通过，退出 1 表示差异或输入错误。测试日志须来自对应版本，验包仍由既有签名、公证和真实设备流程完成；未传可选证据的项目不进行检查。

## 证据清单

在完整收集日志、报告与素材后的独立归档目录生成清单：

```sh
python3 scripts/maintenance-check.py create-manifest /path/to/evidence
python3 scripts/maintenance-check.py verify-manifest /path/to/evidence/证据SHA256清单.json
```

生成时仅创建新的清单文件，已存在时退出；创建后若复核失败，仅清理本次创建且仍属于本次操作的清单。验证支持已有 `bytes` 和 `size` 两种格式，核对文件名、字节数、SHA-256，并报告新增、缺失和变化的文件；拒绝符号链接及越界路径。多份清单可在同次命令中验证。

工具不执行真实发布、部署、系统授权变化、安装或分支删除。项目功能验证与设备验收仍记录在相应日志和维护记录。

## 工具自身回归

```sh
python3 -B scripts/test-maintenance-check.py
```

覆盖完整/不完整测试日志、公开计数与版本、历史清单格式、文件摘要、清单不可覆盖及安全路径等场景。
