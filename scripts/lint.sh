#!/usr/bin/env bash
set -euo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd -P)
default_root=$(cd "$script_dir/.." && pwd -P)
default_config="$script_dir/lint.conf"

root="$default_root"
config="$default_config"
self_test=false

usage() {
    cat <<'EOF'
Usage: scripts/lint.sh [--root PATH] [--config PATH] [--self-test]

Lint Swift sources, localized resources, and configured project text in PATH.
New forced unwraps, casts, tries and implicit unwraps fail in production Swift.
Chinese/CJK characters are rejected outside explicitly exempted locales. With
--self-test, also run the checked-in passing and failing fixtures.
EOF
}

while (($# > 0)); do
    case "$1" in
        --root)
            (($# >= 2)) || { echo "lint: --root requires a path" >&2; exit 2; }
            root=$(cd "$2" && pwd -P)
            shift 2
            ;;
        --config)
            (($# >= 2)) || { echo "lint: --config requires a path" >&2; exit 2; }
            config=$(cd "$(dirname "$2")" && pwd -P)/$(basename "$2")
            shift 2
            ;;
        --self-test)
            self_test=true
            shift
            ;;
        --help|-h)
            usage
            exit 0
            ;;
        *)
            echo "lint: unknown argument: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

[[ -d "$root" ]] || { echo "lint: root does not exist: $root" >&2; exit 2; }
[[ -f "$config" ]] || { echo "lint: config does not exist: $config" >&2; exit 2; }

config_value() {
    local key="$1"
    awk -F= -v key="$key" '
        /^[[:space:]]*#/ { next }
        /^[[:space:]]*[^=[:space:]][^=]*=/ {
            name = $1
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", name)
            if (name == key) {
                value = substr($0, index($0, "=") + 1)
                gsub(/^[[:space:]]+|[[:space:]]+$/, "", value)
                print value
                exit
            }
        }
    ' "$config"
}

swift_source_dir=$(config_value swift_source_dir)
resource_dir=$(config_value resource_dir)
locales_csv=$(config_value locales)
chinese_scan_paths_csv=$(config_value chinese_scan_paths)
chinese_scan_files_csv=$(config_value chinese_scan_files)
chinese_exclude_paths_csv=$(config_value chinese_exclude_paths)
chinese_exempt_locale_dirs_csv=$(config_value chinese_exempt_locale_dirs)

[[ -n "$swift_source_dir" ]] || { echo "lint: config is missing swift_source_dir" >&2; exit 2; }
[[ -n "$resource_dir" ]] || { echo "lint: config is missing resource_dir" >&2; exit 2; }
[[ -n "$locales_csv" ]] || { echo "lint: config is missing locales" >&2; exit 2; }
[[ -n "$chinese_scan_paths_csv" ]] || { echo "lint: config is missing chinese_scan_paths" >&2; exit 2; }
[[ -n "$chinese_exclude_paths_csv" ]] || { echo "lint: config is missing chinese_exclude_paths" >&2; exit 2; }
[[ -n "$chinese_exempt_locale_dirs_csv" ]] || { echo "lint: config is missing chinese_exempt_locale_dirs" >&2; exit 2; }

swift_root="$root/$swift_source_dir"
resource_root="$root/$resource_dir"
IFS=',' read -r -a locales <<< "$locales_csv"
for index in "${!locales[@]}"; do
    locales[$index]=$(printf '%s' "${locales[$index]}" | sed 's/^ *//; s/ *$//')
done
IFS=',' read -r -a chinese_scan_paths <<< "$chinese_scan_paths_csv"
for index in "${!chinese_scan_paths[@]}"; do
    chinese_scan_paths[$index]=$(printf '%s' "${chinese_scan_paths[$index]}" | sed 's/^ *//; s/ *$//')
done
IFS=',' read -r -a chinese_scan_files <<< "$chinese_scan_files_csv"
for index in "${!chinese_scan_files[@]}"; do
    chinese_scan_files[$index]=$(printf '%s' "${chinese_scan_files[$index]}" | sed 's/^ *//; s/ *$//')
done
IFS=',' read -r -a chinese_exclude_paths <<< "$chinese_exclude_paths_csv"
for index in "${!chinese_exclude_paths[@]}"; do
    chinese_exclude_paths[$index]=$(printf '%s' "${chinese_exclude_paths[$index]}" | sed 's/^ *//; s/ *$//')
done
IFS=',' read -r -a chinese_exempt_locale_dirs <<< "$chinese_exempt_locale_dirs_csv"
for index in "${!chinese_exempt_locale_dirs[@]}"; do
    chinese_exempt_locale_dirs[$index]=$(printf '%s' "${chinese_exempt_locale_dirs[$index]}" | sed 's/^ *//; s/ *$//')
done

failure_count=0
check_count=0

pass() {
    check_count=$((check_count + 1))
    printf 'PASS %s\n' "$1"
}

fail() {
    failure_count=$((failure_count + 1))
    printf 'FAIL %s\n' "$1" >&2
}

check_text_file() {
    local file="$1"
    local relative=${file#"$root"/}
    local output

    if output=$(grep -n '[[:blank:]]$' "$file" 2>/dev/null); then
        fail "$relative: trailing whitespace"$'\n'"$output"
    fi
    if output=$(grep -n $'\t' "$file" 2>/dev/null); then
        fail "$relative: tab character"$'\n'"$output"
    fi
    if [[ -s "$file" ]] && [[ $(tail -c 1 "$file" | od -An -t x1 | tr -d ' \n') != 0a ]]; then
        fail "$relative: missing final newline"
    fi
}

is_exempt_chinese_file() {
    local relative="$1"
    local locale
    local excluded_path

    for excluded_path in "${chinese_exclude_paths[@]}"; do
        [[ -n "$excluded_path" ]] || continue
        [[ "$relative" == "$excluded_path" || "$relative" == "$excluded_path/"* ]] && return 0
    done

    for locale in "${chinese_exempt_locale_dirs[@]}"; do
        [[ "$relative" == "Resources/$locale/"* || "$relative" == */Resources/"$locale/"* ]] && return 0
    done
    return 1
}

check_for_chinese_characters() {
    local file="$1"
    local relative=${file#"$root"/}
    local output
    local status

    is_exempt_chinese_file "$relative" && return 0

    # Use explicit Han ideograph blocks. Perl's platform Unicode property alias
    # may classify shared punctuation such as U+00B7 as Han on system runtimes.
    if output=$(CHINESE_RELATIVE="$relative" perl -CSD -ne '
        if (/([\x{3400}-\x{4DBF}\x{4E00}-\x{9FFF}\x{F900}-\x{FAFF}])/u) {
            chomp;
            print "$ENV{CHINESE_RELATIVE}:$. match=$1 content=$_\n";
            $found = 1;
        }
        END { exit($found ? 1 : 0) }
    ' "$file" 2>&1); then
        return 0
    else
        status=$?
    fi

    if ((status == 1)); then
        fail "$relative: Han ideograph found"$'\n'"$output"
    else
        fail "$relative: Chinese character scan failed"$'\n'"$output"
    fi
}

check_configured_chinese_paths() {
    local scan_path
    local file
    local scan_root

    for scan_path in "${chinese_scan_paths[@]}"; do
        [[ -n "$scan_path" ]] || continue
        scan_root="$root/$scan_path"
        if [[ -f "$scan_root" ]]; then
            check_for_chinese_characters "$scan_root"
        elif [[ -d "$scan_root" ]]; then
            while IFS= read -r -d '' file; do
                check_for_chinese_characters "$file"
            done < <(find "$scan_root" -type f -print0 | sort -z)
        fi
    done

    for scan_path in "${chinese_scan_files[@]}"; do
        [[ -n "$scan_path" ]] || continue
        scan_root="$root/$scan_path"
        [[ -f "$scan_root" ]] && check_for_chinese_characters "$scan_root"
    done

    return 0
}

parse_swift_file() {
    local file="$1"
    local relative=${file#"$root"/}
    local diagnostics
    if diagnostics=$(xcrun swiftc -frontend -parse -swift-version 6 "$file" 2>&1); then
        pass "$relative: Swift syntax"
    else
        fail "$relative: Swift syntax"$'\n'"$diagnostics"
    fi
}

extract_keys() {
    awk '
        /^[[:space:]]*"[^"\\]+"[[:space:]]*=/ {
            line = $0
            sub(/^[[:space:]]*"/, "", line)
            sub(/"[[:space:]]*=.*$/, "", line)
            print line
        }
    ' "$1"
}

extract_sorted_keys() {
    extract_keys "$1" | sort -u
}

check_locale_file_set() {
    local locale="$1"
    local locale_root="$resource_root/$locale"
    local relative

    if [[ ! -d "$locale_root" ]]; then
        fail "Resources/$locale: locale directory is missing"
        return
    fi

    while IFS= read -r -d '' file; do
        relative=${file#"$locale_root"/}
        printf '%s\n' "$relative"
    done < <(find "$locale_root" -type f -name '*.strings' -print0 | sort -z)
}

check_localized_files() {
    local first_locale=${locales[0]}
    local first_root="$resource_root/$first_locale"
    local locale
    local relative
    local file
    local baseline
    local current
    local duplicate_keys

    for locale in "${locales[@]}"; do
        while IFS= read -r -d '' file; do
            relative=${file#"$resource_root/$locale"/}
            check_text_file "$file"
            if plutil -lint "$file" >/dev/null 2>&1; then
                pass "Resources/$locale/$relative: strings syntax"
            else
                fail "Resources/$locale/$relative: invalid strings syntax"
            fi

            duplicate_keys=$(extract_keys "$file" | sort | uniq -d)
            if [[ -n "$duplicate_keys" ]]; then
                fail "Resources/$locale/$relative: duplicate localization key(s): $duplicate_keys"
            else
                pass "Resources/$locale/$relative: unique localization keys"
            fi
        done < <(find "$resource_root/$locale" -type f -name '*.strings' -print0 2>/dev/null | sort -z)
    done

    if [[ ! -d "$first_root" ]]; then
        return
    fi
    while IFS= read -r -d '' file; do
        relative=${file#"$first_root"/}
        baseline=$(extract_sorted_keys "$file")
        for locale in "${locales[@]:1}"; do
            file="$resource_root/$locale/$relative"
            if [[ ! -f "$file" ]]; then
                fail "Resources/$locale/$relative: missing localized file"
                continue
            fi
            current=$(extract_sorted_keys "$file")
            if [[ "$baseline" == "$current" ]]; then
                pass "Resources/$relative: locale key parity ($first_locale/$locale)"
            else
                fail "Resources/$relative: locale key mismatch ($first_locale/$locale)"$'\nexpected:'$'\n'"$baseline"$'\nactual:'$'\n'"$current"
            fi
        done
    done < <(find "$first_root" -type f -name '*.strings' -print0 | sort -z)

    for locale in "${locales[@]:1}"; do
        while IFS= read -r relative; do
            [[ -z "$relative" ]] && continue
            [[ -f "$first_root/$relative" ]] || fail "Resources/$first_locale/$relative: missing localized file"
        done < <(check_locale_file_set "$locale")
    done
}

run_lint() {
    local file host
    local -a swift_files=()

    [[ -d "$swift_root" ]] || { fail "$swift_source_dir: source directory is missing"; return; }
    [[ -d "$resource_root" ]] || { fail "$resource_dir: resource directory is missing"; return; }

    while IFS= read -r -d '' file; do
        check_text_file "$file"
        parse_swift_file "$file"
        swift_files+=("$file")
    done < <(find "$swift_root" -type f -name '*.swift' -print0 | sort -z)

    host=$(dirname "$(xcrun -f swift)")/../lib/swift/host
    if ((${#swift_files[@]} == 0)); then
        fail "$swift_source_dir: no Swift files to check"
    elif [[ ! -d "$host/SwiftParser.swiftmodule" || ! -d "$host/SwiftSyntax.swiftmodule" ]]; then
        fail "SwiftParser and SwiftSyntax required from the active Xcode toolchain"
    elif xcrun swift -I "$host" -L "$host" -Xlinker -rpath -Xlinker "$host" \
        "$script_dir/lint-force.swift" "$swift_root" "${swift_files[@]}"; then
        pass "$swift_source_dir: no new force operations"
    else
        fail "$swift_source_dir: Swift force check failed"
    fi

    check_localized_files
    check_configured_chinese_paths
}

run_lint

if ((failure_count == 0)); then
    pass "lint root: $root"
    printf 'Lint passed (%d checks).\n' "$check_count"
else
    printf 'Lint failed (%d failure(s), %d checks).\n' "$failure_count" "$check_count" >&2
    exit 1
fi

if [[ "$self_test" == true ]]; then
    fixtures_dir="$script_dir/fixtures"

    check_fixture_details() {
        local name="$1" output="$2"
        local character phrase force_hits
        case "$name" in
            valid)
                grep -Fxq "PASS lint root: $fixtures_dir/valid" <<< "$output"
                ;;
            syntax-error)
                # A tool failure followed by a force violation has both FAIL
                # headers. Require swiftc and SwiftParser to agree on this file.
                local file="$fixtures_dir/syntax-error/Sources/Fixture.swift"
                [[ "$output" =~ "FAIL Sources/Fixture.swift: Swift syntax"$'\n'"$file:4:"[0-9]+": error: " &&
                    "$output" != *": error: [no-force]"* ]] &&
                    grep -Fxq "$file: error: SwiftParser could not check force operations" <<< "$output"
                ;;
            chinese)
                character=$(printf '\344\270\255')
                phrase=$(printf '\344\270\255\346\226\207 fixture')
                grep -Fxq "Sources/Fixture.swift:4 match=$character content=    let title = \"$phrase\"" <<< "$output"
                ;;
            force)
                force_hits=$(sed -n 's/^.*Sources\/\([^:]*:[0-9]*\):[0-9]*: error: \[no-force\].*/\1/p' <<< "$output")
                [[ "$force_hits" == 'CaptureSettingsView.swift:5
Fixture.swift:2
Fixture.swift:4
Fixture.swift:5
Fixture.swift:6
Fixture.swift:7
LivePinStream.swift:6' ]]
                ;;
        esac
    }

    run_fixture() {
        local name="$1" expected_failures="${2:-}" expected_status=1
        local output failures status=0
        if [[ "$name" == valid ]]; then
            expected_status=0
        fi

        output=$("$script_dir/lint.sh" --root "$fixtures_dir/$name" --config "$config" 2>&1) || status=$?
        failures=$(sed -n '/^FAIL /p' <<< "$output")
        if [[ "$status" != "$expected_status" || "$failures" != "$expected_failures" ]] ||
            ! check_fixture_details "$name" "$output"; then
            printf '%s\n' "$output" >&2
            fail "self-test/$name: unexpected exit or diagnostics (expected=$expected_status, exit=$status)"
        elif [[ "$name" == valid ]]; then
            printf 'PASS self-test/%s: accepted\n' "$name"
        else
            printf 'PASS self-test/%s: rejected\n' "$name"
        fi
    }

    run_fixture valid
    run_fixture invalid 'FAIL Sources/Fixture.swift: tab character
FAIL Resources/Localizable.strings: locale key mismatch (en.lproj/zh-Hans.lproj)'
    run_fixture duplicate-key 'FAIL Resources/en.lproj/Localizable.strings: duplicate localization key(s): fixture.title'
    run_fixture syntax-error 'FAIL Sources/Fixture.swift: Swift syntax
FAIL Sources: Swift force check failed'
    run_fixture chinese 'FAIL Sources/Fixture.swift: Han ideograph found'
    run_fixture force 'FAIL Sources: Swift force check failed'

    if ((failure_count == 0)); then
        printf 'Self-test passed.\n'
    else
        printf 'Self-test failed (%d failure(s)).\n' "$failure_count" >&2
        exit 1
    fi
fi
