#!/bin/bash
set -euo pipefail

PROJECT_DIR=$(cd "$(dirname "$0")/.." && pwd -P)
RUNNER_DIR="$PROJECT_DIR/.build/e2e"
RUNNER="$RUNNER_DIR/finepin-e2e"
SOURCE="$PROJECT_DIR/E2E/FinepinE2E.swift"
MANIFEST="$PROJECT_DIR/E2E/plans.json"

mkdir -p "$RUNNER_DIR"
if [[ ! -x "$RUNNER" || "$SOURCE" -nt "$RUNNER" || "$MANIFEST" -nt "$RUNNER" ]]; then
    xcrun swiftc -swift-version 6 -parse-as-library -module-cache-path "$RUNNER_DIR/ModuleCache" \
        -framework AppKit -framework ApplicationServices "$SOURCE" -o "$RUNNER"
fi

export FINEPIN_E2E_ROOT="$PROJECT_DIR"
exec "$RUNNER" "$@"
