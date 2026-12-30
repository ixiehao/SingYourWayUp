# 发布与维护

预览版面向 Apple Silicon，最低 macOS 14。应用使用 ad-hoc 签名，未经过 Apple 公证。发布时确认源码版本、镜像内容、架构、签名、SHA-256、隔离安装与启动；模型和可选依赖通过应用另行下载。

在仓库根目录运行 `swift test --disable-sandbox --manifest-cache local`。提交发布前先确认工作树干净，且 `Resources/Info.plist` 的 `CFBundleShortVersionString`／`CFBundleVersion` 与计划打的 git tag 一致；脚本不会自动校验这两项。

## 构建应用

`./scripts/build-app.sh` 默认构建 Release（可用 `CONFIGURATION=debug` 覆盖）。构建后会检查可执行文件仅含 `arm64`，否则报错退出；应用先装配到 `.build/` 下的临时目录，签名校验通过后才替换 `.build/SingYourWayUp.app`，构建失败不会删除原有产物。

- `SINGYOURWAYUP_RELEASE_REPOSITORY=owner/repo`：把更新仓库写入 `Info.plist`。检查更新只识别正式 Release，不会将预发布版当作正式更新。
- `SINGYOURWAYUP_SWIFT_BUILD_SYSTEM`：传给 `swift build --build-system`。
- `SINGYOURWAYUP_BUILD_FFMPEG`：可选 ffmpeg 可执行文件路径（默认 `.build/media-codec/ffmpeg`）；存在时会复制到 `Contents/Helpers/ffmpeg` 并单独 ad-hoc 签名。
- `SINGYOURWAYUP_BUNDLE_NCM_HELPER=1` 与 `SINGYOURWAYUP_BUILD_NCMDUMP`：NCM 解密组件默认不打包；仅显式开启且对应路径可执行时才复制到 `Contents/Helpers/ncmdump`。

## 制作镜像

`./scripts/package-dmg.sh` 会先重新运行 `build-app.sh`，再生成 `dist/SingYourWayUp-<版本>-Mac-AppleSilicon-Preview.dmg` 及同名 `.sha256`。脚本要求打包应用及挂载后镜像内的可执行文件都仅含 `arm64`，并在结束前校验镜像与签名。

- `SINGYOURWAYUP_DMG_PYTHON`：指定可导入 `dmgbuild`、`ds_store` 和 `mac_alias` 的 Python。未设置时依次尝试 `../Yomigoyomi/.build/dmg-tools/bin/python3` 和 `PATH` 中的 `python3`，并逐个验证能否导入这三个模块；全部失败时会列出安装命令（`python3 -m pip install dmgbuild ds_store mac_alias`）后退出。
- `SINGYOURWAYUP_DMG_OUTPUT`：自定义输出 `.dmg` 路径。
- `SINGYOURWAYUP_DMG_FORCE=1`：覆盖已存在的同名镜像与 `.sha256`。默认情况下目标已存在会给出提示并退出，不会静默失败。

发布包与用户曲库、下载模型、缓存和完整测试日志不提交至仓库。第三方来源及许可见 [NOTICE](../NOTICE) 和 [Resources/Licenses](../Resources/Licenses)。
