# Mac mini M4: hand-off notes

Written 2026-11-27 on the MacBook, for the Claude Code session on the **Mac mini M4**. The Mac mini sits in
Deerfield Beach; the user drives it remotely from Goulds over **Parsec**.
This repo (`raveitoutofficial/raveitout-engine`, branch **`arm64-macos`**) is the engine plus the RaveItOut theme.

## Rules (from the user)

- Open source under the **Unlicense**, free forever, **never takes money**.
- **Commit locally; push only when the user says.** Commits use the GitHub noreply email
  (`43431404+raveitoutofficial@users.noreply.github.com`) and end with the Co-Authored-By line.
- Theme files use **CRLF**. No songs, official Pump It Up art or Andamiro material in the repo or releases.
- Explain what you're doing in plain words; send screenshots large.
- **Parsec caveat:** Parsec captures and streams the screen, which costs GPU time and can itself cause hitches
  and add lag. Judge stutter from the game's own log (the FPS lines), not from how the stream looks. Timing,
  sync and "does it feel smooth" checks need someone physically at the screen.

## 1. Set up the Mac mini

1. Clone and build (only Apple's Command Line Tools are needed; the script fetches CMake, FFmpeg 5.1 and libusb):
   ```bash
   git clone https://github.com/raveitoutofficial/raveitout-engine.git
   cd raveitout-engine && git checkout arm64-macos && ./build-mac.sh
   ```
2. **Songs** (about 1.6 GB) are not in git; copy them into `Songs/`.
3. **Metal build:** the Metal renderer lives on the local-only branch **`metal-renderer`** (deliberately not
   on GitHub until it's complete; the user wants it to be a public "first"). It arrives as a git bundle file
   (`metal-renderer.bundle`). Fetch it into the clone with
   `git fetch /path/to/metal-renderer.bundle metal-renderer:metal-renderer`, then work on it in a separate
   worktree. **Never push `metal-renderer`.**
   Turn Metal on with `VideoRenderers=metal,opengl` in `Save/Preferences.ini`; it falls back to OpenGL.

## 2. Task: TV / monitor stutter

The first cabinet session (2026-11-26, MacBook Neo, Metal build, a cheap 1080p TV over HDMI) showed a hitch
**every ~4–5 s during gameplay**: 30–160 ms, sometimes ~500 ms. Notes froze, then jumped. In those frames the
game's own work was only 3–5 ms, so it was **waiting on macOS for a drawable** (CAMetalLayer `nextDrawable`).
No thermal warnings, and it didn't worsen over time. PIUIO is not the cause: it runs on its own thread and
waits on USB I/O.

Likely causes:
- The game was fullscreen at **1637×1024 (16:10)** on a **1920×1080 (16:9)** TV.
- The laptop screen was on as well, so macOS was scaling every frame and compositing two displays. Our
  fullscreen is a borderless window, so the compositor is always involved.
- The TV's motion smoothing (blur and judder) was likely adding to it.

Test plan on the Mac mini, on one screen only:
- **Set the game to the display's native mode:** `DisplayWidth=1920`, `DisplayHeight=1080`,
  `DisplayAspectRatio=1.777778` and `Windowed=0` in `Save/Preferences.ini`, with the game closed.
- **On a TV, Game Mode must be ON,** with motion smoothing (MEMC) and noise reduction off.
- Play several songs on **Metal**, then the same songs on **OpenGL**. Compare the log lines
  (`N FPS ... max frame N ms, N long frames, max work N ms ... max movie N ms`), per screen.
- Count long frames per minute of gameplay, and how many came while the game was idle versus busy.
- The owner may switch to a **100/120 Hz computer monitor**. That gives smoother scrolling and lower lag
  than a TV, but it won't fix a 150 ms stall by itself.

## 3. Task: the Resolution option is broken on some displays

`Graphics Options > Resolution` failed on that TV. The log showed
`03 DisplaySpecs.lua:456: attempt to index local 'closest' (a nil value)` in `ConfDisplayResolution()`,
with the window at 1637×1024 and aspect 1.7778, so the row was dropped. Fix it so the row always builds,
falling back to the display's modes.

## 4. Task: display presets

The user built display presets (**CRT 640×480 4:3 / HD 1280×720 / Full HD 1920×1080**) in the
**Audio Sync app on the Windows PC**. Those changes are on that PC, not in this repo. Bring them over (the
Windows session pushes, with the user's OK, or they come over by USB), then add the same three presets to the
**Mac Audio Sync app**. Each preset writes width, height, aspect, 60 Hz and fullscreen to
`Save/Preferences.ini` before the game starts.

The Mac Audio Sync app's source lives on the MacBook in `~/Developer/RaveItOut/audio-sync/`, outside git. Ask
the user to copy it over.

Also planned (see `WINDOWS-BUILD.md`):
- an in-game Display Preset row with "keep this mode?" auto-revert;
- a startup fallback to the CRT mode.

## Already working (don't redo)

PIUIO on macOS, tested on a real cabinet 2026-11-26:
- Pads on both sides, pad lamps and cabinet lamps (marquee and neon).
- The classic results-screen light show, via new Lua `LIGHTSMAN:FlashCabinetLights(s)`, `FlashPadLights(s)`
  and `FlashAll(s)`.

Fixes behind it, all in `src/arch/arch_default.h` and `src/arch/USB/USBDriver_Impl_Libusb.cpp`:
- The libusb USB driver was never included for macOS.
- On macOS, detach-kernel-driver, set-configuration and claim-interface fail; they're now skipped or warn only.
- No `usb_reset` on close on macOS, because it re-enumerates the board and triggers "allow accessory" prompts.

The PIUIO polls as fast as USB allows; **don't add a pause**, since faster polling means more accurate
judgments. An optional later addition is a polls-per-second counter in the log.

Other recent work, on this branch:
- the rio-3d noteskin;
- separate ITG and Pump modifier lists;
- 30% mini as the default note size;
- the chained-hold judgment fix (still waiting for a real-play confirmation);
- circular placeholder banners.
