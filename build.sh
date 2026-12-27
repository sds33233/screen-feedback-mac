#!/bin/bash
# Build locally without installing, launching or requesting permissions.
set -euo pipefail
cd "$(dirname "$0")"
if [[ "$(uname -s)" != Darwin ]]; then
    echo "Building Screen Feedback requires macOS with the macOS 15 SDK or later." >&2
    exit 1
fi

mkdir -p dist .build
temporary="$(mktemp -d dist/.screen-feedback.XXXXXXXX)"
app="$temporary/Screen Feedback.app"
destination="dist/Screen Feedback.app"
cleanup_stage() {
    if [[ -d "$temporary/previous.app" && ! -e "$destination" ]]; then
        mv "$temporary/previous.app" "$destination" || return
    fi
    rm -rf "$temporary"
}
trap cleanup_stage EXIT
cache="$PWD/.build/ModuleCache"
mkdir -p "$app/Contents/MacOS" "$cache"

architectures=("$(uname -m)")
if [[ "${UNIVERSAL:-0}" == 1 ]]; then
    architectures=(arm64 x86_64)
fi
products=()
for arch in "${architectures[@]}"; do
    echo "Compiling Screen Feedback for ${arch}..."
    product="$temporary/ScreenFeedback-$arch"
    xcrun --sdk macosx swiftc -swift-version 5 -O -module-name ScreenFeedback \
        -target "$arch-apple-macosx15.0" -module-cache-path "$cache" \
        -file-prefix-map "$PWD=." -debug-prefix-map "$PWD=." \
        -framework AppKit -framework AVFoundation -framework ScreenCaptureKit \
        -framework Carbon -framework ColorSync -framework ImageIO \
        -framework UniformTypeIdentifiers Sources/*.swift -o "$product"
    products+=("$product")
done
if [[ ${#products[@]} == 1 ]]; then
    mv "${products[0]}" "$app/Contents/MacOS/ScreenFeedback"
else
    xcrun lipo -create "${products[@]}" -output "$app/Contents/MacOS/ScreenFeedback"
fi
python3 -I -B scripts/build_config.py "$app/Contents"
xcrun --sdk macosx swift -module-cache-path "$cache" scripts/Icon.swift "$app/Contents/Resources/AppIcon.icns"
/usr/bin/plutil -lint "$app/Contents/Info.plist" "$app/Contents/Resources/"*.lproj/InfoPlist.strings
/usr/bin/codesign --force --sign - --entitlements Resources/entitlements.plist "$app"
/usr/bin/codesign --verify --strict --all-architectures "$app"

if [[ -e "$destination" || -L "$destination" ]]; then
    identifier="$(/usr/bin/plutil -extract CFBundleIdentifier raw "$destination/Contents/Info.plist" 2>/dev/null || true)"
    if [[ -L "$destination" || "$identifier" != "io.github.sds33233.ScreenFeedback" ]]; then
        echo "Refusing to replace an unrelated file at $destination" >&2
        exit 1
    fi
    mv "$destination" "$temporary/previous.app"
fi
mv "$app" "$destination"
echo "Built $destination"
