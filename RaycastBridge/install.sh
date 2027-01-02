#!/bin/bash
# Puts the bridge into a built app, re-signs it and wraps the given Raycast extensions (dev use).
# Usage: install.sh <App.app> <signing identity> <raycast extensions folder> <app support folder>
set -euo pipefail
cd "$(dirname "$0")/.." || exit 1
app="${1:?app}" identity="${2:?identity}" extensions="${3:?extensions}" support="${4:?support}"
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
RaycastBridge/build.sh "$out"
mkdir -p "$app/Contents/Helpers" "$support/RaycastBridge"
cp "$out/raycast-bridge" "$app/Contents/Helpers/"
cp "$out/RaycastRuntime.generated.js" "$app/Contents/Resources/"
codesign -f -s "$identity" --options runtime --entitlements RaycastBridge/bridge.entitlements "$app/Contents/Helpers/raycast-bridge"
codesign -f -s "$identity" --preserve-metadata=entitlements,flags "$app"
codesign --verify --strict "$app"
count=0
for dir in "$extensions"/*/; do
    [ -f "$dir/package.json" ] || continue
    "$app/Contents/Helpers/raycast-bridge" generate "${dir%/}" "$support/RaycastBridge" >/dev/null
    count=$((count + 1))
done
echo "wrapped $count extensions"
