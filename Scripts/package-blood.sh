#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
(cd Blood && blood build dashboard --emit staticlib --emit-header ../.build/Engine.h -o ../.build/Engine.a)
bindings=()
for source in Blood/native/*.m; do
    case "$source" in */Orbit.m|*/PhaseButton.m) continue;; esac
    bindings+=("$source")
done
clang -O2 -ffile-prefix-map="$PWD"=. -Wall -Wextra -Werror -I"${ZSTD_PREFIX:-/opt/homebrew}/include" -mmacosx-version-min=15.0 -fobjc-arc -I.build -iquote Blood/native \
    "${bindings[@]}" Blood/native/Codex.c Blood/native/Hermes.c .build/Engine.a \
    "${ZSTD_PREFIX:-/opt/homebrew}/lib/libzstd.a" -framework AppKit -framework Foundation -lsqlite3 -Wl,-dead_strip -o .build/AgentDashboardBlood
app='dist/Hylium Nocturn.app'
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 755 .build/AgentDashboardBlood "$app/Contents/MacOS/AgentDashboardBlood"
strip -S -x "$app/Contents/MacOS/AgentDashboardBlood"
install -m 644 LICENSE THIRD_PARTY_NOTICES.md "$app/Contents/Resources/"
plist="$app/Contents/Info.plist"
install -m 644 Resources/Info.plist "$plist"
plutil -replace CFBundleIdentifier -string io.hylium.nocturn "$plist"
plutil -replace CFBundleName -string 'Hylium Nocturn' "$plist"
plutil -replace CFBundleDisplayName -string 'Hylium Nocturn' "$plist"
plutil -replace CFBundleExecutable -string AgentDashboardBlood "$plist"
plutil -replace LSMinimumSystemVersion -string 15.0 "$plist"
plutil -replace CFBundleShortVersionString -string 1.1.1 "$plist"
plutil -replace CFBundleVersion -string 3 "$plist"
plutil -lint "$plist"
install -m 644 Resources/Hylium.svg "$app/Contents/Resources/Hylium.svg"
install -m 644 Resources/HyliumMenu.svg Watchers/collect.py Watchers/openrouter_sync.py "$app/Contents/Resources/"
kit="$app/Contents/Resources/Integrations"
mkdir -p "$kit"
install -m 644 Watchers/{hylium.py,hylium.cjs,hooks.py,INTEGRATIONS.md,examples.json} "$kit/"
install -m 644 Watchers/{nocturn.py,nocturn_store.py,nocturn_mcp.py,editor_config.py,pulse.py,AGENT_SETUP.md} "$kit/"
install -m 644 Watchers/README.md "$kit/VPS.md"
python3 -I -B Scripts/HookTemplates.py "$kit"
swift Scripts/MenuIcon.swift Resources/HyliumMenu.svg "$app/Contents/Resources"
if [[ Resources/Hylium.svg -nt .build/Nocturne.iconset/icon_512x512@2x.png || ! -f .build/Nocturne.iconset/icon_512x512@2x.png || Scripts/Icon.swift -nt .build/Nocturne.iconset/icon_512x512@2x.png ]]; then
    swift Scripts/Icon.swift .build/Nocturne.iconset --pastel
fi
iconutil -c icns .build/Nocturne.iconset -o "$app/Contents/Resources/Dashboard.icns"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --strict "$app"
printf '%s/%s\n' "$PWD" "$app"