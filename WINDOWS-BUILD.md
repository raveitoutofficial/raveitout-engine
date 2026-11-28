# Windows build: hand-off notes

Written on the Mac on 2026-11-26 (PIUIO section updated 2026-11-28), for the Claude Code session that builds Rave It Out on the Windows PC.
This repo (`raveitoutofficial/raveitout-engine`, branch **`arm64-macos`**) is the engine plus the
RaveItOut theme. The Mac build is native arm64; this is the first **Windows x64** build.

## Goal

- One **64-bit Windows** build that runs on **Windows 10 and 11** (the release target), using the **OpenGL**
  renderer. The same build serves every PC; per-machine differences are only settings.
- Built and first tested on the user's own PC: Windows 11, RTX 3060 Ti, modern Intel i3, 1080p monitor.
- Later target: a friend's **Lenovo ideacentre AIO 700-22ISH** (Pentium G4400T 2C/2T, Intel HD 510, 8 GB,
  SSD, Windows 10 IoT LTSC) driving a Pump It Up **SD cabinet CRT at 640×480 @ 60 Hz** through an active
  HDMI-to-VGA converter, with a **PIUIO** I/O board.
- Public preview deadline: **2026-12-31**. No songs ship in releases (they're in `Songs/` locally only).

## Toolchain to install on the PC

- Git
- Visual Studio 2022 Build Tools: workload "Desktop development with C++" (MSVC v143, Windows SDK)
- CMake (3.20 or newer)

Build in a separate folder, for example `cmake -S . -B Build/win64 -G "Visual Studio 17 2022" -A x64`,
then `cmake --build Build/win64 --config Release`. **Ignore the README's Windows XP / VS2013 / `v140_xp`
advice:** that's from the older fork, and XP is not a target.

## Known hurdles (expect these first)

1. **FFmpeg libraries are 32-bit and old.** `extern/ffmpeg/lib` holds Win32 import libs for FFmpeg 2.1.3
   (Zeranoe build), and `Program/` holds the matching 32-bit DLLs (`avcodec-55.dll` etc.). They can't link
   into an x64 build. The Mac build uses **FFmpeg 5.1** (`extern/ffmpeg-5.1`, with `ffmpeg-arm64-video.patch`
   applied in the parent folder), so the engine's movie code targets the 5.1 API. Plan: use a prebuilt
   **x64 FFmpeg 5.1 "shared" LGPL** build (headers + .lib + DLLs), point `extern/ffmpeg` at it (or adjust
   `StepmaniaCore.cmake` around the `find_library(... "${SM_EXTERN_DIR}/ffmpeg/lib")` block), and ship the
   x64 DLLs in `Program/`. Keep it LGPL (no GPL-only components). Record the exact source and version.
2. **Other 32-bit DLLs in `Program/`:** `libusb0.dll`, `parallel_lights_io.dll`. Replace or drop them for x64.
3. **PIUIO (pads + lights) is only wired into the Mac build.** The driver code itself is cross-platform and
   finished: pads, pad lamps, cabinet lamps (marquee corners, bass neon) and the results light show all
   worked on a real cabinet from the Mac on 2026-11-26. What's missing on Windows is the build wiring, an x64
   libusb, and the board's Windows driver. See **"PIUIO on Windows, step by step"** below.
4. **The Direct3D 9 renderer** (`RageDisplay_D3D.cpp`) also exists. Keep it building: on the Lenovo we'll
   compare OpenGL vs D3D9 frame rates (Intel's Windows OpenGL driver is the weak spot).

## PIUIO on Windows, step by step

How it works today (all platforms):
- `src/arch/InputHandler/InputHandler_PIUIO_Libusb.cpp` (registered as input driver **`PIUIO`**) runs its own
  thread. Each loop it writes 8 bytes (sensor select + lamp bits) and reads 8 bytes (inputs) with vendor
  control request `0xAE`, through `src/arch/USB/USBDriver_Impl_Libusb.cpp`.
- That USB layer uses the **libusb 0.1 API** (`#include <usb.h>`, `usb_init`, `usb_control_msg`...), not
  the libusb-1.0 API. On the Mac it's libusb-compat-0.1 on top of libusb-1.0 (see
  `Utils/macos-bundle-libusb.sh`).
- Lamps: `BuildOutputPacket` reads the state from `LightsDriver_Export`. The default lights driver is
  already `"SystemMessage,Export"` (`src/LightsManager.cpp`), and `LightsDriver_Export.cpp` is already in the
  Windows build, so lights need no extra work once the input driver runs. Lamp bits: P1 pads byte 0 bits
  2–6, P2 pads byte 2 bits 2–6, marquee UL byte 2 `0x80`, UR byte 3 `0x04`, LL byte 3 `0x02`, LR byte 3
  `0x01`, bass neon byte 1 `0x04`.
- Lua `LIGHTSMAN:FlashCabinetLights(s)`, `FlashPadLights(s)` and `FlashAll(s)` drive the results light show
  (theme `ScreenEvaluationNormal overlay/DanceGrade.lua`). Pure engine/theme code; nothing to port.
- **Don't add a sleep to the poll loop.** Faster polling = more accurate judgments (user's call).

Steps:
1. **Add the driver to the Windows build.** In `src/CMakeData-arch.cmake`, the `if(WIN32)` input block
   (around line 436) lists DirectInput/MIDI/Para/Pump. Add
   `arch/InputHandler/InputHandler_PIUIO_Libusb.cpp` / `.h` there (they're currently only in the
   `elseif(APPLE)` block).
2. **Make it compile with MSVC.** The file has `#include <unistd.h>` and calls `usleep(RECONNECT_DELAY_US)`
   (lines 9, 83, 97). Neither exists on MSVC. Replace with something portable, for example
   `std::this_thread::sleep_for(std::chrono::microseconds(...))`, or wrap in `#if defined(_WIN32)` with
   `Sleep(ms)`. This is the reconnect wait only, not the poll loop.
3. **Turn it on by default.** In `src/arch/arch_default.h`, the `WINDOWS` block has
   `DEFAULT_INPUT_DRIVER_LIST "DirectInput,Pump,Para"`. Add `PIUIO` (like the Mac's `"HID,PIUIO"`). It idles
   quietly when no board is plugged in. (`Pump` is the old Andamiro USB pad driver, unrelated; leave it.)
   `USB/USBDriver_Impl_Libusb.h` is already included there.
4. **Pick and link an x64 libusb 0.1-API library.** `extern/libusb/` has `include/usb.h` and a **32-bit**
   `lib/msvc/libusb.lib`; `Program/libusb0.dll` is also 32-bit. `StepmaniaCore.cmake` (~line 263) and
   `src/CMakeLists.txt` (~lines 168, 399, 425, 715) already link `libusb.lib` and install `libusb0.dll` on
   Windows. Two routes; **try A first**:
   - **A. libusb-win32** (`github.com/mcuee/libusb-win32`, official releases). It provides the 0.1 API
     natively with **amd64** `libusb.lib` + `libusb0.dll`. Swap the x64 files into `extern/libusb/lib/msvc`
     and `Program/` (keep its `lusb0_usb.h`/`usb.h` header matching the lib version). Board driver: Zadig →
     **libusb-win32**. Least code change.
   - **B. libusb-compat-0.1 on libusb-1.0** (what the Mac does). Board driver: Zadig → **WinUSB**. Needs
     building libusb-compat with MSVC; more work, but matches the Mac and pairs with a future libwdi
     one-click installer. Use if A misbehaves.
   Licenses: libusb-win32's library and libusb/libusb-compat are LGPL; fine to ship as DLLs. Record the
   exact versions and download URLs in a README next to the DLLs. Download from official project pages only.
5. **Check the Windows paths in `USBDriver_Impl_Libusb.cpp`.** The macOS workarounds are behind
   `!defined(MACOSX)`, so Windows takes the normal path: set configuration + claim interface must succeed,
   and `Close()` calls `usb_reset()`. On the Mac `usb_reset` re-enumerated the board in a loop. **If the
   board disconnects/reconnects repeatedly on Windows too, guard that `usb_reset` for `_WIN32` as well.**
   Note also that `usb_find_busses()/usb_find_devices()` run once at startup (static `USBInit`); check
   whether the reconnect loop finds a board plugged in after launch, and rescan if not.
6. **Assign the board's Windows driver once (per PC).** Board = VID `0547`, PID `1002` (Cypress EZ-USB FX2).
   For the first test use **Zadig** (`zadig.akeo.ie`): Options → List All Devices → pick `0547:1002` →
   choose libusb-win32 (route A) or WinUSB (route B) → Install. **The user runs Zadig themselves** (it
   installs a system driver). Later: a one-click installer in the launcher using **libwdi** (Zadig's library).
   Write the steps into a player-facing `docs/PIUIO-Windows.md`.
7. **Test.** Without the board: the game must start normally and log that PIUIO is idle. With the board
   (the Lenovo cabinet, or the friend's cabinet): pads on both sides, pad lamps, marquee + neon, and the
   results light show. Look for `PIUIO` lines in `Logs/log.txt`. Real-hardware testing needs the user at
   the cabinet.

## Planned Windows work (in TODO.md on the Mac, summarized)

- **Display presets** in Graphics Options: CRT 640×480 4:3 / HD 1280×720 / Full HD 1920×1080 (each sets
  resolution + aspect + refresh together). HD/Full HD may follow the monitor's refresh; CRT stays 60 Hz.
- **CRT safety:** "keep this mode?" with auto-revert after ~10 s, and a startup fallback to the CRT preset.
  The cabinet's old PC goes black and needs a full power-off whenever anything leaves 640×480. This matters.
- **Low-end preset** for the Lenovo: MSAA off or 2x (pref `MSAASamples`), background videos re-encoded to
  640×480, a 2D noteskin fallback if `rio-3d` is too slow.
- **Kiosk setup** on the cabinet (Windows side, not code): auto sign-in into RIO, desktop at 640×480, updates
  paused during play.

## Things already true in this branch (don't redo)

- Default modifiers: AV 300, `rio-3d` noteskin, 30% mini (RIO's normal size), set in
  `Themes/RaveItOut/Scripts/99 InitGame.lua`.
- `MSAASamples` preference exists (default 4); the multisample code path is macOS-only so far.
- Separate ITG and Pump modifier lists in the song-select options list; Reset keeps speed and noteskin.
- Fixes: chained hold judgments, crash on quit mid-song, results-screen speed/noteskin display.
- `build-mac.sh` / `build.sh` are Mac-only. Write a Windows equivalent (for example `build-windows.ps1`)
  once the build works, so others can reproduce it.

## Rules the user set

- The project is open source under the **Unlicense**, free forever, and **never takes money** (no
  donations, Patreon or paywalls).
- **Commit locally; push only when the user says so.** Use the user's GitHub noreply email for commits.
- Theme files use **CRLF** line endings; keep them that way.
- No songs, official Pump It Up art or Andamiro material in the repo or releases.
- Timing, vsync and audio-sync checks must be done sitting at the PC, not over a Parsec stream.
- Songs for testing come over separately on USB (about 1.6 GB); copy them into `Songs/` on the PC.
