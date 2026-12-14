#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
configuration="${CONFIGURATION:-release}"
arch="${ARCH:-$(uname -m)}"
output="$PWD/build/$configuration"
app="$output/LumaDeck.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
build_slice() {
    swift build --product LumaDeck --configuration "$configuration" --arch "$1" >&2
    swift build --show-bin-path --configuration "$configuration" --arch "$1"
}
case "$arch" in
    universal)
        apple="$(build_slice arm64)"
        intel="$(build_slice x86_64)"
        lipo -create "$apple/LumaDeck" "$intel/LumaDeck" -output "$app/Contents/MacOS/LumaDeck"
        ;;
    arm64|x86_64)
        bin="$(build_slice "$arch")"
        cp "$bin/LumaDeck" "$app/Contents/MacOS/LumaDeck"
        ;;
    *) echo "Use ARCH=arm64, x86_64 or universal" >&2; exit 1 ;;
esac
cp Resources/Info.plist "$app/Contents/"
cp LICENSE "$app/Contents/Resources/"
swift Scripts/icon.swift "$output/AppIcon.iconset"
iconutil -c icns "$output/AppIcon.iconset" -o "$app/Contents/Resources/AppIcon.icns"
plutil -lint "$app/Contents/Info.plist"
codesign --force --sign "${SIGN_IDENTITY:--}" --options runtime "$app"
codesign --verify --strict --verbose=2 "$app"
echo "$app"
