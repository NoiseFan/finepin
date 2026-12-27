#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
test_binary="$(mktemp -t finepin-magnifier-test).$RANDOM"
cleanup() {
    rm -f "$test_binary"
}
trap cleanup EXIT

xcrun swiftc -swift-version 6 Sources/FinepinMagnifier.swift Tests/FinepinMagnifierTests.swift -o "$test_binary"
"$test_binary"
