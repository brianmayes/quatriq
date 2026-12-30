#!/bin/bash
# check.sh: runs the tests and builds the app. Writes what happened to check.log in the build folder.
#   tools/check.sh          tests + app
#   tools/check.sh tests    just the tests
#   tools/check.sh app      just the app
cd "$(dirname "$0")/.."
[ -f tools/local.sh ] && . tools/local.sh   # where build files go on your own machine
OUT=${QUATRIQ_OUT:-build}
mkdir -p "$OUT"
WHAT=${1:-all}
{
  if [ "$WHAT" != app ]; then
    echo "== tests"
    swift test --scratch-path "$OUT/spm" 2>&1 | grep -E "error:|recorded an issue|REAL|Test run|failed" | sort -u
  fi
  if [ "$WHAT" != tests ]; then
    echo "== app"
    xcodebuild -project App/Quatriq.xcodeproj -scheme Quatriq -configuration Debug \
      -destination 'generic/platform=iOS Simulator' -derivedDataPath "$OUT/dd" build 2>&1 \
      | grep -E "error:|warning: .*Quatriq/|BUILD (SUCCEEDED|FAILED)" | sort -u
  fi
  echo "== finished"
} > "$OUT/check.log" 2>&1
