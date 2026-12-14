#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
cfg="${CONFIGURATION:-release}"
arch="${ARCH:-arm64}"
if [[ "$arch" != arm64 && "$arch" != x86_64 ]]; then echo "Use a native ARCH of arm64 or x86_64." >&2; exit 1; fi
out="$PWD/build/$cfg-$arch"
scratch="${SCRATCH_PATH:-$PWD/.build}"
mkdir -p "$out"
stage="$(mktemp -d "$out/assembly.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/LumaDeck.app"
resources="$app/Contents/Resources"
mkdir -p "$app/Contents/MacOS" "$resources"
params=(--configuration "$cfg" --arch "$arch" --scratch-path "$scratch")
# Recent SwiftPM drivers can report the deployment minimum as the linked SDK.
# Supply the real SDK version so macOS can select its native Liquid Glass appearance.
sdk="$(xcrun --sdk macosx --show-sdk-version)"
swift build --product LumaDeck "${params[@]}" \
  -Xlinker -platform_version -Xlinker macos -Xlinker 14.0 -Xlinker "$sdk"
bin="$(swift build --show-bin-path "${params[@]}")"
cp "$bin/LumaDeck" "$app/Contents/MacOS/LumaDeck"
cp Resources/Info.plist "$app/Contents/"
cp LICENSE "$resources/"
for lang in en ru; do
    plutil -lint "Resources/$lang.lproj/"*.strings
    ditto "Resources/$lang.lproj" "$resources/$lang.lproj"
done
swift Scripts/icon.swift "$stage/AppIcon.iconset"
iconutil -c icns "$stage/AppIcon.iconset" -o "$resources/AppIcon.icns"
if [[ -d "$bin/Metadata.appintents" ]]; then
    ditto "$bin/Metadata.appintents" "$resources/Metadata.appintents"
fi
if [[ -x Scripts/extras.sh ]]; then Scripts/extras.sh "$app" "$arch" "$scratch" "$cfg"; fi
plutil -lint "$app/Contents/Info.plist"
# Strip the release copy before signing. Keep the unstripped SwiftPM
# binary for debugging and keep local build paths out of the download.
if [[ "$cfg" == release ]]; then
    codesign --remove-signature "$app/Contents/MacOS/LumaDeck"
    xcrun strip -S -x "$app/Contents/MacOS/LumaDeck"
fi
signature=(--sign "${SIGN_IDENTITY:--}" --options runtime)
if [[ "${SIGN_IDENTITY:--}" != "-" ]]; then signature+=(--timestamp); fi
codesign --force "${signature[@]}" "$app"
Scripts/check-native.sh "$app" "$arch"
if [[ -d "$out/LumaDeck.app" ]]; then mv "$out/LumaDeck.app" "$stage/previous.app"; fi
mv "$app" "$out/LumaDeck.app"
echo "$out/LumaDeck.app"
