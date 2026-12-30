#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/legacy-environment.sh
configuration="${CONFIGURATION:-release}"
release_repository="${SINGYOURWAYUP_RELEASE_REPOSITORY:-}"
if [[ -n "$release_repository" && ! "$release_repository" =~ ^[A-Za-z0-9-]+/[A-Za-z0-9_.-]+$ ]]; then
    printf '%s\n' 'SINGYOURWAYUP_RELEASE_REPOSITORY must be a GitHub owner/repository.' >&2
    exit 1
fi
identity="${SINGYOURWAYUP_SIGN_IDENTITY:-}"
entitlements="${SINGYOURWAYUP_ENTITLEMENTS:-$PWD/Resources/SingYourWayUp.entitlements}"
if [[ -n "$identity" ]]; then
    if [[ "$identity" != "Developer ID Application: "* ]]; then
        printf '%s\n' 'SINGYOURWAYUP_SIGN_IDENTITY 必须是完整的 Developer ID Application 身份名称。' >&2
        exit 1
    fi
    if ! security find-identity -v -p codesigning | grep -F -- "\"$identity\"" >/dev/null; then
        printf '%s\n' "build-app.sh: 找不到可用的签名身份：$identity" >&2
        exit 1
    fi
    if [[ ! -f "$entitlements" ]]; then
        printf '%s\n' "build-app.sh: 找不到 entitlements 文件：$entitlements" >&2
        exit 1
    fi
    sign_helper() { codesign --force --options runtime --timestamp --sign "$identity" "$1"; }
    sign_app() { codesign --force --options runtime --timestamp --sign "$identity" --entitlements "$entitlements" "$1"; }
else
    sign_helper() { codesign --force --sign - "$1"; }
    sign_app() { codesign --force --sign - "$1"; }
fi
export SWIFTPM_MODULECACHE_OVERRIDE="${SWIFTPM_MODULECACHE_OVERRIDE:-$PWD/.build/module-cache}"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$PWD/.build/module-cache}"
mkdir -p "$SWIFTPM_MODULECACHE_OVERRIDE" "$CLANG_MODULE_CACHE_PATH"
build_args=(--disable-sandbox --manifest-cache local -c "$configuration")
if [[ -n "${SINGYOURWAYUP_SWIFT_BUILD_SYSTEM:-}" ]]; then
    build_args+=(--build-system "$SINGYOURWAYUP_SWIFT_BUILD_SYSTEM")
fi
swift build "${build_args[@]}"
bin="$(swift build "${build_args[@]}" --show-bin-path)/SingYourWayUp"
archs="$(lipo -archs "$bin" | xargs)"
if [[ "$archs" != "arm64" ]]; then
    printf '%s\n' "build-app.sh: 构建产物架构为 [$archs]，预览版需要仅含 arm64（Apple Silicon）。请使用 arm64 工具链，避免在 Rosetta 下构建。" >&2
    exit 1
fi
app="$PWD/.build/SingYourWayUp.app"
staging="$PWD/.build/.SingYourWayUp.app.staging.$$"
previous="$PWD/.build/.SingYourWayUp.app.previous.$$"
cleanup() { if [[ -d "$staging" ]]; then rm -rf "$staging"; fi; }
trap cleanup EXIT
rm -rf "$staging"
mkdir -p "$staging/Contents/MacOS" "$staging/Contents/Resources"
install -m 755 "$bin" "$staging/Contents/MacOS/SingYourWayUp"
cp Resources/Info.plist "$staging/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add :SingYourWayUpBuildConfiguration string $configuration" "$staging/Contents/Info.plist"
if [[ -n "$release_repository" ]]; then
    /usr/libexec/PlistBuddy -c "Add :SingYourWayUpReleaseRepository string $release_repository" "$staging/Contents/Info.plist"
fi
# Remove resources left by older builds: these are installed as separate dependencies.
rm -rf "$staging/Contents/Resources/JMdict-readings.sqlite" "$staging/Contents/Resources/HTDemucs.mlmodelc" "$staging/Contents/Helpers/whisper-cli"
rm -f "$staging/Contents/Resources/Licenses/Demucs-MIT.txt" "$staging/Contents/Resources/BrandMark.png"
cp Resources/SingYourWayUp.icns "$staging/Contents/Resources/"
cp Sources/SingYourWayUpCore/Resources/Cantonese.tsv "$staging/Contents/Resources/"
mkdir -p "$staging/Contents/Resources/PracticeDemo"
cp Resources/PracticeDemo/Demo.{wav,srt} "$staging/Contents/Resources/PracticeDemo/"
cp -R Resources/*.lproj "$staging/Contents/Resources/"
rm -rf "$staging/Contents/Resources/Tabler"
cp -R Resources/Tabler "$staging/Contents/Resources/"
cp -R Resources/Licenses "$staging/Contents/Resources/"
for file in LICENSE NOTICE; do
    if [[ -f "$file" ]]; then cp "$file" "$staging/Contents/Resources/"; fi
done
# The NCM decryption helper is opt-in: it is not bundled in default or release builds.
ncm_helper="${SINGYOURWAYUP_BUILD_NCMDUMP:-$PWD/.build/ncmdump/ncmdump}"
if [[ "${SINGYOURWAYUP_BUNDLE_NCM_HELPER:-0}" == "1" && -x "$ncm_helper" ]]; then
    mkdir -p "$staging/Contents/Helpers"
    install -m 755 "$ncm_helper" "$staging/Contents/Helpers/ncmdump"
    sign_helper "$staging/Contents/Helpers/ncmdump"
fi
media_helper="${SINGYOURWAYUP_BUILD_FFMPEG:-$PWD/.build/media-codec/ffmpeg}"
if [[ -x "$media_helper" ]]; then
    mkdir -p "$staging/Contents/Helpers"
    install -m 755 "$media_helper" "$staging/Contents/Helpers/ffmpeg"
    sign_helper "$staging/Contents/Helpers/ffmpeg"
fi
sign_app "$staging"
codesign --verify --deep --strict --verbose=2 "$staging"
# Drain tool output fully: grep -q can SIGPIPE codesign under pipefail.
if [[ -n "$identity" ]]; then
    if ! codesign -dv --verbose=4 "$staging" 2>&1 | grep -F 'Authority=Developer ID Application' >/dev/null; then
        printf '%s\n' 'build-app.sh: 应用未带有 Developer ID Application 签名。' >&2
        exit 1
    fi
    if ! codesign -d --entitlements :- "$staging" 2>/dev/null | grep -F 'com.apple.security.device.audio-input' >/dev/null; then
        printf '%s\n' 'build-app.sh: 应用缺少音频输入 entitlement。' >&2
        exit 1
    fi
fi
# Swap the finished bundle in at the end so a failed build never leaves an
# older, working .app deleted or half-assembled.
rm -rf "$previous"
if [[ -e "$app" ]]; then mv "$app" "$previous"; fi
if ! mv "$staging" "$app"; then
    if [[ -e "$previous" ]]; then mv "$previous" "$app"; fi
    printf '%s\n' "build-app.sh: 无法用新构建替换 ${app}，已保留原有应用。" >&2
    exit 1
fi
if [[ -e "$previous" ]]; then rm -rf "$previous"; fi
printf '%s\n' "$app"
