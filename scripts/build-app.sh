#!/bin/zsh
# Builds "Global AI Radar.app" and "Global AI Radar.dmg" into ./dist using only
# Xcode Command Line Tools (swift, codesign, iconutil, sips, hdiutil).
set -euo pipefail

ROOT="${0:A:h:h}"
cd "$ROOT"
APP_NAME="Global AI Radar"
# Override BUNDLE_ID for your own fork. Changing it gives the app a new Keychain / login-item identity.
BUNDLE_ID="${BUNDLE_ID:-io.github.toychang.GlobalAIRadar}"
VERSION="1.0.0"
BUILD="1"
ARCH="arm64"
DIST="$ROOT/dist"
APP="$DIST/$APP_NAME.app"
DMG="$DIST/Global-AI-Radar-v$VERSION-$ARCH.dmg"
WORK="$ROOT/.build/package"

echo "==> Release build (arm64)"
# --disable-sandbox lets SwiftPM run inside another sandbox; harmless in a normal terminal.
SWIFT_FLAGS=(-c release --arch "$ARCH" --disable-sandbox)
swift build "${SWIFT_FLAGS[@]}" --product GlobalAIRadar
BIN="$(swift build "${SWIFT_FLAGS[@]}" --show-bin-path)/GlobalAIRadar"

echo "==> App icon"
rm -rf "$WORK"; mkdir -p "$WORK/AppIcon.iconset"
swift scripts/make-icon.swift "$WORK/icon_1024.png" >/dev/null
for s in 16 32 128 256 512; do
  sips -z $s $s "$WORK/icon_1024.png" --out "$WORK/AppIcon.iconset/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) "$WORK/icon_1024.png" --out "$WORK/AppIcon.iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$WORK/AppIcon.iconset" -o "$WORK/AppIcon.icns"

echo "==> Bundle"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/GlobalAIRadar"
cp "$WORK/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleDisplayName</key><string>$APP_NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>GlobalAIRadar</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.news</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>Personal build</string>
</dict></plist>
PLIST
plutil -lint "$APP/Contents/Info.plist" >/dev/null

echo "==> Ad-hoc code signature (no Apple Developer ID; not notarized)"
codesign --force --sign - --timestamp=none "$APP"
codesign --verify --strict "$APP"

echo "==> DMG"
STAGE="$WORK/dmg"; rm -rf "$STAGE"; mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f "$DIST"/*.dmg(N)
hdiutil create -volname "$APP_NAME" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
hdiutil verify "$DMG" >/dev/null
rm -rf "$WORK"
# The DMG is the release artifact; keep the bare .app only when asked (KEEP_APP=1).
[[ "${KEEP_APP:-0}" == 1 ]] || rm -rf "$APP"

echo "==> Done"
ls -lh "$DMG"
