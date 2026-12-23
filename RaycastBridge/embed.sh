#!/bin/bash
# Xcode build phase: compiles the bridge into the app being built and signs it with the app's identity.
set -euo pipefail
cd "$(dirname "$0")/.." || exit 1
app="${TARGET_BUILD_DIR:?}/${WRAPPER_NAME:?}"
out="${DERIVED_FILE_DIR:?}/raycast-bridge-build"
RaycastBridge/build.sh "$out"
mkdir -p "$app/Contents/Helpers" "$app/Contents/Resources"
cp "$out/raycast-bridge" "$app/Contents/Helpers/"
cp "$out/RaycastRuntime.generated.js" "$app/Contents/Resources/"
if [ -n "${EXPANDED_CODE_SIGN_IDENTITY:-}" ]; then
    codesign -f -s "$EXPANDED_CODE_SIGN_IDENTITY" --options runtime --entitlements RaycastBridge/bridge.entitlements "$app/Contents/Helpers/raycast-bridge"
fi
