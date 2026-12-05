#!/usr/bin/env bash
# `make test-ui` (PRD 7.5): every screen in tools/test/screens/*.json opens on preview data,
# stays up, and its accessibility tree passes tools/test/ui_assert.py. One screenshot and one
# tree per screen land in .build/ui-shots/. ONLY=name[,name] runs a subset. BUILD=0 reuses the app.
# (xcodebuild's XCUITest runner never starts on this 8 GB machine, so the app dumps its own tree.)
set -euo pipefail
cd "$(dirname "$0")/../.."
SIMULATOR=${SIMULATOR:-iPhone 16}
BUNDLE_ID=${BUNDLE_ID:-app.waypoints.ios}
DERIVED_DATA=${DERIVED_DATA:-$HOME/Library/Developer/Xcode/DerivedData/Waypoints}
APP="$DERIVED_DATA/Build/Products/Debug-iphonesimulator/Waypoints.app"
OUT=.build/ui-shots

if [ "${BUILD:-1}" != "0" ] || [ ! -d "$APP" ]; then
  make generate >/dev/null
  (cd ios && xcodebuild -project Waypoints.xcodeproj -scheme Waypoints \
    -destination "platform=iOS Simulator,name=$SIMULATOR" -derivedDataPath "$DERIVED_DATA" \
    -skipPackagePluginValidation COMPILER_INDEX_STORE_ENABLE=NO -quiet build)
fi
xcrun simctl boot "$SIMULATOR" 2>/dev/null || true
xcrun simctl bootstatus "$SIMULATOR" -b >/dev/null
xcrun simctl status_bar "$SIMULATOR" override --time "9:41" --batteryState charged --batteryLevel 100 \
  --cellularBars 4 --wifiBars 3 >/dev/null 2>&1 || true
xcrun simctl install "$SIMULATOR" "$APP"
xcrun simctl privacy "$SIMULATOR" grant location "$BUNDLE_ID" >/dev/null 2>&1 || true
xcrun simctl location "$SIMULATOR" set "${LOCATION:-39.9387,-75.0230}" >/dev/null 2>&1 || true
TMP="$(xcrun simctl get_app_container "$SIMULATOR" "$BUNDLE_ID" data)/tmp"
mkdir -p "$OUT"

names=$(python3 -c 'import json,os,glob;s={k:v for f in sorted(glob.glob("tools/test/screens/*.json")) for k,v in json.load(open(f)).items()};o=os.environ.get("ONLY","");print("\n".join(n for n in s if not o or n in o.split(",")))')
fails=0
for name in $names; do
  args=$(python3 -c 'import json,sys,glob;s={k:v for f in glob.glob("tools/test/screens/*.json") for k,v in json.load(open(f)).items()}[sys.argv[1]];print(" ".join(s.get("args",[])))' "$name")
  route=$(python3 -c 'import json,sys,glob;s={k:v for f in glob.glob("tools/test/screens/*.json") for k,v in json.load(open(f)).items()}[sys.argv[1]];print(s.get("open",sys.argv[1]))' "$name")
  # A screen gets a second launch before it counts as failed: under memory pressure the
  # simulator occasionally kills a fresh launch before it settles.
  for attempt in 1 2; do
    xcrun simctl terminate "$SIMULATOR" "$BUNDLE_ID" >/dev/null 2>&1 || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do
      xcrun simctl spawn "$SIMULATOR" launchctl list 2>/dev/null | grep -q "$BUNDLE_ID" || break
      sleep 1
    done
    rm -f "$TMP/uicheck.json"
    # shellcheck disable=SC2086
    xcrun simctl launch "$SIMULATOR" "$BUNDLE_ID" -wp-preview -wp-uicheck -wp-open "waypoints://debug/$route" $args >/dev/null
    for _ in $(seq 1 90); do [ -s "$TMP/uicheck.json" ] && break; sleep 0.5; done
    sleep 1
    alive=1
    xcrun simctl spawn "$SIMULATOR" launchctl list 2>/dev/null | grep -q "$BUNDLE_ID" || alive=0
    xcrun simctl io "$SIMULATOR" screenshot "$OUT/$name.png" >/dev/null 2>&1 || true
    [ -s "$TMP/uicheck.json" ] && cp "$TMP/uicheck.json" "$OUT/$name.json" || rm -f "$OUT/$name.json"
    if python3 tools/test/ui_assert.py "$name" "$alive" > "$OUT/$name.result"; then break; fi
    [ "$attempt" = 1 ] && echo "retry $name: $(cat "$OUT/$name.result")"
  done
  cat "$OUT/$name.result"
  grep -q '^PASS' "$OUT/$name.result" || fails=$((fails + 1))
done
echo "test-ui: $fails screen(s) failed; screenshots in $OUT"
[ "$fails" -eq 0 ]
