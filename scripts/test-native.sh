#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

mkdir -p .build
minimum=$(plutil -extract LSMinimumSystemVersion raw native/Info.plist)

# Compile all production native files EXCEPT main.swift together with native Swift tests.
prod_sources=()
for f in native/*.swift; do
  [[ "$(basename "$f")" == "main.swift" ]] && continue
  prod_sources+=("$f")
done

test_sources=(tests/*Checks.swift tests/TestMain.swift)
swiftc -swift-version 5 -target "arm64-apple-macos$minimum" \
  "${prod_sources[@]}" "${test_sources[@]}" \
  -o .build/jarvis-native-tests

.build/jarvis-native-tests
