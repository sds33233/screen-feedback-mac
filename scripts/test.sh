#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/ModuleCache
python3 -B -m unittest discover -s Tests -p 'test_*.py'
for test in Tests/test_*.swift; do
    case "$test" in
        *handoff*) sources=(Sources/Handoff.swift) ;;
        *completion*) sources=(Sources/RecordingCompletion.swift) ;;
        *display*) sources=(Sources/Localization.swift Sources/DisplaySelection.swift) ;;
        *storage*|*cleanup*) sources=(Sources/Localization.swift Sources/StorageLocation.swift Sources/RecordingCleanup.swift) ;;
        *localization*) sources=(Sources/Localization.swift) ;;
        *) echo "Missing source list for $test" >&2; exit 1 ;;
    esac
    product=".build/$(basename "$test" .swift)"
    xcrun swiftc -swift-version 5 -module-cache-path "$PWD/.build/ModuleCache" "${sources[@]}" "$test" -o "$product"
    "$product" | python3 -c 'import json,sys; result = json.load(sys.stdin); assert result["ok"]; print(sys.argv[1], result.get("count", len(result.get("cases", []))), "checks passed")' "$test"
done
app="dist/Screen Feedback.app"
if [[ -d "$app" ]]; then
    /usr/bin/codesign --verify --strict --all-architectures "$app"
    "$app/Contents/MacOS/ScreenFeedback" --self-check
    "$app/Contents/MacOS/ScreenFeedback" --check-shortcuts
    for locale in en zh-Hans zh-Hant ja ko fr es de pt-BR it ru; do
        "$app/Contents/MacOS/ScreenFeedback" --self-check -uiLanguage "$locale" -speechLanguage es |
            python3 -c 'import json,sys; r=json.load(sys.stdin); assert r["ok"] and r["locale"] == sys.argv[1] and r["speech"]=="es"' "$locale"
    done
    echo "11 app locales passed"
fi
