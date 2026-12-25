#!/bin/bash
# Core tests (GGUF parsing, quality labels, cron JSON extraction).
# Uses swiftc directly so it works with the Xcode Command Line Tools alone —
# SwiftPM's manifest sandbox and the Swift Testing macro plugin are not available here.
set -euo pipefail
tmp="$(mktemp -d)"
export TMPDIR="$tmp"
trap 'rm -rf "$tmp"' EXIT
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
swiftc -swift-version 5 -target "$(uname -m)-apple-macos13.0" \
  -o "$tmp/tests" \
  "$ROOT"/Sources/Quality.swift "$ROOT"/Sources/GGUF.swift "$ROOT"/Sources/Util.swift "$ROOT"/Sources/Probes.swift "$ROOT"/Sources/Horizon.swift "$ROOT"/Sources/Drives.swift "$ROOT"/Sources/Learning.swift "$ROOT"/Sources/Power.swift \
  "$ROOT"/Tests/core_tests.swift "$ROOT"/Tests/main.swift -framework AppKit -framework IOKit
"$tmp/tests"
