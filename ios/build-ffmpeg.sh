#!/bin/zsh
# Build FFmpeg 5.1 (static, arm64) for iOS into Build/ios-ffmpeg/dest, using the
# same source and options as the Mac build (CMake/SetupFfmpeg.cmake). Run once;
# the engine's iOS CMake picks the libraries up when they exist.
#   ./build-ffmpeg.sh [path to ffmpeg-5.1 source]   default: ../../sm-rio/extern/ffmpeg-5.1
set -euo pipefail
HERE=${0:A:h}
ENGINE=${HERE:h}
SRC=${1:-$ENGINE/extern/ffmpeg-5.1}
[[ -d $SRC ]] || SRC=$ENGINE/../sm-rio/extern/ffmpeg-5.1
OUT=$ENGINE/Build/ios-ffmpeg
SDK=$(xcrun -sdk iphoneos --show-sdk-path)
CC=$(xcrun -sdk iphoneos -f clang)
FLAGS="-arch arm64 -miphoneos-version-min=18.0 -isysroot $SDK"
mkdir -p "$OUT"
cd "$OUT"
"$SRC/configure" \
  --disable-autodetect --disable-avdevice --disable-avfilter --disable-devices --disable-doc \
  --disable-filters --disable-lzma --disable-network --disable-postproc --disable-programs \
  --disable-swresample --disable-bzlib --enable-pthreads --enable-static --enable-zlib --prefix=/ \
  --enable-cross-compile --target-os=darwin --arch=arm64 --cc="$CC" --sysroot="$SDK" \
  --extra-cflags="$FLAGS -w" --extra-ldflags="$FLAGS"
make -j"$(sysctl -n hw.ncpu)"
make DESTDIR=./dest install
ls -la dest/lib
