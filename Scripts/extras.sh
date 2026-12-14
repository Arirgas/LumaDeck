#!/bin/bash
# Called by build.sh before signing the outer application bundle.
set -euo pipefail
app="${1:?Missing app bundle}"
arch="${2:?Missing target architecture}"
scratch="${3:?Missing SwiftPM build directory}"
configuration="${4:?Missing SwiftPM configuration}"
hostResources="$app/Contents/Resources"
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
if ! xcrun --find appintentsmetadataprocessor >/dev/null 2>&1; then
    echo "Full Xcode is required for Shortcuts extraction and Control Center. Building the main app only." >&2
    exit 0
fi
case "$configuration" in
    release) configurationName=Release ;;
    debug) configurationName=Debug ;;
    *) echo "Unsupported configuration: $configuration" >&2; exit 1 ;;
esac
sdk="$(xcrun --sdk macosx --show-sdk-path)"
sdkVersion="$(xcrun --sdk macosx --show-sdk-version)"
toolchain="$(dirname "$(dirname "$(dirname "$(xcrun --find swiftc)")")")"
xcodeVersion="$(xcodebuild -version | awk '/Build version/{print $3}')"
scratch="$(cd "$scratch" && pwd)"
temps="$(mktemp -d "$scratch/controls.XXXXXX")"
trap 'rm -rf "$temps"' EXIT
intents="$PWD/Sources/LumaDeck/AppIntents.swift"
controls="$PWD/Extensions/Controls"
printf '%s\n' "$intents" > "$temps/host.sources"
printf '%s\n' "$intents" "$controls/Controls.swift" > "$temps/widget.sources"

extract_actions() {
    local module="$1" resources="$2" minimum="$3" inputs="$4" constants="$5"
    xcrun appintentsmetadataprocessor \
        --output "$resources" --toolchain-dir "$toolchain" --module-name "$module" \
        --sdk-root "$sdk" --xcode-version "$xcodeVersion" --platform-family macOS \
        --deployment-target "$minimum" --target-triple "$arch-apple-macos$minimum" \
        --source-file-list "$inputs" --swift-const-vals-list "$constants" \
        --deployment-aware-processing --force
}

# The Xcode SwiftPM driver extracts the host metadata automatically in most
# versions. Some releases put only the compiler's .swiftconstvalues in intermediates.
if [[ ! -s "$hostResources/Metadata.appintents/extract.actionsdata" ]]; then
    objectDir="$scratch/out/Intermediates.noindex/LumaDeck.build/$configurationName/LumaDeck-p.build/Objects-normal/$arch"
    if [[ -d "$objectDir" ]]; then
        find "$objectDir" -type f -name '*.swiftconstvalues' -print | sort > "$temps/host.constants"
    else
        find "$scratch" -type f -name '*.swiftconstvalues' -path "*/$configuration/LumaDeck.build/*" -print | sort > "$temps/host.constants"
    fi
    if [[ ! -s "$temps/host.constants" ]]; then
        echo "No App Intents metadata produced by SwiftPM. Use the Xcode Swift build system." >&2
        exit 1
    fi
    extract_actions LumaDeck "$hostResources" 14.0 "$temps/host.sources" "$temps/host.constants"
fi
for action in OpenLumaSection LumaWriteBrightness LumaReadBrightness LumaApplyProfile LumaSetTemperature LumaClearAdjustments; do
    grep -Fq "$action" "$hostResources/Metadata.appintents/extract.actionsdata" || {
        echo "Shortcuts metadata missing: $action" >&2
        exit 1
    }
done

if (( ${sdkVersion%%.*} < 26 )); then
    echo "The installed SDK predates macOS 26 control widgets. Omitting LumaControls." >&2
    exit 0
fi
bundle="$app/Contents/PlugIns/LumaControls.appex"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
cp "$controls/Info.plist" "$bundle/Contents/Info.plist"
for lang in en ru; do
    mkdir -p "$bundle/Contents/Resources/$lang.lproj"
    cp "Resources/$lang.lproj/Localizable.strings" "$bundle/Contents/Resources/$lang.lproj/"
done
for key in CFBundleVersion CFBundleShortVersionString; do
    value="$(plutil -extract "$key" raw -o - "$app/Contents/Info.plist")"
    plutil -replace "$key" -string "$value" "$bundle/Contents/Info.plist"
done
plutil -lint "$bundle/Contents/Info.plist" "$controls/Controls.entitlements"
printf '%s\n' '["AppIntent","AppEntity","AppEnum","AppShortcutsProvider","EntityQuery","AppExtension"]' > "$temps/protocols.json"
printf '%s\n' "$temps/Controls.swiftconstvalues" > "$temps/widget.constants"
xcrun swiftc -parse-as-library -swift-version 5 -application-extension -D LUMADECK_CONTROLS \
    -module-name LumaControls -target "$arch-apple-macos26.0" -sdk "$sdk" \
    -whole-module-optimization -O -const-gather-protocols-list "$temps/protocols.json" \
    -emit-const-values-path "$temps/Controls.swiftconstvalues" \
    "$intents" "$controls/Controls.swift" -o "$bundle/Contents/MacOS/LumaControls"
extract_actions LumaControls "$bundle/Contents/Resources" 26.0 "$temps/widget.sources" "$temps/widget.constants"
grep -Fq 'OpenLumaSection' "$bundle/Contents/Resources/Metadata.appintents/extract.actionsdata"
signature=(--sign "${SIGN_IDENTITY:--}" --options runtime)
if [[ "${SIGN_IDENTITY:--}" != "-" ]]; then signature+=(--timestamp); fi
codesign --force "${signature[@]}" \
    --entitlements "$controls/Controls.entitlements" "$bundle"
codesign --verify --strict "$bundle"
