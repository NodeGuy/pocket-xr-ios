#!/bin/bash
# Xcode 26 for a workflow. On GitHub's Macs: the newest /Applications/Xcode_26*.app, chosen with xcode-select (they
# allow sudo). On a self-hosted Mac: the newest Xcode 26 in /Applications, whatever its name, chosen for this job only
# with DEVELOPER_DIR, so nothing on the machine changes and no sudo is asked for.
set -euo pipefail
XC=$(ls -d /Applications/Xcode_26*.app 2>/dev/null | sort -V | tail -1 || true)
if [ -n "$XC" ] && [ "${RUNNER_ENVIRONMENT:-}" = "github-hosted" ]; then
  echo "Using $XC"
  sudo xcode-select -s "$XC/Contents/Developer"
else
  # Xcode 26, the newest 26.x installed, whatever else is there: an app built with the iOS 27 SDK (Xcode 27) is offered
  # no external display by iOS 27.2 (build 8: no UIScreenDidConnectNotification, no external display scene), so the
  # glasses stay dark. A newer Xcode only when ALLOW_NEWER_XCODE=1.
  XC=""; BEST=""; FALLBACK=""
  for c in /Applications/Xcode*.app; do
    [ -d "$c" ] || continue
    v=$(DEVELOPER_DIR="$c/Contents/Developer" xcodebuild -version </dev/null 2>&1 || true)
    full=$(printf '%s\n' "$v" | sed -n 's/^Xcode \([0-9][0-9.]*\).*/\1/p' | head -1)
    major=${full%%.*}
    if [ "$major" = "26" ]; then
      if [ -z "$BEST" ] || [ "$(printf '%s\n%s\n' "$BEST" "$full" | sort -V | tail -1)" = "$full" ]; then BEST=$full; XC=$c; fi
      continue
    fi
    if [ -n "$major" ] && [ "$major" -gt 26 ]; then [ -n "$FALLBACK" ] || FALLBACK=$c; echo "$c: Xcode $full, not used while there is an Xcode 26"; continue; fi
    echo "$c: not usable: $(printf '%s' "$v" | head -2 | tr '\n' ' ')"
  done
  if [ -z "$XC" ] && [ -n "$FALLBACK" ]; then
    if [ "${ALLOW_NEWER_XCODE:-}" = "1" ]; then
      XC=$FALLBACK
      echo "::warning::No usable Xcode 26 in /Applications; using $XC. iOS 27.2 gives an app built with Xcode 27 no external display: the glasses stay dark."
    else
      echo "::error::No usable Xcode 26 in /Applications (only $FALLBACK). iOS 27.2 gives an app built with Xcode 27 no external display, so this build would not show on the glasses. Install Xcode 26, open it once and accept its licence, or set ALLOW_NEWER_XCODE=1."
      exit 1
    fi
  fi
  if [ -z "$XC" ]; then
    echo "::error::No usable Xcode 26 in /Applications: install it (developer.apple.com/download/all), open it once and accept its licence (sudo xcodebuild -license accept)."
    exit 1
  fi
  echo "Using $XC (this job only)"
  if [ -n "${GITHUB_ENV:-}" ]; then echo "DEVELOPER_DIR=$XC/Contents/Developer" >> "$GITHUB_ENV"; fi
  export DEVELOPER_DIR="$XC/Contents/Developer"
fi
xcodebuild -version
sw_vers
