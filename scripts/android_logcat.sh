#!/usr/bin/env bash
# Follow Plezy's own log lines on a connected Android device.
#
#   scripts/android_logcat.sh [-s SERIAL] [PATTERN]
#
# Shows only lines from the app's uid, starting now. PATTERN is an extended
# regex that keeps matching lines, for example 'Backfill:' or 'Backfill:|MAL:'.
# Lines that look auth-related (tokens, OAuth redirects, authorization headers)
# are always dropped, so the output is safe to paste into a bug report or an
# agent session.
set -euo pipefail

package=com.edde746.plezy
serial=()
if [[ "${1:-}" == "-s" ]]; then
  serial=(-s "$2")
  shift 2
fi
pattern="${1:-.}"

adb=$(command -v adb || true)
if [[ -z "$adb" && -n "${ANDROID_HOME:-}" ]]; then adb="$ANDROID_HOME/platform-tools/adb"; fi
if [[ -z "$adb" || ! -x "$adb" ]]; then
  echo "adb not found; put platform-tools on PATH or set ANDROID_HOME" >&2
  exit 1
fi

uid=$("$adb" ${serial[@]+"${serial[@]}"} shell pm list packages -U "$package" | sed -n "s/^package:$package uid:\([0-9]*\).*/\1/p" | head -1)
if [[ -z "$uid" ]]; then
  echo "$package is not installed on the device" >&2
  exit 1
fi

"$adb" ${serial[@]+"${serial[@]}"} logcat -T 1 --uid="$uid" -v time |
  grep --line-buffered -E -- "$pattern" |
  grep --line-buffered -viE 'token|code=|authoriz|bearer|redirect|oauth|password|secret|cookie|verifier|pkce|access_|refresh'
