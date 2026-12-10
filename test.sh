#!/bin/zsh
# Builds and runs the tests for the cadence and the display queue reserve, using the real recordings in Tests/data.
set -euo pipefail
cd "${0:A:h}"

out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
swiftc -O -swift-version 5 -target arm64-apple-macos26.0 Sources/BorderRepair.swift Sources/Cadence.swift Sources/Reserve.swift Tests/main.swift -o "$out/tests"
"$out/tests"
