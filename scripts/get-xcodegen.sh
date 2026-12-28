#!/bin/bash
# XcodeGen for a workflow, without Homebrew: its official release, pinned and checked, unpacked into the job's own
# temporary folder and put on the job's PATH. Nothing is installed on the machine, so a self-hosted Mac stays as it was.
set -euo pipefail
VERSION=2.49.1
SHA256=85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b
DIR="${RUNNER_TEMP:-$(mktemp -d)}/xcodegen-$VERSION"
rm -rf "$DIR"
mkdir -p "$DIR"
curl -sSfL -o "$DIR/xcodegen.zip" "https://github.com/yonaskolb/XcodeGen/releases/download/$VERSION/xcodegen.zip"
echo "$SHA256  $DIR/xcodegen.zip" | shasum -a 256 -c -
unzip -q "$DIR/xcodegen.zip" -d "$DIR"
# The binary finds its setting presets in ../share next to bin, as unpacked.
if [ -n "${GITHUB_PATH:-}" ]; then echo "$DIR/xcodegen/bin" >> "$GITHUB_PATH"; fi
"$DIR/xcodegen/bin/xcodegen" --version
