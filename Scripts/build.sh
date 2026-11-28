#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
app="${1:-$root/../Scene Studio.app}"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/Viewer"
xcrun swiftc -swift-version 5 -parse-as-library -O -target arm64-apple-macos15.0 "$root/Mac/Studio.swift" -o "$app/Contents/MacOS/SceneStudio"
cp "$root/Mac/Info.plist" "$app/Contents/"
cp "$root"/Backend/*.py "$app/Contents/Resources/"
cp "$root/Viewer/"{index.html,viewer.js} "$app/Contents/Resources/Viewer/"
cp "$root/Viewer/"*LICENSE* "$app/Contents/Resources/Viewer/"
codesign --force --sign - "$app"
