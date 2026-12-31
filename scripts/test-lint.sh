#!/usr/bin/env bash
set -euo pipefail

# Exercise --self-test against disposable fixtures, never the working tree.
scripts=$(cd "$(dirname "$0")" && pwd -P)
sandbox=$(mktemp -d "${TMPDIR:-/tmp}/finepin-lint.XXXXXXXX")
trap 'rm -rf "$sandbox"' EXIT
cp "$scripts"/{lint.sh,lint.conf,lint-force.swift} "$sandbox/"
cp -R "$scripts/fixtures" "$sandbox/"
cd "$sandbox"
failures=0

check_self_test() {
    local label="$1" fixture="${2:-}" status=0 output
    output=$(bash lint.sh --root fixtures/valid --self-test 2>&1) || status=$?
    if [[ -n "$fixture" ]]; then
        rm -rf "fixtures/$fixture"
        cp -R "$scripts/fixtures/$fixture" fixtures/
    fi
    if [[ -z "$fixture" ]]; then
        if [[ "$status" == 0 && "$output" == *"Self-test passed."* &&
              "$output" == *"PASS self-test/valid: accepted"* &&
              "$output" == *"PASS self-test/duplicate-key: rejected"* ]]; then
            printf 'PASS %s (exit=%d)\n' "$label" "$status"
            return
        fi
    elif [[ "$status" == 1 && "$output" == *"FAIL self-test/$fixture:"* &&
            "$output" != *"PASS self-test/$fixture:"* && "$output" != *"Self-test passed."* ]]; then
        printf 'PASS %s (exit=%d, rejected %s)\n' "$label" "$status" "$fixture"
        return
    fi
    printf 'FAIL %s (exit=%d)\n%s\n' "$label" "$status" "$output" >&2
    failures=$((failures + 1))
}

check_self_test "valid and genuine violations"

rm -rf fixtures/duplicate-key
check_self_test "missing fixture" duplicate-key
strings=Resources/en.lproj/Localizable.strings
cp "fixtures/invalid/$strings" "fixtures/duplicate-key/$strings"
check_self_test "wrong rule" duplicate-key
chinese=Resources/zh-Hans.lproj/Localizable.strings
cp "fixtures/duplicate-key/$strings" "fixtures/duplicate-key/$chinese"
cp "fixtures/valid/$strings" "fixtures/duplicate-key/$strings"
check_self_test "wrong locale" duplicate-key
for file in "$strings" "$chinese"; do
    sed 's/fixture.title/fixture.titleExtra/g' "$scripts/fixtures/duplicate-key/$file" > "fixtures/duplicate-key/$file"
done
check_self_test "wrong duplicate key" duplicate-key
cp "fixtures/valid/$strings" "fixtures/invalid/$strings"
check_self_test "missing key mismatch despite tab" invalid
mv fixtures/syntax-error/Sources/{Fixture,Other}.swift
check_self_test "syntax error in wrong file" syntax-error
sed '4s/ fixture/ changed/' "$scripts/fixtures/chinese/Sources/Fixture.swift" > fixtures/chinese/Sources/Fixture.swift
sed -n '4p' "$scripts/fixtures/chinese/Sources/Fixture.swift" >> fixtures/chinese/Sources/Fixture.swift
check_self_test "Chinese match and content on different lines" chinese

# A tool failure and a force violation can produce the same two FAIL headers
# and an error on line 4, even though the source parses successfully.
syntax_file=fixtures/syntax-error/Sources/Fixture.swift
sed '4s/let title =$/let title = Int("1")!/' "$scripts/$syntax_file" > "$syntax_file"
xcrun swiftc -frontend -parse -swift-version 6 "$syntax_file"
cat > xcrun <<'WRAPPER'
#!/usr/bin/env bash
set -euo pipefail
if [[ "$1" == swiftc && "${!#}" == */syntax-error/Sources/Fixture.swift ]]; then
    echo 'swiftc unavailable' >&2
    exit 2
fi
exec /usr/bin/xcrun "$@"
WRAPPER
chmod +x xcrun
PATH="$PWD:$PATH" check_self_test "force diagnostic after compiler failure" syntax-error

# Keep the real failure headers, altering only the compiler detail or exit code.
mv lint.sh driver.sh
cat > lint.sh <<'WRAPPER'
#!/usr/bin/env bash
set -euo pipefail
status=0
output=$(bash ./driver.sh "$@" 2>&1) || status=$?
if [[ "$2" == */syntax-error && -f omit-diagnostic ]]; then
    sed '/:4:[0-9]*: error: /d' <<< "$output"
elif [[ "$2" == */syntax-error && -f omit-parser ]]; then
    sed '/: error: SwiftParser /d' <<< "$output"
else
    printf '%s\n' "$output"
fi
if [[ "$2" == */duplicate-key && -f wrong-exit && "$status" == 1 ]]; then
    exit 2
fi
exit "$status"
WRAPPER
chmod +x lint.sh
touch omit-diagnostic
check_self_test "missing compiler diagnostic" syntax-error
mv omit-diagnostic omit-parser
check_self_test "missing SwiftParser diagnostic" syntax-error
mv omit-parser wrong-exit
check_self_test "wrong exit with correct diagnostic" duplicate-key

((failures == 0))
