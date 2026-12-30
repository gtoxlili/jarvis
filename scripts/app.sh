#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
npm run build
app=.build/Jarvis.app
rm -rf "$app"
mkdir -p "$app/Contents/"{MacOS,Resources/Web}
minimum=$(plutil -extract LSMinimumSystemVersion raw native/Info.plist)
xcrun actool art/Jarvis.icon --app-icon Jarvis --target-device mac --platform macosx \
  --minimum-deployment-target "$minimum" --output-format human-readable-text --warnings --notices \
  --compile "$app/Contents/Resources" --output-partial-info-plist .build/Icon.plist
cp native/Info.plist "$app/Contents/"
/usr/libexec/PlistBuddy -c 'Merge .build/Icon.plist' "$app/Contents/Info.plist"
cp .build/Web/index.{css,html,js} "$app/Contents/Resources/Web/"
flags=(-swift-version 5 -target "arm64-apple-macos$minimum" -O)
swiftc "${flags[@]}" native/*.swift -o "$app/Contents/MacOS/Jarvis"
codesign --force --sign - --entitlements native/Jarvis.entitlements "$app"
