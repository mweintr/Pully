#!/bin/bash
# Builds Pully with xcodebuild.
#   ./build.sh            build only (result in build/Build/Products/Release/Pully.app)
#   ./build.sh install    build, copy to /Applications, and launch
set -euo pipefail
cd "$(dirname "$0")"

xcodebuild \
  -project Pully.xcodeproj \
  -scheme Pully \
  -configuration Release \
  -destination "generic/platform=macOS" \
  -derivedDataPath build \
  -quiet \
  build

APP="build/Build/Products/Release/Pully.app"
echo "Built $APP"

if [[ "${1:-}" == "install" ]]; then
  osascript -e 'quit app "Pully"' 2>/dev/null || true
  rm -rf /Applications/Pully.app
  cp -R "$APP" /Applications/
  open /Applications/Pully.app
  echo "Installed and launched /Applications/Pully.app"
fi
