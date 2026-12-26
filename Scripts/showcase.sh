#!/bin/bash
# Run Scripts/package-blood.sh first. Only the engine and source artwork are reused.
set -euo pipefail
if [[ $# != 1 || -z ${1:-} ]]; then
    printf 'Usage: %s OUTPUT_DIRECTORY\n' "$0" >&2
    exit 64
fi
output=$1
[[ $output == /* ]] || output="$PWD/$output"
cd "$(dirname "$0")/.."
if [[ ! -s .build/Engine.a || ! -s .build/Engine.h || ! -s Resources/Hylium.svg ]]; then
    printf 'Missing engine or artwork. Run Scripts/package-blood.sh first.\n' >&2
    exit 1
fi

work=$(mktemp -d -t nocturn-showcase)
trap 'rm -rf "$work"' EXIT
# Allowlist the actual rendering path. No app delegate, live QA, stores, plan
# clients, discovery, or transport implementations belong in this executable.
clang -O2 -Wall -Wextra -Werror -mmacosx-version-min=15.0 -fobjc-arc \
    -I.build -iquote Blood/native Scripts/Showcase.m \
    Blood/native/{Board,Paint,Backdrop,Inscription,Glance,Insights,Fleet,Remote}.m \
    .build/Engine.a -framework AppKit -framework Foundation -Wl,-dead_strip -o "$work/Showcase"

# Keep the QA process independent of the caller's account and preferences.
mkdir "$work/home"
env -i HOME="$work/home" CFFIXED_USER_HOME="$work/home" TMPDIR="$work" TZ=UTC LC_ALL=C \
    "$work/Showcase" "$output" -AppleLocale en_US -AppleLanguages '(en)'
