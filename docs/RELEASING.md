# 发布与维护

发布版面向 Apple Silicon，最低 macOS 14。正式发布包使用 **Developer ID Application** 签名，启用 Hardened Runtime，并使用音频输入 entitlement（`com.apple.security.device.audio-input`）；DMG 签名后提交 Apple 公证，再 staple 并校验。对外只表述为「已通过 Apple 公证（Developer ID 签名）」，不写 Apple 审核或检测。源码本地开发构建默认仍为 ad-hoc 签名，不与发布流程混用。

## 发布前检查

1. 在仓库根目录运行 `swift test --disable-sandbox --manifest-cache local`，确认全部通过，并执行 `python3 scripts/test-package-dmg.py` 验证模拟签名、公证拒绝与输出替换失败的恢复路径。
2. 确认工作树干净，`Resources/Info.plist` 的 `CFBundleShortVersionString`／`CFBundleVersion` 与计划打的 git tag（`vX.Y.Z`）一致；`package-dmg.sh` 会拒绝在有未提交改动时打包，但不自动校验 tag。
3. 确认签名环境可用：`security find-identity -v -p codesigning` 中有 `Developer ID Application: ...`，`xcrun notarytool history --keychain-profile <配置名>` 能认证。

## 构建应用

`./scripts/build-app.sh` 默认构建 Release（可用 `CONFIGURATION=debug` 覆盖）。构建后会检查可执行文件仅含 `arm64`，否则报错退出；应用先装配到 `.build/` 下的临时目录，签名校验通过后才替换 `.build/SingYourWayUp.app`，构建失败不会删除原有产物。

- `SINGYOURWAYUP_SIGN_IDENTITY="Developer ID Application: ..."`：设置后使用该身份签名：嵌套助手先签，再签主应用；启用 `--options runtime --timestamp`，主应用附带 `Resources/SingYourWayUp.entitlements`，并在结束前校验 Developer ID 签名与音频输入 entitlement。未设置时回退为 ad-hoc 签名（仅用于本地开发）。
- `SINGYOURWAYUP_ENTITLEMENTS`：覆盖默认的 `Resources/SingYourWayUp.entitlements`。
- `SINGYOURWAYUP_RELEASE_REPOSITORY=owner/repo`：把更新仓库写入 `Info.plist`。检查更新只识别正式 Release，不会将预发布版当作正式更新。
- `SINGYOURWAYUP_SWIFT_BUILD_SYSTEM`：传给 `swift build --build-system`。
- `SINGYOURWAYUP_BUILD_FFMPEG`：可选 ffmpeg 可执行文件路径（默认 `.build/media-codec/ffmpeg`）；存在时会复制到 `Contents/Helpers/ffmpeg` 并以同一签名身份单独签名。
- `SINGYOURWAYUP_BUNDLE_NCM_HELPER=1` 与 `SINGYOURWAYUP_BUILD_NCMDUMP`：NCM 解密组件默认不打包；仅显式开启且对应路径可执行时才复制到 `Contents/Helpers/ncmdump` 并单独签名。

## 制作并公证镜像

```sh
SINGYOURWAYUP_SIGN_IDENTITY="Developer ID Application: ..." \
SINGYOURWAYUP_NOTARY_PROFILE=<钥匙串配置名> \
./scripts/package-dmg.sh
```

脚本要求工作树干净、签名身份与公证配置可用，随后：

1. 以正式身份重新运行 `build-app.sh`，校验应用及嵌套助手的 Developer ID 签名、Hardened Runtime、entitlement 与 `arm64`。
2. 把应用压缩成 zip 提交 Apple 公证（`notarytool submit`、`wait`、`log`，记录存为公证记录目录下的 `app-submission.json`、`app-result.json`、`app-notary-log.json`），要求结果为 `Accepted` 后 `stapler staple` / `stapler validate` 应用本身，再重新校验签名。应用从 DMG 复制后仍携带公证票据；最终需在启用 Gatekeeper 的干净用户环境验证。
3. 在目标输出目录旁的独立临时目录生成 `SingYourWayUp-<版本>-Mac-AppleSilicon-Notarized.dmg`，并用同一身份签名、校验 DMG。
4. 把待公证副本与 `submitted.sha256` 保存到公证记录目录，执行 `notarytool submit`、`wait`、`log`，要求结果为 `Accepted`。
5. 执行 `stapler staple` / `stapler validate`、`codesign --verify` 与 `spctl --assess --type open`。
6. 挂载镜像，校验布局脚本、镜像内应用的公证票据（`stapler validate`）、签名、架构、版本号和 `spctl --assess --type execute`，生成并验证候选镜像的同名 `.sha256`，备份既有输出后，才替换 `dist/SingYourWayUp-<版本>-Mac-AppleSilicon-Notarized.dmg` 与校验文件；安装或最终校验失败会恢复原有文件组合。

可选环境变量：

- `SINGYOURWAYUP_DMG_PYTHON`：指定可导入 `dmgbuild`、`ds_store` 和 `mac_alias` 的 Python。未设置时依次尝试 `../Yomigoyomi/.build/dmg-tools/bin/python3` 和 `PATH` 中的 `python3`，并逐个验证能否导入这三个模块；全部失败时会列出安装命令（`python3 -m pip install dmgbuild ds_store mac_alias`）后退出。
- `SINGYOURWAYUP_DMG_OUTPUT`：自定义输出 `.dmg` 路径（默认使用 `-Notarized` 名称）。
- `SINGYOURWAYUP_DMG_FORCE=1`：允许在新产物全部验证通过后替换同名镜像与 `.sha256`。任一目标文件已存在时默认退出；失败会保留或恢复既有产物。
- `SINGYOURWAYUP_NOTARY_EVIDENCE_DIR`：公证记录目录（默认 `dist/notary-evidence/v<版本>`），每次打包在其下创建独立的 `attempt-<UTC时间>-<随机后缀>/`，保留提交 JSON、结果 JSON、公证日志、待提交的应用 zip 和 DMG、`app-submitted.sha256`、`submitted.sha256` 及验证后的候选 `final.sha256`。失败记录保留，既有记录独立存放。

## 发布后验证与上传

- 从生成的 DMG 隔离安装与启动：把 DMG 复制到临时目录、附加隔离属性后挂载，复制应用到临时目录，确认 `spctl --assess --type execute` 通过，并以 `SINGYOURWAYUP_DATA_DIR=<隔离目录>` 直接运行二进制，检查进程存活并生成 `Library.json`。
- 上传 DMG 与 `.sha256` 到 GitHub Release，创建 tag `v<版本>`，核对 Release 的 SHA-256 digest 与本地一致。
- 源仓不需要提交 `dist/`、公证记录或历史编译产物；第三方来源及许可见 [NOTICE](../NOTICE) 和 [Resources/Licenses](../Resources/Licenses)。
