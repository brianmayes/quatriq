#!/bin/bash
# themes.sh: every theme on every kind of screen, light and dark, for looking over.   tools/themes.sh ["iPhone 17"] [scene ...]
cd "$(dirname "$0")/.."
[ -f tools/local.sh ] && . tools/local.sh
OUT=${QUATRIQ_OUT:-build}; SIM=${1:-iPhone 17}; shift; SCENES=${*:-plate}; ID=com.brianmayes.quatriq
D="$OUT/themes/$(echo "$SIM" | tr -cd 'A-Za-z0-9')"; mkdir -p "$D"
xcrun simctl boot "$SIM" 2>/dev/null; xcrun simctl bootstatus "$SIM" -b > /dev/null; xcrun simctl ui "$SIM" appearance light
xcrun simctl install "$SIM" "$OUT/dd/Build/Products/Debug-iphonesimulator/Quatriq.app"
for s in $SCENES; do case $s in
  plate) A="-sample YES -demoU1 YES"; W=6;; themes) A="-sample YES -demoU1 YES -sheet themes"; W=10;; settings) A="-sample YES -demoU1 YES -sheet settings"; W=7;;
  open) A="-open $FILE -demoU1 YES"; W=8;; cut) A="-open $FILE -slice YES"; W=${WAIT:-30};;
  move) A="-sample YES -demoU1 YES -move YES -copies 3"; W=8;; before) A="-sample YES -demoU1 YES -slice YES -beforePrint YES"; W=24;; printing) A="-pretendPrinting YES"; W=6;; layers) A="-sample YES -demoU1 YES -slice YES -supports YES -layer 330"; W=26;; esac
  for t in ${THEMES:-studio glass gold blueprint carbon night spool}; do for a in ${MODES:-light dark}; do [ $t$a = nightlight ] && continue
    xcrun simctl launch --terminate-running-process "$SIM" $ID $A -theme $t -appearance $a ${EXTRA} > /dev/null; sleep $W
    xcrun simctl io "$SIM" screenshot ${DISPLAY_ID:+--display=$DISPLAY_ID} "$D/$s-$t-$a$TAG.png" > /dev/null 2>&1; done; done; done
xcrun simctl terminate "$SIM" $ID; [ -z "$KEEP" ] && xcrun simctl shutdown "$SIM"; echo THEMES-DONE
