#!/bin/bash
# Builds the Raycast bridge into $1 (a folder), beside its JS engine.
set -euo pipefail
cd "$(dirname "$0")/.." || exit 1
out="${1:?usage: build.sh <folder>}"
mkdir -p "$out"
swiftc -target "arm64-apple-macos${MACOSX_DEPLOYMENT_TARGET:-26.0}" -O -whole-module-optimization -num-threads 8 -swift-version 5 -parse-as-library -enable-bare-slash-regex -module-name RaycastBridge -o "$out/raycast-bridge" \
    RaycastBridge/*.swift RaycastBridge/Engine/*.swift \
    Tinycast/Features/Extensions/Model/Protocol/*.swift Sources/ProcessIO/PipeFraming.swift Tinycast/Platform/Processes/ProcessExit.swift
cp RaycastBridge/Engine/RaycastRuntime.generated.js "$out/"
