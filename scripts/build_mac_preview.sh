#!/bin/bash
# Local Apple silicon test bundle. Use the release runtime already on the Mac.
# Build from a clean commit. Never edit or overwrite the source app.
set -euo pipefail
cd "$(dirname "$0")/.."
base="${FREEFALL_BASE_APP:-/Applications/Freefall.app}"
dest="${1:-app/build/Freefall Preview.app}"
if [[ -e "$dest" || -L "$dest" || "$dest" != *.app ]]; then
    echo "Choose a new .app path for the preview." >&2
    exit 2
fi
if [[ -n "$(git status --porcelain -- src/freefall app/Sources)" ]]; then
    echo "Commit source changes before stamping the preview." >&2
    exit 2
fi
codesign --verify --strict "$base"
test "$(plutil -extract CFBundleShortVersionString raw "$base/Contents/Info.plist")" = "0.3.0"
test "$(plutil -extract CFBundleIdentifier raw "$base/Contents/Info.plist")" = "ai.freefall.app"
swift build --package-path app -c release --product FreefallApp --jobs 4
bin=$(swift build --package-path app -c release --show-bin-path)
mkdir -p "$(dirname "$dest")"
tmp=$(mktemp -d "$(dirname "$dest")/.preview.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
preview="$tmp/Freefall Preview.app"
contents="$preview/Contents"
mkdir -p "$contents/MacOS"
cp "$bin/FreefallApp" "$contents/MacOS/Freefall"
cp app/Resources/Freefall-Info.plist "$contents/Info.plist"
plutil -replace CFBundleIdentifier -string com.github.fhurstel.freefall.preview "$contents/Info.plist"
plutil -replace CFBundleDisplayName -string 'Freefall Preview' "$contents/Info.plist"
plutil -replace CFBundleName -string 'Freefall Preview' "$contents/Info.plist"
plutil -replace CFBundleVersion -string "$(git rev-list --count HEAD)" "$contents/Info.plist"
cp -R "$base/Contents/Resources" "$contents/"
brain="$contents/Resources/brain"
package="$brain/python/lib/python3.13/site-packages/freefall"
test -d "$package"
test ! -L "$package"
rm -rf "$package"
mkdir "$package"
git archive HEAD:src/freefall | tar -xf - -C "$package"
cp "$package/model_picks.json" "$contents/Resources/"
python3 - "$brain/manifest.json" "$(git rev-parse HEAD)" <<'PY'
import json
import sys
from pathlib import Path
path = Path(sys.argv[1])
manifest = json.loads(path.read_text())
manifest["freefall"]["commit"] = sys.argv[2]
manifest["freefall"]["channel"] = "mac-preview"
path.write_text(json.dumps(manifest, indent=2) + "\n")
PY
codesign --force --options runtime --entitlements app/Resources/Freefall.entitlements --sign - "$preview"
codesign --verify --deep --strict "$preview"
mv "$preview" "$dest"
echo "Built $dest"
