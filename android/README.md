# Rave It Out for Android (private side project)

Branch `android-port` (worktree `~/Developer/RaveItOut/sm-rio-android`), cut from `ios-port` on
2026-12-02 so it inherits the Metal-era renderer design, the touch/pad work, the carousel and the
"engine as a library" CMake changes. Local only, like `ios-port`. Not for the Dec 31 release.

**Target device:** Google Pixel 10 Pro XL — Tensor G5 (arm64-v8a), Imagination PowerVR GPU
(OpenGL ES 3.2 + Vulkan), 1344×2992 LTPO panel at 1–120 Hz. Personal sideload over adb; no Play
Store.

## Toolchain (installed 2026-12-02)

| Tool | Where |
|---|---|
| JDK 21 | `brew install openjdk@21` → `/opt/homebrew/opt/openjdk@21` |
| Android SDK | `~/Library/Android/sdk` (cmdline-tools from `brew install --cask android-commandlinetools`) |
| Platform / build-tools | `platforms;android-36`, `build-tools;36.1.0`, `platform-tools` (adb) |
| NDK | `ndk;30.0.16248370` (r30) |
| CMake | `cmake;3.31.6` (the engine's old CMake breaks on CMake 4) |
| Gradle | wrapper 9.9.2, Android Gradle Plugin 9.5.3 |

`source android/env.sh` sets `JAVA_HOME`, `ANDROID_HOME`, `ANDROID_NDK_HOME` and puts adb on PATH.
Android Studio isn't installed (disk is tight); add it later only for GPU/CPU profiling.

## Phone setup (once)
1. Settings → About phone → tap **Build number** 7 times (Developer options on).
2. Developer options → **USB debugging** on (and **Wireless debugging** for cable-free installs:
   `adb pair <ip:port>` then `adb connect <ip:port>`).
3. Plug in, accept the "Allow USB debugging" prompt on the phone, check `adb devices`.
   If it stays "unauthorized" after tapping Allow: `adb kill-server; adb start-server`.

### Wireless (no cable)
Phone and Mac must be on the **same network** (same Wi-Fi, or both on the same hotspot).
- Quick way (while plugged in once): `adb tcpip 5555`, then `adb connect <phone-ip>:5555` and unplug.
  Phone IP: `adb shell ip -o -4 addr show wlan0`. Lasts until the phone reboots.
- Permanent way: Developer options → **Wireless debugging** → *Pair device with pairing code*,
  then `adb pair <ip:pair-port> <code>` and `adb connect <ip:port>` (port shown on that screen).

## Build and run
```
android/build-and-run.sh            # debug APK → install → launch → logcat
android/build-and-run.sh --release  # optimized build (debug-signed, sideload only)
```

## Plan

### Step 1 — shell, first light (DONE, tested on the phone 2026-12-02)
`app/src/main/cpp/main.cpp`: NativeActivity (no Java), EGL + OpenGL ES 3.2, 120 Hz requested via
`ANativeWindow_setFrameRate`, five touch panels along the bottom, a sweeping bar to eyeball pacing,
FPS + worst-frame and GPU strings in logcat (`adb logcat -s RaveItOut`).
**Result on the Pixel 10 Pro XL** (Android 17, API 37, codename `mustang`, serial 57261FDCQ0046L):
`PowerVR D-Series DXT-48-1536`, `OpenGL ES 3.2 build 26.1`; surface 1080x2404 (the phone's
default FHD+ resolution setting, not the panel's native 1344x2992); steady 119.9 FPS, worst
frame 10–14 ms after the first second. Touch panels light per finger (user confirmed). Also
runs over wireless adb (`build-and-run.sh` picks the Wi-Fi connection when both are listed,
or set `ANDROID_SERIAL`). Rotation: the first turn drew at the old size (surface resizes a frame or two after
CONFIG_CHANGED/WINDOW_RESIZED). Fixed by re-reading the EGL surface size every frame —
**LowLevelWindow_Android must do the same.**

### Step 2 — the engine on the phone, goal = RIO title screen
**Status 2026-12-02 (later): PICTURE.** `RageDisplay_GLES3` (port of RageDisplay_Metal's shaders
to GLSL ES 3.00) draws the title screen and game-mode select correctly at a steady 120 FPS
(screenshots: `~/Developer/RaveItOut/reports/android/`). App is locked to landscape for now; the
game draws an exact 16:9 area (1920x1080) centred in the 2404x1080 window
(`LowLevelWindow_Android::GameRect`), side strips free for touch pads - same idea as the iPad.
The aspect is set right after PrefsManager loads (`ApplyAndroidScreenShape` in StepMania.cpp)
because the theme caches SCREEN_WIDTH etc. when it loads, before the video mode exists.
**Videos (same day):** `android/build-ffmpeg.sh` (FFmpeg 5.1, `--enable-pic`, run once, ~3 min);
the app links with `-Bsymbolic`. Movies come out RGBA (an Android-only entry in
`MovieTexture_FFMpeg.h`): BGRA frames were converted pixel by pixel, 10-12 ms per 720p frame,
now ~4 ms. **On-screen pads:** five plates + arrows (iPad look) along the bottom, lifted 6% off the
edge (Home gesture), lit while touched. Each finger is a contact circle (touch size, 2.2-9% of the short side, like the iPad's 10-40 pt): it presses every pad it overlaps, so a finger on the line presses both; a pad is released only when its last finger leaves. The shell owns the layout (`PanelRect` in main.cpp) and the
renderer draws it from `RIO_Android_GetPanels`. They cover the bottom of the game for now.
Open: pads placement (side strips / portrait), layouts like the iPad's, P2 / Back buttons.

**Speed (2026-12-02, later):** the "~10 ms of work" was mostly the meter. Reading the EGL
surface size right after the swap waits for a free buffer (= the vsync wait, ~7 ms); the work
timer now starts after it. Real work: intro 1.5-2 ms, menus 2-4 ms, song select (4,800 vertices,
carousel) 5-6 ms; 0 frames over the 8.3 ms budget. Also: vertices go into a pool of small
buffers (one per draw, reused 4 frames later behind a fence) - a single mapped ring buffer with
`GL_MAP_UNSYNCHRONIZED_BIT` *stalled 10-30 ms per frame on PowerVR*, don't go back to it;
unchanged uniforms/GL state are skipped; an ADPF performance-hint session (API 33+, loaded with
dlsym) keeps the game thread off slow cores. Remaining hitches are screen loads (270-390 ms on a
transition) - see the "fast screen flow" goal. Profiling: `adb shell setprop
security.perf_harden 0`, then `adb shell simpleperf record --app <pkg> -e cpu-clock -f 2000
--duration 8 -o /data/local/tmp/perf.data` and `simpleperf report -i ... --sort comm,dso,symbol`.
Wireless adb from Claude's shell needs the sandbox off (macOS local-network permission:
"No route to host" even though `nc` reaches the port).

**Shell:** after `adb install`, Android 17's systemui reopens the app while the first copy is
still loading - a second `android_main` in the same process. The game now starts once per
process and a new activity just hands it its window (two `sm_main`s crashed in Lua).
**Model.cpp:** a mesh can name a bone while no animation is loaded (rio-3d noteskin) - reading
past `m_vpBones` crashed on Android (scudo); bounds-checked. Same bug exists on the Mac branches.

Earlier the same day: the engine ran on the Null renderer (black screen). Theme, 10 songs
(0.24 s), noteskins and courses load; AAudio opens exclusive/low-latency at 48 kHz with a
192-frame buffer (~4 ms); ScreenOpening plays its music. Remaining: `RageDisplay_GLES3`.
- Build: `android/build-engine.sh` (engine → `Build/android`, static libs), then gradle links
  them whole-archive into `libraveitout.so`. `android/make-gamedata.sh` gathers data and
  `adb push --sync`es it (444 MB first time, ~22 s over Wi-Fi). `build-and-run.sh` does it all
  except the data push.
- Crash call stacks go to logcat (the shell's own signal handler; the engine's Unix signal
  handlers are off on Android). Symbolize: `llvm-addr2line -Cfie <unstripped .so> 0xOFFSET`
  with the .so from `app/build/intermediates/cxx/.../arm64-v8a/`.
- Android-only gotchas fixed: bionic FORTIFY aborts on Lua 5.1 strings (`(ts)+1` layout →
  `-U_FORTIFY_SOURCE` for lua only) and on `FD_SET(-1)` in EzSockets (not-connected guard);
  no `-lpthread`; no `-march=native` when cross-compiling; mad `FPM_64BIT`; no bzip2 needed.
- Don't leave it running on the Null renderer: the loop spins at ~70,000 FPS (hot phone).

1. CMake: `SM_ANDROID` when `CMAKE_SYSTEM_NAME` is Android (mirror `SM_IOS` in
   `StepmaniaCore.cmake`, `src/CMakeData-*.cmake`, `src/CMakeLists.txt`). Engine builds as a
   static library, linked into `libraveitout.so` by `app/src/main/cpp/CMakeLists.txt`.
   FFmpeg off at first, no crash handler, no PIUIO/libusb, no X11/ALSA/Pulse.
2. Arch layer (new files, `*_Android.cpp`):
   - `ArchHooks_Android` (based on `ArchHooks_Unix`), dialogs → log.
   - `LowLevelWindow_Android`: EGL on the NativeActivity window (code from step 1).
   - `RageSoundDriver_AAudio`: low-latency exclusive stream, 48 kHz (AAudio is in the NDK; no
     Oboe dependency needed at first).
   - `InputHandler_Android`: touch → pump panels; reuse the layouts, contact-circle hit test,
     swipe-the-wheel and gesture logic from `InputHandler_iOS.mm` (move the shared math into a
     plain C++ file both use). Gamepads/keyboards via `AInputEvent` key events.
   - Game loop on the `android_main` thread; pause rendering and audio on `APP_CMD_LOST_FOCUS`
     / `TERM_WINDOW`, save on `APP_CMD_SAVE_STATE`.
3. **Renderer: new `RageDisplay_GLES3`**, modeled on `RageDisplay_Metal` (same structure:
   shader-based, no fixed function; GLSL ES 3.00 ports of its MSL shaders). Not the upstream
   `RageDisplay_GLES2.cpp` — it's unfinished (24 TODOs) and still uses desktop GLEW.
   Vulkan is a possible later step; GLES 3 is the fast path and the GPU handles it well.
4. Files: game data (Themes, NoteSkins, Data, Announcers…) copied once to the app's external
   files dir `/sdcard/Android/data/io.github.raveitoutofficial.raveitout/files/` with
   `adb push` (APK assets are compressed and slow to read randomly). Songs and Save live there
   too and are visible over USB file transfer — the Android version of the iPad's Documents.
   Later: unpack from the APK on first run.

### Step 3 — play a song
Touch layouts for the 20:9 phone screen (portrait was best on iPhone; start there), audio
latency + global offset tuning, then FFmpeg 5.1 built with the NDK (MediaCodec hwaccel later).

### Notes
- **Prior art:** StepMania AMX (SM 3.9, Android, `io.amx.stepmania`) — reference for touch play;
  check its license before borrowing anything.
- PIUIO over USB-OTG is possible on Android (USB host API) — later, not now.
- GPL libmad etc. are fine for personal sideloading.

**Immersive mode (2026-12-02):** `RaveItOutActivity` (a few lines of Java around NativeActivity)
hides the system bars with `BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE`: a palm swipe up from the
bottom edge only peeks the bars in, leaving needs a second swipe. It also excludes the pad row
from the left/right Back-edge gestures. The bottom Home gesture itself can't be excluded on
Android. Launch with `am start -n io.github.raveitoutofficial.raveitout/.RaveItOutActivity`.

**Pad layouts + menu (2026-12-02):** the switch button (3x3 grid, top right) cycles five layouts,
saved in `Save/AndroidPadLayout.txt`: *1P Row*, *1P Pad* (half the screen tall, centred),
*1P Two thumbs* (a full-height pad on each side, both play player 1 - screen pads 5-9 press game
panels 0-4, `EnginePanel` in main.cpp), *2P / Doubles Row*, *2P / Doubles Pads* (bottom corners).
The "..." button opens Back (Player 1), Back (Player 2) and Operator Menu (a Java dialog that calls
`nativeKey`). On a wide phone the buttons stack in the black strip right of the game; in Two
thumbs they sit top middle, between the pads. The Back key now really works (it went through the
panel call, which drops keys >= 10).

**Portrait + menu swipes (2026-12-02, evening; tested on the phone):** the app turns with the
phone (`fullUser`: follows the rotation lock). The game is always exactly 16:9 -
`LowLevelWindow_Android::GameRect`, shared with the shell as `RIO_Android_GameRect`: centred in
landscape, at the top below the camera cutout in portrait (the cutout height comes from Java,
`nativeInsets`). In portrait the buttons sit under the game, the pads at the bottom: 2P Row and
2P Pads stack P2 above P1, Two thumbs uses half the width per pad. Menus: the iPad's gestures -
swipe sideways = song wheel (70 dp a step, flick coasts and slows), up/down = setlist/group, tap =
Center (`PanBegin`/`PanMove`/`PanEnd` + a menu thread in main.cpp). **Back** (gesture or button)
is P1 Back: Android 13+ hands it to Java (`OnBackInvokedDispatcher`), where it used to close the
app. **Black screen after `adb install` fixed:** the replaced activity's PAUSE/TERM_WINDOW came
after the new one took over and cleared its window; events from a non-current activity are now
ignored.
