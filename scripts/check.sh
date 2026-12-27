#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
app=.build/Finepin.app
plist="$app/Contents/Info.plist"
binary="$app/Contents/MacOS/Finepin"

plutil -lint "$plist" "$app/Contents/Resources/"{en,zh-Hans}.lproj/Localizable.strings
plutil -extract CFBundleIdentifier raw -expect string "$plist" | grep -Fx dev.finepin.app
plutil -extract CFBundleExecutable raw -expect string "$plist" | grep -Fx Finepin
plutil -extract LSUIElement raw -expect bool "$plist" | grep -Fx true
[[ -f "$binary" && -x "$binary" && ! -L "$binary" ]]
[[ "$(cd "$app/Contents/MacOS" && pwd -P)" == "$(pwd -P)/$app/Contents/MacOS" ]]
codesign --verify --strict -R='identifier "dev.finepin.app"' "$app"
shasum -a 256 "$binary"
if grep -RniE 'plonk|ostapondo' Sources Resources; then
    echo "legacy product branding found in Finepin sources or resources" >&2
    exit 1
fi

icon_count=$(find "$app/Contents/Resources/icon" -maxdepth 1 -type f -name '*.svg' | wc -l | tr -d ' ')
[[ "$icon_count" -eq 22 ]]
while IFS= read -r icon; do
    [[ -s "$icon" ]]
    grep -q '<svg' "$icon"
done < <(find "$app/Contents/Resources/icon" -maxdepth 1 -type f -name '*.svg' | sort)
