#!/usr/bin/env zsh
set -euo pipefail

cd "$HOME/avion/macos"
pkill -x AvionApp >/dev/null 2>&1 || true
swift build -c release

BIN="$(swift build -c release --show-bin-path)/AvionApp"
APP="/Applications/Avion.app"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN" "$APP/Contents/MacOS/AvionApp"

cat << 'PLIST' > "$APP/Contents/Info.plist"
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
    <string>0.2.0</string>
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

codesign --force --deep --sign "AvionLocalSign" --identifier com.siddharth.avion "$APP"
open "$APP"
