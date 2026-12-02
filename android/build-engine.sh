#!/bin/zsh
# Build the game engine (static libraries) for Android arm64 into Build/android.
set -euo pipefail
HERE=${0:A:h}
ENGINE=${HERE:h}
source "$HERE/env.sh"
CM=$ANDROID_HOME/cmake/3.31.6/bin
# (Re)configure on first run, or once FFmpeg (android/build-ffmpeg.sh) exists but the
# cached configuration was made without it.
FF=$ENGINE/Build/android-ffmpeg/dest/lib/libavcodec.a
CACHE=$ENGINE/Build/android/CMakeCache.txt
if [[ ! -f $ENGINE/Build/android/build.ninja ]] || { [[ -f $FF ]] && ! grep -q '^HAS_FFMPEG_ANDROID:INTERNAL=1' $CACHE; }; then
  "$CM/cmake" -S "$ENGINE" -B "$ENGINE/Build/android" -G Ninja -DCMAKE_MAKE_PROGRAM="$CM/ninja" \
    -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
    -DCMAKE_TOOLCHAIN_FILE="$ANDROID_NDK_HOME/build/cmake/android.toolchain.cmake" \
    -DANDROID_ABI=arm64-v8a -DANDROID_PLATFORM=31 -DANDROID_STL=c++_shared \
    -DCMAKE_BUILD_TYPE=Release -DWITH_FFMPEG=ON
fi
"$CM/ninja" -C "$ENGINE/Build/android"
