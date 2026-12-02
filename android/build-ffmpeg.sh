#!/bin/zsh
# Build FFmpeg 5.1 (static, arm64-v8a) for Android into Build/android-ffmpeg/dest, with the
# same options as the Mac/iOS builds (CMake/SetupFfmpeg.cmake, ios/build-ffmpeg.sh). Run once;
# android/build-engine.sh picks the libraries up when they exist.
#   android/build-ffmpeg.sh [path to ffmpeg-5.1 source]   default: ../../sm-rio/extern/ffmpeg-5.1
set -euo pipefail
HERE=${0:A:h}
ENGINE=${HERE:h}
source "$HERE/env.sh"
SRC=${1:-$ENGINE/extern/ffmpeg-5.1}
[[ -d $SRC ]] || SRC=$ENGINE/../sm-rio/extern/ffmpeg-5.1
OUT=$ENGINE/Build/android-ffmpeg
API=31
TC=$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/darwin-x86_64
SYSROOT=$TC/sysroot
mkdir -p "$OUT"
cd "$OUT"
"$SRC/configure" \
  --disable-autodetect --disable-avdevice --disable-avfilter --disable-devices --disable-doc \
  --disable-filters --disable-lzma --disable-network --disable-postproc --disable-programs \
  --disable-swresample --disable-bzlib --enable-pthreads --enable-static --enable-zlib --prefix=/ \
  --enable-pic --enable-cross-compile --target-os=android --arch=aarch64 --cpu=armv8-a --enable-neon \
  --cc="$TC/bin/aarch64-linux-android$API-clang" --cxx="$TC/bin/aarch64-linux-android$API-clang++" \
  --ar="$TC/bin/llvm-ar" --nm="$TC/bin/llvm-nm" --ranlib="$TC/bin/llvm-ranlib" --strip="$TC/bin/llvm-strip" \
  --sysroot="$SYSROOT" --extra-cflags="-fPIC -O3 -w" --extra-ldflags=""
make -j"$(sysctl -n hw.ncpu)"
make DESTDIR=./dest install
ls -la dest/lib
