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
