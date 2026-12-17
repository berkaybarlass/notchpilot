#!/bin/bash
# NotchPilot'u derler, ~/Applications'a kurar ve açar.
# Girişte kendiliğinden açılması için: ./build.sh --giris
set -euo pipefail
cd "$(dirname "$0")"
APP="build/NotchPilot.app"
mkdir -p "$APP/Contents/MacOS"
swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macos14 \
  -framework AppKit -framework SwiftUI Sources/*.swift -o "$APP/Contents/MacOS/NotchPilot"
cp Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP" >/dev/null
mkdir -p "$HOME/Applications"
pkill -x NotchPilot 2>/dev/null || true
ditto "$APP" "$HOME/Applications/NotchPilot.app"
open "$HOME/Applications/NotchPilot.app"
echo "Kuruldu: $HOME/Applications/NotchPilot.app"

if [[ "${1:-}" == "--giris" ]]; then
  PLIST="$HOME/Library/LaunchAgents/com.berkaybarlas.notchpilot.plist"
  cat > "$PLIST" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>com.berkaybarlas.notchpilot</string>
  <key>ProgramArguments</key><array><string>/usr/bin/open</string><string>$HOME/Applications/NotchPilot.app</string></array>
  <key>RunAtLoad</key><true/>
</dict></plist>
PL
  echo "Girişte açılacak: $PLIST"
fi
