#!/bin/zsh
set -euo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd)"
build="$(mktemp -d "${TMPDIR:-/tmp/}macos-x-scroll-stitch.XXXXXX")"
trap 'rm -rf "$build"' EXIT
cd "$repo"
xcrun swiftc -O -swift-version 5 \
  Sources/MacOSX/Capture/ScrollStitcher.swift tools/scroll-stitch-regression.swift \
  -o "$build/scroll-stitch-regression"
"$build/scroll-stitch-regression"
