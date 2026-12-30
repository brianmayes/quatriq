#!/bin/bash
# shots.sh: pictures of the main screens from the simulator, into the build folder's shots.
#   tools/shots.sh "iPhone 17" [light|dark]
cd "$(dirname "$0")/.."
[ -f tools/local.sh ] && . tools/local.sh   # where build files go on your own machine
OUT=${QUATRIQ_OUT:-build}
SIM=${1:-iPhone 17}; MODE=${2:-light}; TAG=$(echo "$SIM-$MODE" | tr ' ' '-')
APP="$OUT/dd/Build/Products/Debug-iphonesimulator/Quatriq.app"; ID=com.brianmayes.quatriq
mkdir -p "$OUT/shots"
xcrun simctl boot "$SIM" 2>/dev/null; xcrun simctl bootstatus "$SIM" -b > /dev/null
xcrun simctl ui "$SIM" appearance "$MODE"; xcrun simctl ui "$SIM" content_size "${TEXT:-large}"; [ -n "$TEXT" ] && TAG="$TAG-$TEXT"
xcrun simctl status_bar "$SIM" override --time 9:41 --batteryState charged --batteryLevel 100 2>/dev/null
xcrun simctl install "$SIM" "$APP"
shot() { local n=$1; shift
  xcrun simctl terminate "$SIM" $ID 2>/dev/null
  xcrun simctl launch "$SIM" $ID "$@" > /dev/null; sleep ${WAIT:-6}
  xcrun simctl io "$SIM" screenshot ${DISPLAY_ID:+--display=$DISPLAY_ID} "$OUT/shots/$TAG-$n.png" > /dev/null 2>&1 || echo "failed $n"; }
case "$SIM" in *Duo*) DISPLAY_ID=${DISPLAY_ID:-1};; esac  # 1 is the Duo's outer screen
G=${QUATRIQ_GCODE:?a sliced U1 file, for the layers screen}
shot empty
shot plate -sample YES
shot toolheads -sample YES -sheet toolheads
shot settings -sample YES -sheet settings
shot paint -sample YES -paint YES -tool brush -head 2
WAIT=11 shot layers -open "$G" -layer 38
shot printing -pretendPrinting YES
WAIT=16 shot sliced -sample YES -slice YES
[ -n "$PLATES" ] && shot plates -open "$PLATES"   # a 3MF with several plates
if [ -n "$U1" ]; then # reads a real U1: spools and camera only, never starts anything
  shot u1-plate -sample YES -connect "$U1"
  shot u1-toolheads -sample YES -connect "$U1" -sheet toolheads
  WAIT=14 shot u1-before -open "$G" -connect "$U1" -beforePrint YES
fi
xcrun simctl terminate "$SIM" $ID 2>/dev/null
[ -z "$KEEP" ] && xcrun simctl shutdown "$SIM"
echo done
