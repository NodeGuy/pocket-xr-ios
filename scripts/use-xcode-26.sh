#!/bin/bash
# Xcode 26 or newer for a workflow. On GitHub's Macs: the newest /Applications/Xcode_26*.app, chosen with xcode-select (they
# allow sudo). On a self-hosted Mac: the Xcode installed from the App Store, chosen for this job only with DEVELOPER_DIR,
# so nothing on the machine changes and no sudo is asked for.
set -euo pipefail
XC=$(ls -d /Applications/Xcode_26*.app 2>/dev/null | sort -V | tail -1 || true)
if [ -n "$XC" ] && [ "${RUNNER_ENVIRONMENT:-}" = "github-hosted" ]; then
  echo "Using $XC"
  sudo xcode-select -s "$XC/Contents/Developer"
else
  XC=""
  for c in /Applications/Xcode.app /Applications/Xcode-beta.app /Applications/Xcode_26*.app /Applications/Xcode-26*.app; do
    [ -d "$c" ] || continue
    v=$(DEVELOPER_DIR="$c/Contents/Developer" xcodebuild -version </dev/null 2>&1 || true)
    major=$(printf '%s\n' "$v" | sed -n 's/^Xcode \([0-9][0-9]*\).*/\1/p' | head -1)
    if [ -n "$major" ] && [ "$major" -ge 26 ]; then XC=$c; break; fi
    echo "$c: not usable: $(printf '%s' "$v" | head -2 | tr '\n' ' ')"
  done
  if [ -z "$XC" ]; then
    echo "No usable Xcode 26 or newer in /Applications: install it from the App Store, open it once and accept its licence (sudo xcodebuild -license accept)."
    exit 1
  fi
  echo "Using $XC (this job only)"
  if [ -n "${GITHUB_ENV:-}" ]; then echo "DEVELOPER_DIR=$XC/Contents/Developer" >> "$GITHUB_ENV"; fi
  export DEVELOPER_DIR="$XC/Contents/Developer"
fi
xcodebuild -version
sw_vers
