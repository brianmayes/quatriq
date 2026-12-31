# Quatriq

A slicer for the Snapmaker U1, on iPhone and iPad. Open a model, see it in the colors that are loaded, paint it, slice it,
check the layers and print. No computer and no cloud.

The slicing is [OrcaSlicer](https://github.com/OrcaSlicer/OrcaSlicer)'s own engine running on the phone, with
[Snapmaker Orca](https://github.com/Snapmaker/OrcaSlicer)'s U1 profiles. Quatriq is an independent app, not made by or connected with
Snapmaker or the OrcaSlicer team.

Help and questions: [printroomhq.com/quatriq](https://printroomhq.com/quatriq/)

## What works, and how it was checked

| Part | Checked how |
| --- | --- |
| Slicing (`Engine/Bridge`, OrcaCore 2.5.4 with `Engine/Patches`) | Against Snapmaker Orca 2.4.3 with `tools/compare.sh`: two small two-color models at six layer heights, and one with supports. Lengths, flow and speeds come out nearly the same. The purge tower is smaller, so prints are 3 to 10% shorter. Big models haven't been compared |
| Profiles (`tools/snapmaker-profiles.py`) | Copied from Snapmaker Orca 2.4.3. A test looks for every one the app can ask for, and every filament was sliced on both plates |
| Hard files (`tools/hard-files.py`) | 58 jobs: painted, huge, plate-filling, open, inside out, several plates. 50 slice, 8 are refused with a reason |
| Advanced settings: 371 for the print, 103 for each filament | Every one changed and sliced on its own: one refusal (vase mode in two colors) and no crash |
| Moving, copies, Auto-Rotate, painting, midair warning | Unit tests, and taps in the simulator |
| Themes (`Theme.swift`, `Room.swift`) | A test measures that words and buttons can be read in all seven, light and dark, whatever spool is loaded. `tools/themes.sh` for looking |
| Printing | A real U1: small, flat PLA parts, up to two colors |
| Status, spools, camera | A real U1 |
| Away from home, through Tailscale | A real U1 through a Raspberry Pi. The PC command hasn't been tried |
| Raise the Plate | A real U1, once, after a finished print |
| Pause, resume, stop | Only against `tools/fake-u1.py`, a pretend U1 |

## Not done or not tried

- Nothing tall, nothing with supports and no PETG has been printed yet.
- 0.4 mm nozzles only, and no printer settings (start G-code, speed limits).
- The Advanced screens don't gray out settings that another setting turns off.
- No PET: Snapmaker has no U1 profile for it.

## Building

You need a Mac with Xcode 26 or later, cmake, ninja, autoconf, automake and libtool.

1. Pick a folder with no spaces in its path and `export QUATRIQ_BUILD=/that/folder`.
2. Get and build OrcaCore there, with this repo's patch:

   ```
   git clone --branch core-v2.5.4-r1 https://github.com/h3ckman/OrcaCore "$QUATRIQ_BUILD/OrcaCore"
   git -C "$QUATRIQ_BUILD/OrcaCore" apply "$PWD"/Engine/Patches/*.patch
   (cd "$QUATRIQ_BUILD/OrcaCore" && ./build_core.sh -P ios -o "$QUATRIQ_BUILD/core")
   ```
3. `tools/build-engine.sh` makes `Engine/QuatriqEngine.xcframework`. It also refreshes the U1 profiles, which needs Snapmaker Orca
   in the Applications folder. They're already in the repo, so you can take out that line.
4. `tools/check.sh` runs the tests and builds the app. To put it on your own phone, open `App/Quatriq.xcodeproj` and set your team.

## License

[AGPL-3.0](LICENSE), because OrcaSlicer's engine is. Copyright 2026 Brian Mayes. The engine's own authors and licenses are listed in
`App/Quatriq/Resources/Notices.txt`, which is also in the app under About.
