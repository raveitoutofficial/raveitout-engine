#!/bin/zsh
# Build the engine for iOS, build the app, install it and launch it.
#   ./build-and-run.sh [--no-run]
#   RIO_DEVICE=<udid> ./build-and-run.sh    another iPhone or iPad (default: the iPad)
set -euo pipefail
HERE=${0:A:h}
ENGINE=${HERE:h}
UDID=${RIO_DEVICE:-${RIO_IPAD_UDID:-00008142-000651A93C22401C}}
BUNDLE=io.github.raveitoutofficial.raveitout

[[ -f $ENGINE/Build/ios-ffmpeg/dest/lib/libavcodec.a ]] || "$HERE/build-ffmpeg.sh"
if [[ ! -f $ENGINE/Build/ios/build.ninja ]] || ! grep -q "WITH_FFMPEG:BOOL=ON" "$ENGINE/Build/ios/CMakeCache.txt"; then
  mkdir -p "$ENGINE/Build/ios"
  cmake -S "$ENGINE" -B "$ENGINE/Build/ios" -G Ninja -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
    -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT=iphoneos -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=18.0 -DCMAKE_BUILD_TYPE=Release -DWITH_FFMPEG=ON
fi
ninja -C "$ENGINE/Build/ios"
[[ -d $HERE/build/GameData ]] || "$HERE/make-gamedata.sh"
xcodebuild -project "$HERE/RaveItOut.xcodeproj" -scheme RaveItOut -configuration Release \
  -destination "id=$UDID" -derivedDataPath "$HERE/build/xcode" -allowProvisioningUpdates \
  build | grep -E "error|BUILD" || true
APP=$HERE/build/xcode/Build/Products/Release-iphoneos/RaveItOut.app
xcrun devicectl device install app --device "$UDID" "$APP" | grep -E "App installed|ERROR"
[[ ${1:-} == --no-run ]] && exit 0
xcrun devicectl device process launch --device "$UDID" --console --terminate-existing "$BUNDLE"
