#!/bin/bash
# SPDX-License-Identifier: AGPL-3.0-only
# moves.sh: pictures of the Move panel in the simulator.   tools/moves.sh "iPhone 17" [light|dark]     TEXT=accessibility-large for big text
cd "$(dirname "$0")/.."; 
[ -f tools/local.sh ] && . tools/local.sh   # where build files go on your own machine
OUT=${QUATRIQ_OUT:-build}; SIM=${1:-iPhone 17}; MODE=${2:-light}; ID=com.brianmayes.quatriq
D="$OUT/shots/moves-$(echo "$SIM-$MODE-$TEXT" | tr ' ' '-')"; mkdir -p "$D"
xcrun simctl boot "$SIM" 2>/dev/null; xcrun simctl bootstatus "$SIM" -b > /dev/null
xcrun simctl ui "$SIM" appearance "$MODE"; xcrun simctl ui "$SIM" content_size "${TEXT:-large}"
xcrun simctl status_bar "$SIM" override --time 9:41 --batteryState charged --batteryLevel 100 2>/dev/null
xcrun simctl install "$SIM" "$OUT/dd/Build/Products/Debug-iphonesimulator/Quatriq.app"
case "$SIM" in *Duo*) DISPLAY_ID=${DISPLAY_ID:-1};; esac
shot() { local n=$1; shift; xcrun simctl terminate "$SIM" $ID 2>/dev/null; xcrun simctl launch "$SIM" $ID "$@" > /dev/null; sleep ${WAIT:-6}; xcrun simctl io "$SIM" screenshot ${DISPLAY_ID:+--display=$DISPLAY_ID} "$D/$n.png" > /dev/null 2>&1; }
T="$PWD/screenshots/three-things.3mf"; G="$PWD/screenshots/Quatriq Tag.3mf"
shot 1 -sample YES; shot 2 -open "$G" -move YES -page Turn; shot 3 -open "$G" -move YES -page Copies -copies 12; shot 4 -open "$T" -move YES -page Turn; shot 5 -open "$T" -move YES -page Size -pick 1; shot 6 -open "$G" -move YES -copies 6 -moved YES
xcrun simctl terminate "$SIM" $ID; xcrun simctl ui "$SIM" appearance light; xcrun simctl ui "$SIM" content_size large; [ -z "$KEEP" ] && xcrun simctl shutdown "$SIM"
echo "$D"
