#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/legacy-environment.sh

if [[ $# -ne 1 ]]; then
    echo "Usage: $0 /absolute/path/to/SingYourWayUp-Logo-Editable.sketch" >&2
    exit 2
fi
source_sketch="$1"
sketchtool="${SINGYOURWAYUP_SKETCHTOOL:-/Applications/Sketch.app/Contents/Resources/sketchtool/bin/sketchtool}"
work="$(mktemp -d "${TMPDIR:-/tmp}/singyourwayup-brand.XXXXXX")"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/icon" "$work/mark" "$work/SingYourWayUp.iconset"

# Hide the tile in a temporary document. Both exports keep the same artwork.
design_id="$(python3 - "$source_sketch" "$work/transparent.sketch" <<'PY'
from scripts.legacy_compat import LEGACY_LOGO_GROUP
import json
import sys
import zipfile

source, destination = sys.argv[1:]
design_id = None
with zipfile.ZipFile(source) as document, zipfile.ZipFile(destination, "w", zipfile.ZIP_DEFLATED) as variant:
    for entry in document.infolist():
        data = document.read(entry)
        if entry.filename.startswith("pages/") and entry.filename.endswith(".json"):
            page = json.loads(data)
            for design in page["layers"]:
                if design.get("name") not in ("SingYourWayUp-Logo-Editable", LEGACY_LOGO_GROUP):
                    continue
                if design_id is not None:
                    raise SystemExit("Expected exactly one SingYourWayUp logo group")
                backgrounds = [layer for layer in design["layers"] if layer.get("name") == "background"]
                if len(backgrounds) != 1 or not backgrounds[0].get("isVisible"):
                    raise SystemExit("Expected one visible background layer")
                design_id = design["do_objectID"]
                backgrounds[0]["isVisible"] = False
            data = json.dumps(page).encode()
        variant.writestr(entry.filename, data)
if design_id is None:
    raise SystemExit("SingYourWayUp logo group not found")
print(design_id)
PY
)"

"$sketchtool" export layers "$source_sketch" --item="$design_id" --formats=png --scales=1 --output="$work/icon"
"$sketchtool" export layers "$work/transparent.sketch" --item="$design_id" --formats=png --scales=1 --trimmed=YES --output="$work/mark"

master="$(find "$work/icon" -name '*.png' -type f -print -quit)"
mark="$(find "$work/mark" -name '*.png' -type f -print -quit)"
iconset="$work/SingYourWayUp.iconset"
for size in 16 32 128 256 512; do
    for scale in 1 2; do
        suffix=""
        if [[ "$scale" = 2 ]]; then suffix="@2x"; fi
        output="$iconset/icon_${size}x${size}${suffix}.png"
        pixels=$((size * scale))
        if [[ "$pixels" = 1024 ]]; then
            cp "$master" "$output"
        else
            sips -z "$pixels" "$pixels" "$master" --out "$output" >/dev/null
        fi
    done
done
iconutil -c icns "$iconset" -o "$work/SingYourWayUp.icns"
install -m 644 "$mark" Resources/BrandMark.png
install -m 644 "$work/SingYourWayUp.icns" Resources/SingYourWayUp.icns
