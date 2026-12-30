#!/bin/bash
# SPDX-License-Identifier: AGPL-3.0-only
# build-engine.sh: makes Engine/QuatriqEngine.xcframework from OrcaCore's build and our bridge, and copies Snapmaker Orca's U1
# profiles into the app. Needs cmake and ninja, and OrcaCore built first:
#   git clone --branch core-v2.5.4-r1 https://github.com/h3ckman/OrcaCore && OrcaCore/build_core.sh -P ios -o core
#   cd OrcaCore; git apply ../Engine/Patches/*.patch      before build_core.sh
#   tools/build-engine.sh [simulator] [device]     both when none is named
set -e; set -o pipefail
export PATH=/opt/homebrew/bin:$PATH
cd "$(dirname "$0")/.."
[ -f tools/local.sh ] && . tools/local.sh
export QUATRIQ_BUILD; ROOT=${QUATRIQ_BUILD:?the folder that holds OrcaCore and core, with no spaces in its path}
SLICES=${*:-simulator device}
ARGS=()
for s in $SLICES; do
  sdk=iphonesimulator; [ "$s" = device ] && sdk=iphoneos
  cmake -S Engine/Bridge -B "$ROOT/quatriq-bridge/$s" -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT=$sdk \
    -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=18.0 -DCMAKE_PREFIX_PATH="$ROOT/core/$s/deps/OrcaSlicer_dep/usr/local" \
    -DCMAKE_FIND_ROOT_PATH="$ROOT/core/$s/deps/OrcaSlicer_dep/usr/local" -DCMAKE_FIND_ROOT_PATH_MODE_PACKAGE=BOTH -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=BOTH -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=BOTH \
    -DCMAKE_IGNORE_PREFIX_PATH="/opt/homebrew;/usr/local;/opt/local" > "$ROOT/bridge-$s.log" 2>&1 || { tail -25 "$ROOT/bridge-$s.log"; exit 1; }
  cmake --build "$ROOT/quatriq-bridge/$s" >> "$ROOT/bridge-$s.log" 2>&1 || { grep -E "error|Undefined|ld:" "$ROOT/bridge-$s.log" | head -40; exit 1; }
  ARGS+=(-framework "$ROOT/quatriq-bridge/$s/QuatriqEngine.framework" -debug-symbols "$ROOT/quatriq-bridge/$s/QuatriqEngine.framework.dSYM")
  echo "$s: $(du -sh "$ROOT/quatriq-bridge/$s/QuatriqEngine.framework" | cut -f1)"
done
mkdir -p _retired
[ -d Engine/QuatriqEngine.xcframework ] && mv Engine/QuatriqEngine.xcframework "_retired/QuatriqEngine-$(date +%m%d%H%M%S).xcframework"
xcodebuild -create-xcframework "${ARGS[@]}" -output Engine/QuatriqEngine.xcframework | tail -1
python3 tools/snapmaker-profiles.py "" "$ROOT/OrcaCore/resources" App/Quatriq/Resources/Orca
python3 tools/orca-settings.py "$ROOT/OrcaCore/src/slic3r/GUI/Tab.cpp" App/Quatriq/Resources/Orca/settings.json
python3 tools/notices.py
echo "engine ready"
