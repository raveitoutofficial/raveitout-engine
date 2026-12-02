#!/bin/zsh
# Build the game engine (static libraries) for Android arm64 into Build/android.
set -euo pipefail
HERE=${0:A:h}
ENGINE=${HERE:h}
source "$HERE/env.sh"
CM=$ANDROID_HOME/cmake/3.31.6/bin
if [[ ! -f $ENGINE/Build/android/build.ninja ]]; then
  "$CM/cmake" -S "$ENGINE" -B "$ENGINE/Build/android" -G Ninja -DCMAKE_MAKE_PROGRAM="$CM/ninja" \
    -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
    -DCMAKE_TOOLCHAIN_FILE="$ANDROID_NDK_HOME/build/cmake/android.toolchain.cmake" \
    -DANDROID_ABI=arm64-v8a -DANDROID_PLATFORM=31 -DANDROID_STL=c++_shared \
    -DCMAKE_BUILD_TYPE=Release -DWITH_FFMPEG=OFF
fi
"$CM/ninja" -C "$ENGINE/Build/android"
