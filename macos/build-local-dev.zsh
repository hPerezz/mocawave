#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
cache="$HOME/Library/Caches/MocawaveDev16"
mkdir -p "$cache"
xcodebuild build -project Mocawave.xcodeproj -scheme Mocawave -configuration Debug -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "$cache/DerivedData" CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= \
  PRODUCT_BUNDLE_IDENTIFIER=wave.mocawave.app.alpha16 PRODUCT_NAME='Mocawave 1.6' PRODUCT_MODULE_NAME=Mocawave \
  CODE_SIGN_ENTITLEMENTS=Config/Mocawave.dev.entitlements ENABLE_DEBUG_DYLIB=NO ENABLE_HARDENED_RUNTIME=NO SWIFT_OPTIMIZATION_LEVEL=-O \
  'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) MOCA_TRACK_INFO MOCA_LIVE_DEV' \
  > "$cache/build.log" 2>&1 || { grep -m8 'error:' "$cache/build.log" || tail -10 "$cache/build.log"; exit 1; }
codesign --verify --strict "$cache/DerivedData/Build/Products/Debug/Mocawave 1.6.app"
tail -2 "$cache/build.log"
# Only the Finder copy should appear under Open With, even while playback defers a refresh.
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$cache/DerivedData/Build/Products/Debug/Mocawave 1.6.app" >/dev/null 2>&1 || true
