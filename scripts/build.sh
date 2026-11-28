#!/bin/bash
# Builds "Little Tools.app" into ./build using only Swift Package Manager
# (needs Xcode 16+ or the Command Line Tools with Swift 6).
#   scripts/build.sh            build
#   scripts/build.sh --install  build and copy to /Applications
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release
BIN="$(swift build -c release --show-bin-path)"

APP="build/Little Tools.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/LittleTools" "$APP/Contents/MacOS/LittleTools"
cp "$BIN/LittleToolsHelper" "$APP/Contents/MacOS/LittleToolsHelper"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/helper.sh "$APP/Contents/Resources/helper.sh"
[ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"

# Ad-hoc signature (no Apple Developer account needed).
codesign --force --sign - "$APP/Contents/MacOS/LittleToolsHelper"
codesign --force --sign - "$APP"
echo "Built: $APP"

if [ "${1:-}" = "--install" ]; then
  rm -rf "/Applications/Little Tools.app"
  cp -R "$APP" /Applications/
  echo "Installed: /Applications/Little Tools.app"
fi
