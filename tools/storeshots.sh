#!/bin/bash
# storeshots.sh: the App Store pictures, from the simulator and the demo U1.   tools/storeshots.sh "iPhone 18 Pro Max"
cd "$(dirname "$0")/.."
[ -f tools/local.sh ] && . tools/local.sh
OUT=${QUATRIQ_OUT:-build}; SIM=${1:?which simulator}; ID=com.brianmayes.quatriq
D="$OUT/store/$(echo "$SIM" | tr -cd 'A-Za-z0-9')"; mkdir -p "$D"
xcrun simctl boot "$SIM" 2>/dev/null; xcrun simctl bootstatus "$SIM" -b > /dev/null
xcrun simctl ui "$SIM" appearance light
xcrun simctl status_bar "$SIM" override --time 9:41 --batteryState charged --batteryLevel 100 --wifiBars 3 --cellularBars 4 2>/dev/null
xcrun simctl install "$SIM" "$OUT/dd/Build/Products/Debug-iphonesimulator/Quatriq.app"
shot() { local n=$1 w=$2; shift 2
  xcrun simctl terminate "$SIM" $ID 2>/dev/null; xcrun simctl launch "$SIM" $ID "$@" > /dev/null; sleep "$w"
  xcrun simctl io "$SIM" screenshot "$D/$n.png" > /dev/null 2>&1 || echo "failed $n"; }
shot plate 8 -sample YES -demoU1 YES
shot paint 8 -sample YES -demoU1 YES -paint YES -tool brush -head 2
shot move 9 -sample YES -demoU1 YES -move YES -copies 4
shot layers 30 -sample YES -demoU1 YES -slice YES -supports YES -layer 330
shot printing 90 -sample YES -demoU1 YES -slice YES -supports YES -demoPrint YES
shot advanced 8 -sample YES -demoU1 YES -sheet settings -advancedSettings YES
shot about 8 -sheet about
xcrun simctl terminate "$SIM" $ID 2>/dev/null; xcrun simctl shutdown "$SIM"; echo done
