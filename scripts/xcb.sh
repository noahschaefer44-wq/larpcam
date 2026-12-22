#!/usr/bin/env bash
# Runs xcodebuild, keeps the full log on disk and prints only what matters.
# Usage: scripts/xcb.sh <any xcodebuild arguments>
#   scripts/xcb.sh -scheme App -destination 'generic/platform=iOS Simulator' build
# XCB_LINES (default 30) limits the printed errors. The exit code is xcodebuild's.
set -uo pipefail

command -v xcodebuild >/dev/null || { echo "xcodebuild not found: needs macOS with Xcode" >&2; exit 127; }

lines="${XCB_LINES:-30}"
dir="${TMPDIR:-/tmp}/xcb"
mkdir -p "$dir"
log="$dir/$(date +%Y%m%d-%H%M%S)-$$.log"

xcodebuild "$@" >"$log" 2>&1
code=$?

if [ "$code" -eq 0 ]; then echo "xcodebuild: OK"; else echo "xcodebuild: FAILED (exit $code)"; fi
grep -E 'Executed [0-9]+ tests?|Test run with [0-9]+ tests?' "$log" | sed 's/^[[:space:]]*//' | tail -1
if [ "$code" -ne 0 ]; then
  found=$(grep -E "(error|fatal error): |Test Case .* failed|✘ Test |^ld: |Undefined symbol" "$log" | awk '!seen[$0]++')
  if [ -n "$found" ]; then
    printf '%s\n' "$found" | head -n "$lines"
    total=$(printf '%s\n' "$found" | wc -l | tr -d ' ')
    [ "$total" -le "$lines" ] || echo "... $((total - lines)) more"
  else
    tail -n 15 "$log"
  fi
fi
echo "warnings: $(grep 'warning: ' "$log" | sort -u | wc -l | tr -d ' '), log: $log"
exit "$code"
