#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
swift test --disable-sandbox --scratch-path .build/test
