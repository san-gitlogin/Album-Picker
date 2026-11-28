#!/bin/zsh
# Builds "Album Picker.app" into ./build and installs it to ~/Applications.
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
APP="build/Album Picker.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/AlbumPicker "$APP/Contents/MacOS/AlbumPicker"
if [[ ! -f build/AppIcon.icns ]]; then
  swift tools/icon.swift build/icon-1024.png
  ICONSET=build/AppIcon.iconset; rm -rf $ICONSET; mkdir -p $ICONSET
  for s in 16 32 128 256 512; do
    sips -z $s $s build/icon-1024.png --out $ICONSET/icon_${s}x${s}.png >/dev/null
    sips -z $((s*2)) $((s*2)) build/icon-1024.png --out $ICONSET/icon_${s}x${s}@2x.png >/dev/null
  done
  iconutil -c icns $ICONSET -o build/AppIcon.icns
fi
cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Album Picker</string>
  <key>CFBundleDisplayName</key><string>Album Picker</string>
  <key>CFBundleIdentifier</key><string>in.lxusbrain.albumpicker</string>
  <key>CFBundleExecutable</key><string>AlbumPicker</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.photography</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSRemovableVolumesUsageDescription</key><string>Album Picker reads your photos from the external drive. It never changes them.</string>
</dict></plist>
PLIST
# Sign with a fixed local certificate so macOS keeps "Allow" (removable-volume access) across rebuilds.
# Ad-hoc signing ("-") gives every build a new identity, so macOS asked again after each build.
# The certificate lives in the login keychain; see ~/.albumpicker-signing.
IDENTITY="Album Picker Local Signing"
if security find-identity -p codesigning | grep -q "$IDENTITY"; then
  codesign --force --deep --sign "$IDENTITY" "$APP"
else
  echo "warning: '$IDENTITY' not in keychain; ad-hoc signing (macOS will ask for drive access after each build)"
  codesign --force --deep --sign - "$APP"
fi
codesign -d -r- "$APP" 2>&1 | grep designated
mkdir -p ~/Applications
rm -rf ~/Applications/"Album Picker.app"
cp -R "$APP" ~/Applications/
echo "Installed ~/Applications/Album Picker.app"
