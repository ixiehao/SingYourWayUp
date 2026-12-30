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
export SWIFTPM_MODULECACHE_OVERRIDE="${SWIFTPM_MODULECACHE_OVERRIDE:-$PWD/.build/module-cache}"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$PWD/.build/module-cache}"
mkdir -p "$SWIFTPM_MODULECACHE_OVERRIDE" "$CLANG_MODULE_CACHE_PATH"
build_args=(--disable-sandbox --manifest-cache local -c "$configuration")
if [[ -n "${SINGYOURWAYUP_SWIFT_BUILD_SYSTEM:-}" ]]; then
    build_args+=(--build-system "$SINGYOURWAYUP_SWIFT_BUILD_SYSTEM")
fi
swift build "${build_args[@]}"
bin="$(swift build "${build_args[@]}" --show-bin-path)/SingYourWayUp"
app="$PWD/.build/SingYourWayUp.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 755 "$bin" "$app/Contents/MacOS/SingYourWayUp"
cp Resources/Info.plist "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add :SingYourWayUpBuildConfiguration string $configuration" "$app/Contents/Info.plist"
if [[ -n "$release_repository" ]]; then
    /usr/libexec/PlistBuddy -c "Add :SingYourWayUpReleaseRepository string $release_repository" "$app/Contents/Info.plist"
fi
# Remove resources left by older builds: these are installed as separate dependencies.
rm -rf "$app/Contents/Resources/JMdict-readings.sqlite" "$app/Contents/Resources/HTDemucs.mlmodelc" "$app/Contents/Helpers/whisper-cli"
rm -f "$app/Contents/Resources/Licenses/Demucs-MIT.txt" "$app/Contents/Resources/BrandMark.png"
cp Resources/SingYourWayUp.icns "$app/Contents/Resources/"
cp Sources/SingYourWayUpCore/Resources/Cantonese.tsv "$app/Contents/Resources/"
mkdir -p "$app/Contents/Resources/PracticeDemo"
cp Resources/PracticeDemo/Demo.{wav,srt} "$app/Contents/Resources/PracticeDemo/"
cp -R Resources/*.lproj "$app/Contents/Resources/"
rm -rf "$app/Contents/Resources/Tabler"
cp -R Resources/Tabler "$app/Contents/Resources/"
cp -R Resources/Licenses "$app/Contents/Resources/"
for file in LICENSE NOTICE; do
    if [[ -f "$file" ]]; then cp "$file" "$app/Contents/Resources/"; fi
done
# The NCM decryption helper is opt-in: it is not bundled in default or release builds.
ncm_helper="${SINGYOURWAYUP_BUILD_NCMDUMP:-$PWD/.build/ncmdump/ncmdump}"
if [[ "${SINGYOURWAYUP_BUNDLE_NCM_HELPER:-0}" == "1" && -x "$ncm_helper" ]]; then
    mkdir -p "$app/Contents/Helpers"
    install -m 755 "$ncm_helper" "$app/Contents/Helpers/ncmdump"
    codesign --force --sign - "$app/Contents/Helpers/ncmdump"
fi
media_helper="${SINGYOURWAYUP_BUILD_FFMPEG:-$PWD/.build/media-codec/ffmpeg}"
if [[ -x "$media_helper" ]]; then
    mkdir -p "$app/Contents/Helpers"
    install -m 755 "$media_helper" "$app/Contents/Helpers/ffmpeg"
    codesign --force --sign - "$app/Contents/Helpers/ffmpeg"
fi
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
printf '%s\n' "$app"
