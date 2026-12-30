#!/bin/bash
# touch.sh: installs the app in the simulator, taps and draws on it for real, and saves the pictures it takes.
#   tools/touch.sh [iPhone 17] [testName]
cd "$(dirname "$0")/.."
[ -f tools/local.sh ] && . tools/local.sh   # where build files go on your own machine
OUT=${QUATRIQ_OUT:-build}; SIM=${1:-iPhone 17}; ONLY=${2:+-only-testing:Touch/Touch/$2}
xcrun simctl boot "$SIM" 2>/dev/null; xcrun simctl bootstatus "$SIM" -b > /dev/null
xcrun simctl uninstall "$SIM" com.brianmayes.quatriq 2>/dev/null
xcrun simctl install "$SIM" "$OUT/dd/Build/Products/Debug-iphonesimulator/Quatriq.app"
R="$OUT/touch-$(date +%H%M%S).xcresult"
export TEST_RUNNER_THINGS="$PWD/screenshots/three-things.3mf"
export TEST_RUNNER_AWAY=${AWAY:-}; [ -z "$AWAY" ] && unset TEST_RUNNER_AWAY
xcodebuild test -project tools/touch/Touch.xcodeproj -scheme Touch -destination "platform=iOS Simulator,name=$SIM" -derivedDataPath "$OUT/touch-dd" -parallel-testing-enabled NO -resultBundlePath "$R" $ONLY 2>&1 | grep -E "error|failed|passed|TEST" | sort -u
D="$OUT/shots/touch"; mkdir -p "$D"; [ -n "$(ls "$D")" ] && rm -f "$D"/*
xcrun xcresulttool export attachments --path "$R" --output-path "$D" > /dev/null
python3 - "$D" <<'PY'
import json, os, sys
d = sys.argv[1]
for t in json.load(open(d + '/manifest.json')):
    for a in t['attachments']:
        os.rename(f"{d}/{a['exportedFileName']}", f"{d}/{a['suggestedHumanReadableName'].split('_')[0]}.png")
PY
ls "$D"; echo TOUCH-END
