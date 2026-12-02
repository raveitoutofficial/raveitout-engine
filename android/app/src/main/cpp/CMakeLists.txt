# Native side of the Android app. Step 1 (now): a standalone shell that proves
# EGL/GLES 3, 120 Hz pacing and touch on the device. Step 2: link the engine
# (built from the repo root with SM_ANDROID) into this same libraveitout.so.
cmake_minimum_required(VERSION 3.22)
project(raveitout C CXX)

add_library(native_app_glue STATIC
    ${ANDROID_NDK}/sources/android/native_app_glue/android_native_app_glue.c)
target_include_directories(native_app_glue PUBLIC ${ANDROID_NDK}/sources/android/native_app_glue)

add_library(raveitout SHARED main.cpp)
set_target_properties(raveitout PROPERTIES CXX_STANDARD 17)
# Keep ANativeActivity_onCreate from being stripped.
target_link_options(raveitout PRIVATE "-uANativeActivity_onCreate")
target_link_libraries(raveitout native_app_glue android nativewindow EGL GLESv3 log)
