#!/bin/zsh
# Makes the disk image people download: the finished app, for Apple silicon and Intel, with Moca inside.
#
#   zsh scripts/make-dmg.zsh [folder]    puts Mocawave-<version>.dmg there (Desktop by default)
#
# It ships the last commit, so no key or note of this Mac can go along. The one thing added is which cloud to use: its address
# and its publishable key, read from .env (or MOCA_ENV_FILE), which are made to be public. Any other kind of key stops it. The app is not signed by an
# Apple developer account: macOS asks each person to allow it once, and the note in the disk image says how.
set -euo pipefail
repo=${0:A:h:h}; out=${${1:-$HOME/Desktop}:A}; name="Mocawave 1.6"
cd "$repo"
setting() { sed -nE "s/^(export )?$1=[\"']?([^\"']*)[\"']?\$/\2/p" "${MOCA_ENV_FILE:-.env}" 2>/dev/null | head -1; }
cloud=$(setting MOCAWAVE_CLOUD_URL); key=$(setting MOCAWAVE_CLOUD_KEY)
if [[ $cloud != https://* || $key != sb_publishable_* ]]; then
    [[ -z $cloud$key ]] || { echo "The cloud needs an https address and its publishable key (sb_publishable_…). Nothing was made."; exit 1; }
    echo "No cloud in .env: this one works only on each person's Mac."
fi
[[ -z $(git status --porcelain) ]] || { echo "Commit first: the disk image ships what is committed."; exit 1; }
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
cache=${MOCA_DMG_CACHE:-$work/build}; stage="$work/stage"; app="$stage/$name.app"

echo "Building… it takes a few minutes."
xcodebuild build -project macos/Mocawave.xcodeproj -scheme Mocawave -configuration Release -destination 'generic/platform=macOS' \
  -derivedDataPath "$cache" ARCHS='arm64 x86_64' ONLY_ACTIVE_ARCH=NO DEPLOYMENT_POSTPROCESSING=YES CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= \
  PRODUCT_BUNDLE_IDENTIFIER=wave.mocawave.app.alpha16 PRODUCT_NAME="$name" PRODUCT_MODULE_NAME=Mocawave \
  CODE_SIGN_ENTITLEMENTS=Config/Mocawave.dev.entitlements 'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) MOCA_TRACK_INFO' \
  > "$work/build.log" 2>&1 || { grep -m8 'error:' "$work/build.log" || tail -10 "$work/build.log"; exit 1; }
built="$cache/Build/Products/Release/$name.app"
mkdir -p "$stage" "$out"; ditto "$built" "$app"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$built" >/dev/null 2>&1 || true

moca="$app/Contents/Resources/moca"; mkdir "$moca"
git archive HEAD api/src api/config scripts/setup-moca.zsh scripts/setup-chats.zsh scripts/setup-ears.zsh scripts/setup-rekordbox.zsh scripts/setup-rekordbox-usb.zsh skills | tar -x -C "$moca"
[[ -z $key ]] || print -r -- "MOCAWAVE_CLOUD_URL=$cloud
MOCAWAVE_CLOUD_KEY=$key" > "$moca/cloud.env"
codesign --force --sign - --options runtime --entitlements macos/Config/Mocawave.dev.entitlements "$app" 2>/dev/null
codesign --verify --deep --strict "$app"

ln -s /Applications "$stage/Applications"
cp docs/abrir-pela-primeira-vez.txt "$stage/Como abrir.txt"
version=$(defaults read "$app/Contents/Info" CFBundleShortVersionString)
rm -f "$out/Mocawave-$version.dmg"
hdiutil create -quiet -volname "$name" -srcfolder "$stage" -fs HFS+ -format UDZO "$out/Mocawave-$version.dmg"
hdiutil verify -quiet "$out/Mocawave-$version.dmg"
echo "$out/Mocawave-$version.dmg · build $(defaults read "$app/Contents/Info" CFBundleVersion) · $(git rev-parse --short HEAD)"
