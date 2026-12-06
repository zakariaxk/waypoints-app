#!/usr/bin/env bash
# `make test-ios` (PRD 7.5): builds every WaypointsKit test bundle, then runs each one with
# xctest inside the simulator. Spawning xctest directly skips xcodebuild's test runner, which
# stalls for tens of minutes on this 8 GB machine. ONLY=<Module>Tests runs one bundle.
# Coverage profiles land in $TEST_DERIVED/coverage for `make cover`.
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${TEST_DERIVED:?}" "${SIMULATOR:=iPhone 16}"
PLATFORM=/Applications/Xcode.app/Contents/Developer/Platforms/iPhoneSimulator.platform/Developer
PRODUCTS="$TEST_DERIVED/Build/Products/Debug-iphonesimulator"
PROFILES="$TEST_DERIVED/coverage"

echo "==> build-for-testing"
(cd ios/Packages/WaypointsKit && xcodebuild build-for-testing -scheme WaypointsKit \
  -destination "platform=iOS Simulator,name=$SIMULATOR" -derivedDataPath "$TEST_DERIVED" \
  -skipPackagePluginValidation COMPILER_INDEX_STORE_ENABLE=NO -enableCodeCoverage YES -quiet)

xcrun simctl boot "$SIMULATOR" 2>/dev/null || true
xcrun simctl bootstatus "$SIMULATOR" -b >/dev/null
rm -rf "$PROFILES" && mkdir -p "$PROFILES" .build/results
export SIMCTL_CHILD_DYLD_FRAMEWORK_PATH="$PRODUCTS:$PRODUCTS/PackageFrameworks:$PLATFORM/Library/Frameworks"
export SIMCTL_CHILD_DYLD_LIBRARY_PATH="$PRODUCTS:$PLATFORM/usr/lib"
export SIMCTL_CHILD_LLVM_PROFILE_FILE="$PROFILES/%p.profraw"
# WAYPOINTS_TEST_* (e.g. WAYPOINTS_TEST_SUPABASE_URL, WAYPOINTS_TEST_SUPABASE_ANON_KEY,
# WAYPOINTS_TEST_GATEWAY_URL) reach the tests; live-stack suites skip without them.
while IFS='=' read -r k v; do export "SIMCTL_CHILD_$k=$v"; done < <(env | grep '^WAYPOINTS_TEST_' || true)

failed=()
for bundle in "$PRODUCTS"/*Tests.xctest; do
  name=$(basename "$bundle" .xctest)
  [ -n "${ONLY:-}" ] && [ "$name" != "$ONLY" ] && continue
  # A bundle whose Tests folder was deleted lingers in DerivedData; skip it.
  [ -d "ios/Packages/WaypointsKit/Tests/$name" ] || continue
  log=".build/results/$name.log"
  status=0
  # A bundle that runs past BUNDLE_TIMEOUT seconds (default 600) is killed and fails: a wedged
  # test must not hold the machine-wide lock.
  xcrun simctl spawn "$SIMULATOR" "$PLATFORM/Library/Xcode/Agents/xctest" "$bundle" >"$log" 2>&1 &
  pid=$!
  ( sleep "${BUNDLE_TIMEOUT:-600}"; pkill -f "Agents/xctest $bundle" 2>/dev/null; kill "$pid" 2>/dev/null
    echo "Fatal error: bundle timed out after ${BUNDLE_TIMEOUT:-600} s" >>"$log" ) &
  watchdog=$!
  wait "$pid" || status=$?
  kill "$watchdog" 2>/dev/null || true; wait "$watchdog" 2>/dev/null || true
  # Swift Testing marks a skipped test (a live suite without the stack) with ✘ too.
  if [ "$status" -ne 0 ] || grep -vE ' skipped(\.|:.*)$' "$log" | grep -qE '✘|error:|Fatal error'; then
    failed+=("$name"); echo "FAIL $name"; grep -vE ' skipped(\.|:.*)$' "$log" | grep -E '✘|error:|Fatal error|Expectation failed|Terminating' | head -40 || true
  else
    echo "PASS $name ($(grep -oE 'Test run with [0-9]+ tests?' "$log" | grep -oE '[0-9]+' || echo 0) tests)"
  fi
done
[ ${#failed[@]} -eq 0 ] || { echo "test-ios: ${#failed[@]} bundle(s) failed: ${failed[*]}"; exit 1; }
echo "test-ios: all bundles passed"
