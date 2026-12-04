#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [[ "$(uname -s)" != Darwin ]]; then echo 'Сборка требует macOS'; exit 1; fi
if ! xcode-select -p >/dev/null 2>&1; then echo 'Установите Command Line Tools: xcode-select --install'; exit 1; fi
ARCH=$(uname -m)
mkdir -p build/LaunchPack.app/Contents/{MacOS,Resources}
APP="$PWD/build/LaunchPack.app"
SDK=$(xcrun --sdk macosx --show-sdk-path)
xcrun swiftc -swift-version 5 -O -target "$ARCH-apple-macos13.0" -sdk "$SDK" Sources/main.swift -o "$APP/Contents/MacOS/LaunchPack" -framework AppKit -framework SwiftUI -framework Carbon -framework ServiceManagement -framework CoreFoundation
cp Info.plist "$APP/Contents/Info.plist"
if [[ -f Resources/AppIcon.icns ]]; then cp Resources/AppIcon.icns "$APP/Contents/Resources/"; fi
for lang in ru en; do
  mkdir -p "$APP/Contents/Resources/$lang.lproj"
  cp "Resources/$lang.lproj/Localizable.strings" "$APP/Contents/Resources/$lang.lproj/"
done
codesign --force --sign - "$APP"
codesign --verify "$APP"
echo "Готово: $APP"
if [[ "${1:-}" == --install ]]; then
  mkdir -p "$HOME/Applications"
  osascript -e 'if application "LaunchPack" is running then tell application "LaunchPack" to quit' || true
  # Wait for the previous executable to exit before replacing it.
  for ((i=0;i<30;i++)); do
    if ! pgrep -x LaunchPack >/dev/null; then break; fi
    sleep 0.2
  done
  if pgrep -x LaunchPack >/dev/null; then
    pkill -TERM -x LaunchPack || true
    sleep 1
  fi
  if pgrep -x LaunchPack >/dev/null; then echo 'Закройте LaunchPack и повторите установку.'; exit 1; fi
  ditto "$APP" "$HOME/Applications/LaunchPack.app"
  open "$HOME/Applications/LaunchPack.app"
fi
