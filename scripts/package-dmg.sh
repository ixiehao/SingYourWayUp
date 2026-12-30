#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/legacy-environment.sh
project="$PWD"
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist)
dmg_python="${SINGYOURWAYUP_DMG_PYTHON:-$project/../Yomigoyomi/.build/dmg-tools/bin/python3}"
app="$project/.build/SingYourWayUp.app"
output="${SINGYOURWAYUP_DMG_OUTPUT:-$project/dist/SingYourWayUp-$version-Mac-AppleSilicon-Preview.dmg}"
mkdir -p "$(dirname "$output")" .build/dmg-work/mount .build/module-cache
test ! -e "$output"
"$dmg_python" -c 'import dmgbuild, ds_store, mac_alias'
CONFIGURATION=release ./scripts/build-app.sh
codesign --verify --deep --strict "$app"
swift -module-cache-path "$project/.build/module-cache" scripts/dmg-background.swift "$project/.build/dmg-work/background.png"
"$dmg_python" -m dmgbuild -s scripts/dmg-layout.py -D app="$app" -D background="$project/.build/dmg-work/background.png" "歌王练成记 $version" "$output"
hdiutil verify "$output"
hdiutil attach -readonly -noverify -noautoopen -mountpoint "$project/.build/dmg-work/mount" "$output" >/dev/null
trap 'hdiutil detach "$project/.build/dmg-work/mount" -quiet || true' EXIT
"$dmg_python" scripts/dmg-layout.py "$project/.build/dmg-work/mount"
codesign --verify --deep --strict "$project/.build/dmg-work/mount/SingYourWayUp.app"
lipo -archs "$project/.build/dmg-work/mount/SingYourWayUp.app/Contents/MacOS/SingYourWayUp"
(cd "$(dirname "$output")" && shasum -a 256 "$(basename "$output")" > "$(basename "$output").sha256")
