# 发布与维护

预览版面向 Apple Silicon，最低 macOS 14。应用使用 ad-hoc 签名，未经过 Apple 公证。发布时确认源码版本、镜像内容、架构、签名、SHA-256、隔离安装与启动；模型和可选依赖通过应用另行下载。

在仓库根目录运行 `swift test --disable-sandbox --manifest-cache local`。构建应用使用 `./scripts/build-app.sh`，创建镜像使用 `./scripts/package-dmg.sh`。打包脚本需要安装 `dmgbuild`、`ds_store` 和 `mac_alias` 的 Python，可通过 `SINGYOURWAYUP_DMG_PYTHON` 指定。

应用可在构建时通过 `SINGYOURWAYUP_RELEASE_REPOSITORY=ixiehao/SingYourWayUp` 配置更新仓库。检查更新只识别正式 Release，不会将预发布版当作正式更新。

发布包与用户曲库、下载模型、缓存和完整测试日志不提交至仓库。第三方来源及许可见 [NOTICE](../NOTICE) 和 [Resources/Licenses](../Resources/Licenses)。
