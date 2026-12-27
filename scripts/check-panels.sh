#!/bin/bash
# Requires a macOS GUI session. Use a disposable preferences domain.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/ModuleCache
work="$(mktemp -d "$PWD/.build/PanelTests.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
export CFFIXED_USER_HOME="$work"
cat Sources/ScreenFeedback.swift Tests/PanelChecks.inc > "$work/ScreenFeedback.swift"
inputs=()
for src in Sources/*.swift; do
    if [[ "$src" != Sources/ScreenFeedback.swift ]]; then inputs+=("$src"); fi
done
xcrun --sdk macosx swiftc -D PANEL_TEST -swift-version 5 -target "$(uname -m)-apple-macosx15.0" \
    -module-cache-path "$PWD/.build/ModuleCache" "${inputs[@]}" "$work/ScreenFeedback.swift" -o "$work/check-panel"
for lang in en zh-Hans zh-Hant ja ko es fr de pt-BR it ru; do
    "$work/check-panel" --check-layout -uiLanguage "$lang"
done
