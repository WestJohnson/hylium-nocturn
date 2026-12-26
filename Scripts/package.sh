#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release -Xswiftc -file-prefix-map -Xswiftc "$PWD=."
bin="$(swift build -c release --show-bin-path)/AgentDashboard"
app="dist/Agent Dashboard.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 755 "$bin" "$app/Contents/MacOS/AgentDashboard"
strip -S -x "$app/Contents/MacOS/AgentDashboard"
install -m 644 LICENSE "$app/Contents/Resources/"
install -m 644 Resources/Info.plist "$app/Contents/Info.plist"
swift Scripts/Icon.swift .build/Dashboard.iconset
iconutil -c icns .build/Dashboard.iconset -o "$app/Contents/Resources/Dashboard.icns"
plutil -lint "$app/Contents/Info.plist"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --strict "$app"
printf '%s/%s\n' "$PWD" "$app"
