#!/bin/bash
set -euo pipefail
app="${1:?Specify LumaDeck.app}"
expected="${2:-arm64}"
main="$app/Contents/MacOS/LumaDeck"
test -x "$main"
count=0
while IFS= read -r -d '' binary; do
    if /usr/bin/file -b "$binary" | grep -q 'Mach-O'; then
        arches="$(/usr/bin/lipo -archs "$binary")"
        if [[ "$arches" != "$expected" ]]; then
            echo "Unexpected architecture ($arches) in $binary" >&2
            exit 1
        fi
        printf '%s  %s\n' "$arches" "$binary"
        count=$((count+1))
    fi
done < <(find "$app/Contents" -type f -print0)
test "$count" -ge 1
codesign --verify --deep --strict --verbose=2 "$app"
