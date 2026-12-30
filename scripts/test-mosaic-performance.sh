#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
xcrun swiftc -swift-version 6 -O -parse-as-library Sources/FinepinCore/*.swift \
    Tests/FinepinCoreTests/MosaicReference.swift Tests/MosaicBenchmark.swift -o "$temp/benchmark"
"$temp/benchmark"
