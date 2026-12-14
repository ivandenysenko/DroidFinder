#!/bin/bash
# Builds DroidFinder (Release) and packs it into build/DroidFinder-<version>.dmg
# with an "Applications" shortcut for drag-to-install.
set -euo pipefail
cd "$(dirname "$0")/.."

xcodebuild -project DroidFinder.xcodeproj -scheme DroidFinder -configuration Release \
  -derivedDataPath build/DerivedData build | grep -E "error:|BUILD" || true

APP=build/DerivedData/Build/Products/Release/DroidFinder.app
[ -d "$APP" ] || { echo "Build failed"; exit 1; }
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$APP/Contents/Info.plist")
DMG="build/DroidFinder-$VERSION.dmg"

STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"

rm -f "$DMG"
hdiutil create -volname "DroidFinder $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
shasum -a 256 "$DMG"
echo "Created $DMG"
