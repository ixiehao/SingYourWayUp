#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/legacy-environment.sh
project="$PWD"
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist)
build=$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' Resources/Info.plist)
app="$project/.build/SingYourWayUp.app"
identity="${SINGYOURWAYUP_SIGN_IDENTITY:-}"
profile="${SINGYOURWAYUP_NOTARY_PROFILE:-}"
repository="${SINGYOURWAYUP_RELEASE_REPOSITORY:-ixiehao/SingYourWayUp}"
output="${SINGYOURWAYUP_DMG_OUTPUT:-$project/dist/SingYourWayUp-$version-Mac-AppleSilicon-Notarized.dmg}"
evidence_root="${SINGYOURWAYUP_NOTARY_EVIDENCE_DIR:-$project/dist/notary-evidence/v$version}"
fail() { printf '%s\n' "package-dmg.sh: $*" >&2; exit 1; }

[[ "$identity" == "Developer ID Application: "* ]] ||
    fail "正式发布需要设置 SINGYOURWAYUP_SIGN_IDENTITY=\"Developer ID Application: ...\"。"
[[ -n "$profile" ]] ||
    fail "正式发布需要设置 SINGYOURWAYUP_NOTARY_PROFILE 为已保存的 notarytool 钥匙串配置名。"
if [[ -n "$(git status --porcelain)" ]]; then
    fail "发布前请先提交全部改动，保持工作树干净。"
fi
security find-identity -v -p codesigning | grep -F -- "\"$identity\"" >/dev/null ||
    fail "签名身份不可用：$identity"
xcrun notarytool history --keychain-profile "$profile" --output-format json >/dev/null ||
    fail "公证钥匙串配置无法认证：$profile"
printf '%s\n' "package-dmg.sh: 使用签名身份 ${identity}，公证配置 ${profile}"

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
    fail "找不到可导入 dmgbuild、ds_store、mac_alias 的 Python。可安装：python3 -m pip install dmgbuild ds_store mac_alias，或通过 SINGYOURWAYUP_DMG_PYTHON 指定解释器。"
fi
printf '%s\n' "package-dmg.sh: 使用 Python $dmg_python"

check_destination() {
    local existing
    for existing in "$output" "$output.sha256"; do
        if [[ -e "$existing" || -L "$existing" ]]; then
            [[ -f "$existing" && ! -L "$existing" ]] || fail "目标不是普通文件：${existing}"
            [[ "${SINGYOURWAYUP_DMG_FORCE:-0}" == "1" ]] ||
                fail "目标文件已存在：${existing}。请设置 SINGYOURWAYUP_DMG_FORCE=1 覆盖。"
        fi
    done
}
check_destination

require_arm64() {
    local binary="$1"
    local archs
    archs="$(lipo -archs "$binary" | xargs)"
    [[ "$archs" == "arm64" ]] ||
        fail "产物架构为 [$archs]，预期仅含 arm64（Apple Silicon）。"
}

# Stage beside the destination so each final rename stays on the same volume.
output_dir="$(dirname "$output")"
artifact="$(basename "$output")"
mkdir -p "$output_dir" "$project/.build/dmg-work" "$project/.build/module-cache" "$evidence_root"
work_lock="$project/.build/dmg-work/package.lock"
mkdir "$work_lock" 2>/dev/null || fail "已有打包任务正在使用此工作树：${work_lock}"
output_lock="$output_dir/.$artifact.lock"
output_locked=false
staging=""
mount=""
mounted=false
publishing=false
cleanup() {
    local result=$?
    local keep_staging=false
    if [[ "$mounted" == true ]]; then
        if ! hdiutil detach "$mount" -quiet; then
            printf '无法卸载镜像，保留临时目录：%s\n' "$staging" >&2
            keep_staging=true
        fi
    fi
    if [[ "$publishing" == true ]]; then
        # A failed second rename or final check must restore both previous files.
        if [[ -f "$staging/backup/previous.dmg" ]]; then
            mv -f "$staging/backup/previous.dmg" "$output" || keep_staging=true
        else
            rm -f "$output" || keep_staging=true
        fi
        if [[ -f "$staging/backup/previous.sha256" ]]; then
            mv -f "$staging/backup/previous.sha256" "$output.sha256" || keep_staging=true
        else
            rm -f "$output.sha256" || keep_staging=true
        fi
        if [[ "$keep_staging" == true ]]; then
            printf '恢复未完成，保留备份目录：%s\n' "$staging" >&2
        fi
    fi
    if [[ -n "$staging" && "$keep_staging" == false ]]; then rm -rf "$staging" || true; fi
    if [[ "$output_locked" == true ]]; then rmdir "$output_lock" || true; fi
    rmdir "$work_lock" || true
    return "$result"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
mkdir "$output_lock" 2>/dev/null || fail "已有打包任务正在使用此输出文件：${output}"
output_locked=true
# Recheck after acquiring the lock; another invocation may have just installed a pair.
check_destination
staging="$(mktemp -d "$output_dir/.dmg-work.XXXXXX")"
candidate_dir="$staging/candidate"
staged_output="$candidate_dir/$artifact"
mount="$staging/mount"
mkdir "$mount" "$candidate_dir" "$staging/backup"
# Every attempt has its own durable evidence, including failed submissions.
evidence="$(mktemp -d "$evidence_root/attempt-$(date -u +%Y%m%dT%H%M%SZ)-XXXXXX")"
printf '公证记录目录：%s\n' "$evidence"

SINGYOURWAYUP_SIGN_IDENTITY="$identity" SINGYOURWAYUP_RELEASE_REPOSITORY="$repository" CONFIGURATION=release ./scripts/build-app.sh
require_arm64 "$app/Contents/MacOS/SingYourWayUp"
[[ "$(/usr/libexec/PlistBuddy -c 'Print SingYourWayUpReleaseRepository' "$app/Contents/Info.plist" 2>/dev/null || true)" == "$repository" ]] ||
    fail "应用 Info.plist 的更新仓库与 $repository 不一致。"
codesign --verify --deep --strict --verbose=2 "$app"
# Drain codesign output fully so pipefail cannot turn a match into SIGPIPE.
codesign -dv --verbose=4 "$app" 2>&1 | grep -F 'Authority=Developer ID Application' >/dev/null ||
    fail "应用未带有 Developer ID Application 签名。"
codesign -dv --verbose=4 "$app" 2>&1 | grep -F 'runtime' >/dev/null ||
    fail "应用未启用 Hardened Runtime。"
codesign -d --entitlements :- "$app" 2>/dev/null | grep -F 'com.apple.security.device.audio-input' >/dev/null ||
    fail "应用缺少音频输入 entitlement。"
if [[ -x "$app/Contents/Helpers/ffmpeg" ]]; then
    codesign --verify --strict --verbose=2 "$app/Contents/Helpers/ffmpeg"
    codesign -dv --verbose=4 "$app/Contents/Helpers/ffmpeg" 2>&1 | grep -F 'Authority=Developer ID Application' >/dev/null ||
        fail "FFmpeg 助手未带有 Developer ID Application 签名。"
fi

# Notarize and staple the app itself before it goes into the disk image, so
# Gatekeeper can validate it offline after the user drags it out of the DMG.
app_zip="$evidence/SingYourWayUp-$version.zip"
ditto -c -k --keepParent "$app" "$app_zip"
(cd "$evidence" && shasum -a 256 "$(basename "$app_zip")" > app-submitted.sha256)
xcrun notarytool submit "$app_zip" --keychain-profile "$profile" --output-format json | tee "$evidence/app-submission.json"
app_submission_id="$(plutil -extract id raw -o - "$evidence/app-submission.json")"
printf '应用公证提交 ID：%s\n' "${app_submission_id}"
xcrun notarytool wait "$app_submission_id" --keychain-profile "$profile" --output-format json | tee "$evidence/app-result.json"
xcrun notarytool log "$app_submission_id" --keychain-profile "$profile" "$evidence/app-notary-log.json"
app_status="$(plutil -extract status raw -o - "$evidence/app-result.json")"
[[ "$app_status" == "Accepted" ]] || fail "应用公证未通过（${app_status}），提交 ID：${app_submission_id}"
xcrun stapler staple "$app"
xcrun stapler validate "$app"
codesign --verify --deep --strict --verbose=2 "$app"

swift -module-cache-path "$project/.build/module-cache" scripts/dmg-background.swift "$staging/background.png"
"$dmg_python" -m dmgbuild -s scripts/dmg-layout.py -D app="$app" -D background="$staging/background.png" "歌王练成记 $version" "$staged_output"
hdiutil verify "$staged_output"
codesign --force --timestamp --sign "$identity" --identifier "dev.phrasesing.app.dmg.arm64" "$staged_output"
codesign --verify --strict --verbose=2 "$staged_output"

cp -p "$staged_output" "$evidence/$artifact"
(cd "$evidence" && shasum -a 256 "$artifact" > submitted.sha256)
xcrun notarytool submit "$staged_output" --keychain-profile "$profile" --output-format json | tee "$evidence/submission.json"
submission_id="$(plutil -extract id raw -o - "$evidence/submission.json")"
printf 'Apple 公证提交 ID：%s\n' "$submission_id"
xcrun notarytool wait "$submission_id" --keychain-profile "$profile" --output-format json | tee "$evidence/result.json"
xcrun notarytool log "$submission_id" --keychain-profile "$profile" "$evidence/notary-log.json"
status="$(plutil -extract status raw -o - "$evidence/result.json")"
[[ "$status" == "Accepted" ]] || fail "Apple 公证未通过（${status}），提交 ID：${submission_id}"
xcrun stapler staple "$staged_output"
xcrun stapler validate "$staged_output"
codesign --verify --strict --verbose=2 "$staged_output"
spctl --assess --type open --context context:primary-signature --verbose=4 "$staged_output" ||
    fail "spctl 未能认可已公证的磁盘映像。"

# If attachment is interrupted, cleanup must still attempt to detach any
# partially mounted image before removing the staging directory.
mounted=true
hdiutil attach -readonly -noverify -noautoopen -mountpoint "$mount" "$staged_output" >/dev/null
"$dmg_python" scripts/dmg-layout.py "$mount"
mounted_app="$mount/SingYourWayUp.app"
xcrun stapler validate "$mounted_app" ||
    fail "镜像内应用没有已装订的公证票据。"
codesign --verify --deep --strict --verbose=2 "$mounted_app"
require_arm64 "$mounted_app/Contents/MacOS/SingYourWayUp"
[[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$mounted_app/Contents/Info.plist")" == "$version" ]] ||
    fail "镜像内应用版本与 Info.plist 不一致。"
[[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$mounted_app/Contents/Info.plist")" == "$build" ]] ||
    fail "镜像内应用构建号与 Info.plist 不一致。"
spctl --assess --type execute --verbose=4 "$mounted_app" ||
    fail "spctl 未能认可镜像内的应用。"
hdiutil detach "$mount" -quiet
mounted=false

# Finish and verify the checksum before touching any previous release artifact.
(cd "$candidate_dir" && shasum -a 256 "$artifact" > "$artifact.sha256" && shasum -a 256 -c "$artifact.sha256")
cp -p "$candidate_dir/$artifact.sha256" "$evidence/final.sha256"
if [[ -f "$output" ]]; then cp -p "$output" "$staging/backup/previous.dmg"; fi
if [[ -f "$output.sha256" ]]; then cp -p "$output.sha256" "$staging/backup/previous.sha256"; fi
publishing=true
mv -f "$staged_output" "$output"
mv -f "$candidate_dir/$artifact.sha256" "$output.sha256"
(cd "$output_dir" && shasum -a 256 -c "$artifact.sha256")
publishing=false
printf '%s\n' "$output"
