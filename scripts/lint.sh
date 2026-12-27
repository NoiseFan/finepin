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

Lint the Swift sources and localized resources in PATH. With --self-test,
also run the checked-in passing and failing fixtures.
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

[[ -n "$swift_source_dir" ]] || { echo "lint: config is missing swift_source_dir" >&2; exit 2; }
[[ -n "$resource_dir" ]] || { echo "lint: config is missing resource_dir" >&2; exit 2; }
[[ -n "$locales_csv" ]] || { echo "lint: config is missing locales" >&2; exit 2; }

swift_root="$root/$swift_source_dir"
resource_root="$root/$resource_dir"
IFS=',' read -r -a locales <<< "$locales_csv"
for index in "${!locales[@]}"; do
    locales[$index]=$(printf '%s' "${locales[$index]}" | sed 's/^ *//; s/ *$//')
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
    local file

    [[ -d "$swift_root" ]] || { fail "$swift_source_dir: source directory is missing"; return; }
    [[ -d "$resource_root" ]] || { fail "$resource_dir: resource directory is missing"; return; }

    while IFS= read -r -d '' file; do
        check_text_file "$file"
        parse_swift_file "$file"
    done < <(find "$swift_root" -type f -name '*.swift' -print0 | sort -z)

    check_localized_files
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
    valid_fixture="$fixtures_dir/valid"
    invalid_fixture="$fixtures_dir/invalid"
    duplicate_fixture="$fixtures_dir/duplicate-key"
    syntax_fixture="$fixtures_dir/syntax-error"

    run_fixture() {
        local name="$1"
        local fixture_root="$2"
        local expected_status="$3"
        local output
        local status=0

        output=$("$script_dir/lint.sh" --root "$fixture_root" --config "$config" 2>&1) || status=$?
        if [[ "$expected_status" == success && "$status" -eq 0 ]]; then
            printf 'PASS self-test/%s: accepted\n' "$name"
        elif [[ "$expected_status" == failure && "$status" -ne 0 ]]; then
            printf 'PASS self-test/%s: rejected\n' "$name"
        else
            printf '%s\n' "$output" >&2
            fail "self-test/$name: expected $expected_status (exit=$status)"
        fi
    }

    run_fixture valid "$valid_fixture" success
    run_fixture invalid "$invalid_fixture" failure
    run_fixture duplicate-key "$duplicate_fixture" failure
    run_fixture syntax-error "$syntax_fixture" failure

    if ((failure_count == 0)); then
        printf 'Self-test passed.\n'
    else
        printf 'Self-test failed (%d failure(s)).\n' "$failure_count" >&2
        exit 1
    fi
fi
