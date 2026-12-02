#!/bin/zsh
# Build the APK, install it on the connected phone (USB or wireless adb) and launch it.
#   ./build-and-run.sh [--no-run] [--release]
set -euo pipefail
HERE=${0:A:h}
source "$HERE/env.sh"
cd "$HERE"
VARIANT=Debug; [[ " $* " == *" --release "* ]] && VARIANT=Release
./gradlew -q assemble$VARIANT
APK=app/build/outputs/apk/${VARIANT:l}/app-${VARIANT:l}.apk
adb install -r "$APK"
[[ " $* " == *" --no-run "* ]] && exit 0
adb shell am start -n io.github.raveitoutofficial.raveitout/android.app.NativeActivity
adb logcat -c; adb logcat -s RaveItOut:V
