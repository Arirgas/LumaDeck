#!/bin/bash
# Ship a signed arm64 build. Submit only on an explicit --submit.
# All Apple credentials stay in the developer's notarytool Keychain profile.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# != 1 || "$1" != --submit ]]; then
    echo "Usage: NOTARY_PROFILE=<Keychain profile> Scripts/notarize.sh --submit" >&2
    exit 2
fi
: "${NOTARY_PROFILE:?Provide a notarytool Keychain profile}"
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
app="build/release-arm64/LumaDeck.app"
extension="$app/Contents/PlugIns/LumaControls.appex"
version="$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
[[ -d "$extension" ]]
run="build/notary/$version"
mkdir -p "$run"
name="LumaDeck-$version-arm64"
Scripts/check-native.sh "$app" arm64
team=""
for target in "$app" "$extension"; do
    [[ "$(plutil -extract CFBundleShortVersionString raw "$target/Contents/Info.plist")" == "$version" ]]
    codesign --verify --strict "$target"
    details="$(codesign -dvvv "$target" 2>&1)"
    grep -q '^Authority=Developer ID Application:' <<<"$details"
    grep -q '^Timestamp=' <<<"$details"
    grep -q '(runtime)' <<<"$details"
    current="$(sed -n 's/^TeamIdentifier=//p' <<<"$details")"
    [[ -n "$current" && ( -z "$team" || "$team" == "$current" ) ]]
    team="$current"
done
if LC_ALL=C grep -RalE '/Users/|/var/folders/' "$app/Contents"; then
    echo 'Found a local build path in the bundle.' >&2
    exit 1
fi
# Reuse an existing submission only for the exact same signed code.
read_cdhash() {
    local value
    value="$(codesign -dvvvv "$1" 2>&1 | sed -n 's/^CDHash=//p')"
    [[ "$value" =~ ^[a-fA-F0-9]{40}$ ]] || return 1
    printf '%s\n' "$value"
}
main_digest="$(read_cdhash "$app")"
extension_digest="$(read_cdhash "$extension")"
cdhashes="$(printf '%s\n' "$main_digest" "$extension_digest")"
if [[ -f "$run/submission.json" ]]; then
    [[ "$(cat "$run/cdhashes")" == "$cdhashes" ]] || {
        echo 'A different build was already submitted for this version.' >&2
        exit 1
    }
else
    echo "$cdhashes" > "$run/cdhashes"
    ditto -c -k --keepParent "$app" "$run/$name-submit.zip"
    xcrun notarytool submit "$run/$name-submit.zip" --keychain-profile "$NOTARY_PROFILE" \
        --no-wait --output-format json > "$run/receipt.tmp"
    plutil -extract id raw "$run/receipt.tmp" >/dev/null
    mv "$run/receipt.tmp" "$run/submission.json"
fi
job="$(plutil -extract id raw "$run/submission.json")"
echo "Apple submission $job"
xcrun notarytool wait "$job" --keychain-profile "$NOTARY_PROFILE" --timeout 20m
xcrun notarytool log "$job" --keychain-profile "$NOTARY_PROFILE" > "$run/apple-log.json"
state="$(plutil -extract status raw "$run/apple-log.json")"
echo "Apple status $state"
[[ "$state" == Accepted ]]
[[ "$(plutil -extract sha256 raw "$run/apple-log.json" | tr '[:upper:]' '[:lower:]')" == "$(shasum -a 256 "$run/$name-submit.zip" | awk '{print $1}')" ]]
for digest in "$main_digest" "$extension_digest"; do
    grep -Fq "$digest" "$run/apple-log.json" || { echo "Missing ticket entry" >&2; exit 1; }
done
xcrun stapler staple "$app"
xcrun stapler validate "$app"
ditto -c -k --keepParent "$app" "$run/$name.zip"
check="$(mktemp -d "$run/verify.XXXXXX")"
trap 'rm -rf "$check"' EXIT
ditto -x -k "$run/$name.zip" "$check"
Scripts/check-native.sh "$check/LumaDeck.app" arm64
xcrun stapler validate "$check/LumaDeck.app"
spctl --assess --type execute --verbose=4 "$check/LumaDeck.app"
(cd "$run" && shasum -a 256 "$name.zip" > "$name.sha256" && cat "$name.sha256")
