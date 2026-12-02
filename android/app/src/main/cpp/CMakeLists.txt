# Native side of the Android app: the shell (main.cpp) + the game engine.
# The engine is built separately by android/build-engine.sh into
# Build/android at the repo root (like ios/ does), and linked here.
cmake_minimum_required(VERSION 3.22)
project(raveitout C CXX)

get_filename_component(ENGINE_ROOT "${CMAKE_CURRENT_LIST_DIR}/../../../../.." ABSOLUTE)
set(ENGINE_BUILD "${ENGINE_ROOT}/Build/android")
if(NOT EXISTS "${ENGINE_BUILD}/src/libstepmania.a")
  message(FATAL_ERROR "Engine not built: run android/build-engine.sh first.")
endif()

add_library(native_app_glue STATIC
    ${ANDROID_NDK}/sources/android/native_app_glue/android_native_app_glue.c)
target_include_directories(native_app_glue PUBLIC ${ANDROID_NDK}/sources/android/native_app_glue)

add_library(raveitout SHARED main.cpp)
set_target_properties(raveitout PROPERTIES CXX_STANDARD 17)
target_include_directories(raveitout PRIVATE "${ENGINE_ROOT}/src")
target_link_options(raveitout PRIVATE "-uANativeActivity_onCreate"
    # FFmpeg's aarch64 assembly addresses its tables directly (ADRP); that is only
    # allowed if the library's own symbols bind locally.
    "-Wl,-Bsymbolic")

# The engine registers its drivers, screens and Lua bindings from static
# constructors nothing references directly: keep every object file.
set(EXTERN "${ENGINE_BUILD}/extern")
# Videos: FFmpeg from android/build-ffmpeg.sh, when it has been built.
set(FFMPEG_LIB "${ENGINE_ROOT}/Build/android-ffmpeg/dest/lib")
set(FFMPEG_LIBS "")
if(EXISTS "${FFMPEG_LIB}/libavcodec.a")
  set(FFMPEG_LIBS "${FFMPEG_LIB}/libavformat.a" "${FFMPEG_LIB}/libavcodec.a"
                  "${FFMPEG_LIB}/libswscale.a" "${FFMPEG_LIB}/libavutil.a")
endif()
target_link_libraries(raveitout
    -Wl,--whole-archive "${ENGINE_BUILD}/src/libstepmania.a" -Wl,--no-whole-archive
    "${EXTERN}/liblua-5.1.a" "${EXTERN}/libtomcrypt.a" "${EXTERN}/libtommath.a"
    "${EXTERN}/libmad.a" "${EXTERN}/libjsoncpp.a" "${EXTERN}/libpng.a" "${EXTERN}/libjpeg.a"
    "${EXTERN}/libpcre.a" "${EXTERN}/libvorbisfile.a" "${EXTERN}/libvorbis.a" "${EXTERN}/libogg.a"
    ${FFMPEG_LIBS}
    "${EXTERN}/libzlib.a"
    native_app_glue android nativewindow EGL GLESv3 aaudio log dl m)
