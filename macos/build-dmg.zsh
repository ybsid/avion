#!/usr/bin/env zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MACOS_DIR="$ROOT/macos"
BACKEND_DIR="$ROOT/backend"
DIST_DIR="$ROOT/dist"
APP_DIR="$DIST_DIR/Avion.app"
DMG_STAGE="$DIST_DIR/dmg"
DMG_PATH="$DIST_DIR/Avion-Installer.dmg"
SIGN_ID="${AVION_SIGN_IDENTITY:-AvionLocalSign}"

cd "$MACOS_DIR"
swift build -c release
BIN="$(swift build -c release --show-bin-path)/AvionApp"

rm -rf "$APP_DIR" "$DMG_STAGE" "$DMG_PATH"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources/backend" "$APP_DIR/Contents/Resources/scripts" "$DMG_STAGE"

cp "$BIN" "$APP_DIR/Contents/MacOS/AvionApp"

if [[ -f "/Applications/Avion.app/Contents/Resources/AppIcon.icns" ]]; then
  cp "/Applications/Avion.app/Contents/Resources/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"
elif [[ -f "$MACOS_DIR/Resources/AppIcon.icns" ]]; then
  cp "$MACOS_DIR/Resources/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"
fi

rsync -a --exclude '__pycache__' --exclude '*.pyc' --exclude '.venv' --exclude 'avion.db' \
  "$BACKEND_DIR/app" "$APP_DIR/Contents/Resources/backend/"
cp "$BACKEND_DIR/requirements.txt" "$APP_DIR/Contents/Resources/backend/requirements.txt"

cp "$MACOS_DIR/scripts/bootstrap.zsh" "$MACOS_DIR/scripts/start-noca.zsh" "$MACOS_DIR/scripts/stop-noca.zsh" \
  "$APP_DIR/Contents/Resources/scripts/"
chmod +x "$APP_DIR/Contents/Resources/scripts/"*.zsh

cat << 'PLIST' > "$APP_DIR/Contents/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>AvionApp</string>
    <key>CFBundleIdentifier</key>
    <string>com.siddharth.avion</string>
    <key>CFBundleName</key>
    <string>Avion</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.3.0</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>Avion uses the microphone for voice commands.</string>
    <key>NSSpeechRecognitionUsageDescription</key>
    <string>Avion transcribes your voice commands on-device.</string>
    <key>NSScreenCaptureUsageDescription</key>
    <string>Avion captures your screen to understand what is visible.</string>
</dict>
</plist>
PLIST

if security find-identity -v -p codesigning 2>/dev/null | grep -q "$SIGN_ID"; then
  codesign --force --deep --sign "$SIGN_ID" --identifier com.siddharth.avion "$APP_DIR"
else
  codesign --force --deep --sign - --identifier com.siddharth.avion "$APP_DIR"
fi

cp -R "$APP_DIR" "$DMG_STAGE/"

if command -v create-dmg >/dev/null 2>&1; then
  create-dmg \
    --volname "Avion Installer" \
    --window-size 600 400 \
    --icon-size 100 \
    --icon "Avion.app" 160 190 \
    --hide-extension "Avion.app" \
    --app-drop-link 440 190 \
    "$DMG_PATH" \
    "$DMG_STAGE"
else
  ln -s /Applications "$DMG_STAGE/Applications"
  hdiutil create -volname "Avion Installer" -srcfolder "$DMG_STAGE" -ov -format UDZO "$DMG_PATH"
fi

ls -lh "$DMG_PATH"
