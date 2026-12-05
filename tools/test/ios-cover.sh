#!/usr/bin/env bash
# Line coverage of WaypointsKit sources from the last `make test-ios` run.
set -euo pipefail
: "${TEST_DERIVED:?}"
PROFILES="$TEST_DERIVED/coverage"
PRODUCTS="$TEST_DERIVED/Build/Products/Debug-iphonesimulator"
ls "$PROFILES"/*.profraw >/dev/null 2>&1 || { echo "run make test-ios first for Swift coverage"; exit 0; }
xcrun llvm-profdata merge -sparse "$PROFILES"/*.profraw -o "$PROFILES/merged.profdata"
objects=()
for b in "$PRODUCTS"/*Tests.xctest; do objects+=(-object "$b/$(basename "$b" .xctest)"); done
xcrun llvm-cov report -instr-profile "$PROFILES/merged.profdata" "${objects[@]:1}" \
  -ignore-filename-regex='(/Tests/|/checkouts/|DerivedSources|\.pb\.swift)' 2>/dev/null \
  | awk 'NR<=2 || /Sources\// || /^TOTAL/' | sed -E 's#^.*/Sources/##'
