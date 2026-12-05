#!/usr/bin/env bash
# Runs "$@" holding the machine-wide iOS lock: one xcodebuild or simulator session at a time,
# since every build shares .build/DerivedData (AGENTS.md). Parallel agents wait here.
set -euo pipefail
lock="$(cd "$(dirname "$0")/../.." && pwd)/.build/ios.lock"
mkdir -p "$(dirname "$lock")"
if [ "${WP_LOCK_HELD:-}" = "$lock" ]; then exec "$@"; fi
until mkdir "$lock" 2>/dev/null; do
  pid=$(cat "$lock/pid" 2>/dev/null || true)
  if [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null; then rm -rf "$lock"; continue; fi
  sleep 5
done
echo $$ > "$lock/pid"
trap 'rm -rf "$lock"' EXIT
export WP_LOCK_HELD="$lock"
"$@"
