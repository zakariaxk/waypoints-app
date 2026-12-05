#!/usr/bin/env bash
# Line coverage of WaypointsKit sources from the last `make test-ios` run: per module, then
# per file. Views are counted too, so SwiftUI-heavy feature modules read low; logic modules
# are the ones held to the PRD 7.5 target.
set -euo pipefail
: "${TEST_DERIVED:?}"
PROFILES="$TEST_DERIVED/coverage"
PRODUCTS="$TEST_DERIVED/Build/Products/Debug-iphonesimulator"
ls "$PROFILES"/*.profraw >/dev/null 2>&1 || { echo "run make test-ios first for Swift coverage"; exit 0; }
xcrun llvm-profdata merge -sparse "$PROFILES"/*.profraw -o "$PROFILES/merged.profdata"
objects=()
for b in "$PRODUCTS"/*Tests.xctest; do
  n=$(basename "$b" .xctest)
  [ -d "ios/Packages/WaypointsKit/Tests/$n" ] || continue
  objects+=(-object "$b/$n")
done
xcrun llvm-cov report -instr-profile "$PROFILES/merged.profdata" "${objects[@]:1}" \
  -ignore-filename-regex='(/Tests/|/checkouts/|DerivedSources|\.pb\.swift)' 2>/dev/null | python3 -c '
import sys, collections
mods = collections.defaultdict(lambda: [0, 0]); files = []
for line in sys.stdin:
    f = line.split()
    if len(f) < 10 or not f[0].endswith(".swift"): continue
    path = f[0].split("Sources/")[-1]
    lines, missed = int(f[7]), int(f[8])
    mods[path.split("/")[0]][0] += lines; mods[path.split("/")[0]][1] += missed
    files.append((path, lines, missed))
print("module".ljust(22) + "lines".rjust(8) + "cover".rjust(8))
tl = tm = 0
for m, (l, x) in sorted(mods.items(), key=lambda kv: -(1 - kv[1][1] / max(kv[1][0], 1))):
    tl += l; tm += x
    print(f"{m:<22}{l:>8}{100 * (l - x) / max(l, 1):>7.1f}%")
print("TOTAL".ljust(22) + f"{tl:>8}{100 * (tl - tm) / max(tl, 1):>7.1f}%")
print()
for p, l, x in sorted(files):
    print(f"{p:<70}{l:>7}{100 * (l - x) / max(l, 1):>7.1f}%")
'
