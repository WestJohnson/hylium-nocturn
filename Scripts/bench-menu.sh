#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
src=${1:-.}
files=()
for file in "$src"/Blood/native/*.m; do
    case "$file" in */main.m|*/Orbit.m|*/PhaseButton.m) continue;; esac
    files+=("$file")
done
extra=()
if [[ -f "$src/Blood/native/Glance.h" ]]; then extra+=(-DGLANCE_BENCH); fi
clang ${extra[@]+"${extra[@]}"} -O2 -Wall -Wextra -Werror -I"${ZSTD_PREFIX:-/opt/homebrew}/include" -mmacosx-version-min=15.0 -fobjc-arc -I"$src/.build" -iquote "$src/Blood/native" Scripts/BenchMenu.m "${files[@]}" "$src"/Blood/native/{Codex,Hermes}.c "$src/.build/Engine.a" "${ZSTD_PREFIX:-/opt/homebrew}/lib/libzstd.a" -framework AppKit -framework Foundation -lsqlite3 -Wl,-dead_strip -o "$src/.build/bench-menu"
if [[ $# -gt 0 ]]; then shift; fi
"$src/.build/bench-menu" "$@"