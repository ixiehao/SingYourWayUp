#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/legacy-environment.sh
project="$PWD"
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist)
app="$project/.build/SingYourWayUp.app"
output="${SINGYOURWAYUP_DMG_OUTPUT:-$project/dist/SingYourWayUp-$version-Mac-AppleSilicon-Preview.dmg}"

# Pick the first Python that can actually build the disk image: an explicit
# override, then the known local venv, then whatever python3 is on PATH.
resolve_dmg_python() {
    local candidates=()
    if [[ -n "${SINGYOURWAYUP_DMG_PYTHON:-}" ]]; then
        candidates+=("$SINGYOURWAYUP_DMG_PYTHON")
    fi
    if [[ -x "$project/../Yomigoyomi/.build/dmg-tools/bin/python3" ]]; then
        candidates+=("$project/../Yomigoyomi/.build/dmg-tools/bin/python3")
    fi
    if command -v python3 >/dev/null 2>&1; then
        candidates+=("$(command -v python3)")
    fi
    local candidate
    for candidate in "${candidates[@]}"; do
        if [[ -x "$candidate" ]] && "$candidate" -c 'import dmgbuild, ds_store, mac_alias' >/dev/null 2>&1; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    return 1
}
if ! dmg_python="$(resolve_dmg_python)"; then
    printf '%s\n' 'package-dmg.sh: 找不到可导入 dmgbuild、ds_store、mac_alias 的 Python。' >&2
    printf '%s\n' '  可安装依赖：python3 -m pip install dmgbuild ds_store mac_alias' >&2
    printf '%s\n' '  或通过 SINGYOURWAYUP_DMG_PYTHON=/path/to/python3 指定解释器。' >&2
    exit 1
fi
printf '%s\n' "package-dmg.sh: 使用 Python $dmg_python"

if [[ -e "$output" ]]; then
    if [[ "${SINGYOURWAYUP_DMG_FORCE:-0}" == "1" ]]; then
        rm -f "$output" "$output.sha256"
    else
        printf '%s\n' "package-dmg.sh: 目标镜像已存在：$output" >&2
        printf '%s\n' '  请先移除或改名旧文件，或设置 SINGYOURWAYUP_DMG_FORCE=1 覆盖后重试。' >&2
        exit 1
    fi
fi

require_arm64() {
    local binary="$1"
    local archs
    archs="$(lipo -archs "$binary" | xargs)"
    if [[ "$archs" != "arm64" ]]; then
        printf '%s\n' "package-dmg.sh: 产物架构为 [$archs]，预期仅含 arm64（Apple Silicon）。" >&2
        exit 1
    fi
}

mkdir -p "$(dirname "$output")" .build/dmg-work/mount .build/module-cache
CONFIGURATION=release ./scripts/build-app.sh
require_arm64 "$app/Contents/MacOS/SingYourWayUp"
codesign --verify --deep --strict "$app"
swift -module-cache-path "$project/.build/module-cache" scripts/dmg-background.swift "$project/.build/dmg-work/background.png"
"$dmg_python" -m dmgbuild -s scripts/dmg-layout.py -D app="$app" -D background="$project/.build/dmg-work/background.png" "歌王练成记 $version" "$output"
hdiutil verify "$output"
hdiutil attach -readonly -noverify -noautoopen -mountpoint "$project/.build/dmg-work/mount" "$output" >/dev/null
trap 'hdiutil detach "$project/.build/dmg-work/mount" -quiet || true' EXIT
"$dmg_python" scripts/dmg-layout.py "$project/.build/dmg-work/mount"
codesign --verify --deep --strict "$project/.build/dmg-work/mount/SingYourWayUp.app"
require_arm64 "$project/.build/dmg-work/mount/SingYourWayUp.app/Contents/MacOS/SingYourWayUp"
(cd "$(dirname "$output")" && shasum -a 256 "$(basename "$output")" > "$(basename "$output").sha256")
