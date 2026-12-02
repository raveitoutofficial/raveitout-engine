#!/bin/zsh
# Build the APK, install it on the connected phone (USB or wireless adb) and launch it.
#   ./build-and-run.sh [--no-run] [--release]
set -euo pipefail
HERE=${0:A:h}
source "$HERE/env.sh"
cd "$HERE"
VARIANT=Debug; [[ " $* " == *" --release "* ]] && VARIANT=Release
# Phone on both USB and Wi-Fi shows up twice: pick one (Wi-Fi first) unless ANDROID_SERIAL is set.
if [[ -z ${ANDROID_SERIAL:-} ]]; then
  DEVICES=(${(f)"$(adb devices | awk 'NR>1 && $2=="device" {print $1}')"})
  (( ${#DEVICES} )) || { echo "No phone found (adb devices)."; exit 1; }
  export ANDROID_SERIAL=${${(M)DEVICES:#*:*}[1]:-${DEVICES[1]}}
fi
echo "Phone: $ANDROID_SERIAL"
"$HERE/build-engine.sh" | tail -1
./gradlew -q assemble$VARIANT
APK=app/build/outputs/apk/${VARIANT:l}/app-${VARIANT:l}.apk
adb install -r "$APK"
[[ " $* " == *" --no-run "* ]] && exit 0
adb shell am start -n io.github.raveitoutofficial.raveitout/android.app.NativeActivity
adb logcat -c; adb logcat -s RaveItOut:V
