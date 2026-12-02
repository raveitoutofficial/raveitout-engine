// Rave It Out for Android — the app shell (android-port branch).
//
// The NativeActivity's thread (android_main) owns the looper, the window and
// touch input. The game (sm_main) runs on its own thread, like on the iPad,
// and talks to this file through AndroidBridge.h:
//   - it asks for the window (RIO_Android_AcquireWindow) and draws with its own
//     EGL context; when Android takes the window away (app to the background)
//     we wait here until the game has let go of it, as Android requires
//   - it calls RIO_Android_WaitWhileInactive() once a frame and sleeps there
//     while the app is paused
//   - touches on the pump panel strip at the bottom become
//     RIO_Android_PanelEvent() calls with the touch's own timestamp
//   - the system Back gesture/button is P1 Back
// stdout/stderr (the game's log) go to logcat: `adb logcat -s RaveItOut`.

#include <android/log.h>
#include <dlfcn.h>
#include <signal.h>
#include <unwind.h>
#include <android/native_window.h>
#include <android/configuration.h>
#include <jni.h>
#include <time.h>
#include <android_native_app_glue.h>
#include <unistd.h>
#include <algorithm>
#include <cmath>
#include <atomic>
#include <chrono>
#include <cstring>
#include <condition_variable>
#include <mutex>
#include <string>
#include <thread>

#include "archutils/Unix/AndroidBridge.h"

#define LOGI(...) __android_log_print(ANDROID_LOG_INFO, "RaveItOut", __VA_ARGS__)

namespace {

constexpr int kPanels = 5;   // DownLeft, UpLeft, Center, UpRight, DownRight

std::mutex g_Lock;
std::condition_variable g_Changed;
ANativeWindow *g_pWindow = nullptr;   // guarded by g_Lock
int g_iGeneration = 0;                 // bumped on every window change
int g_iGameHolds = 0;                  // generation the game is drawing into (0 = none)
bool g_bResumed = false, g_bFocused = false, g_bQuit = false;
std::string g_sDataDir;
android_app *g_pApp = nullptr;

bool ActiveLocked() { return g_bResumed && g_pWindow != nullptr; }

// ---- stdout/stderr -> logcat ----------------------------------------------
void StartLogPipe() {
    static int fds[2];
    setvbuf(stdout, nullptr, _IOLBF, 0);
    setvbuf(stderr, nullptr, _IONBF, 0);
    pipe(fds);
    dup2(fds[1], 1);
    dup2(fds[1], 2);
    std::thread([] {
        char buf[1024];
        std::string line;
        ssize_t n;
        while ((n = read(fds[0], buf, sizeof buf)) > 0) {
            line.append(buf, n);
            size_t nl;
            while ((nl = line.find('\n')) != std::string::npos) {
                __android_log_write(ANDROID_LOG_INFO, "RaveItOut", line.substr(0, nl).c_str());
                line.erase(0, nl + 1);
            }
        }
    }).detach();
}

// ---- crash reporter: call stack to logcat (symbolize offsets with
// llvm-addr2line -Cfe app/build/intermediates/cxx/.../libraveitout.so) -----
_Unwind_Reason_Code UnwindOne(_Unwind_Context *ctx, void *arg) {
    int &depth = *static_cast<int *>(arg);
    const uintptr_t pc = _Unwind_GetIP(ctx);
    Dl_info info{};
    if (pc && dladdr(reinterpret_cast<void *>(pc), &info) && info.dli_fname) {
        const char *lib = strrchr(info.dli_fname, '/');
        __android_log_print(ANDROID_LOG_ERROR, "RaveItOut", "  #%02d %s+0x%zx (%s)", depth,
                            lib ? lib + 1 : info.dli_fname, pc - reinterpret_cast<uintptr_t>(info.dli_fbase),
                            info.dli_sname ? info.dli_sname : "?");
    }
    return ++depth < 40 ? _URC_NO_REASON : _URC_END_OF_STACK;
}

void CrashSignal(int sig) {
    __android_log_print(ANDROID_LOG_ERROR, "RaveItOut", "CRASH: signal %d, call stack:", sig);
    int depth = 0;
    _Unwind_Backtrace(UnwindOne, &depth);
    signal(sig, SIG_DFL);
    raise(sig);
}

// ---- the game thread --------------------------------------------------------
void GameThread() {
    chdir(g_sDataDir.c_str());
    std::string exe = g_sDataDir + "/raveitout";
    char *argv[] = {exe.data(), nullptr};
    LOGI("starting the game in %s", g_sDataDir.c_str());
    const int ret = sm_main(1, argv);
    LOGI("game exited (%d)", ret);
    {
        std::lock_guard<std::mutex> l(g_Lock);
        g_iGameHolds = 0;
    }
    g_Changed.notify_all();
    std::lock_guard<std::mutex> l(g_Lock);
    if (g_pApp) ANativeActivity_finish(g_pApp->activity);
}

// ---- touch: pad layouts and buttons (a port of the iPad's RIOPanelView) ------
// Four layouts like the iPad: 1P row, 1P pad, 2P/Doubles rows, 2P/Doubles pads.
// Panels 0-4 = P1 DownLeft, UpLeft, Center, UpRight, DownRight; 5-9 = P2.
// Two buttons top right: switch layout, and a menu with the keys the pads don't
// have (Back P1, Back P2, Operator). The engine draws all of it from the same
// rectangles (RIO_Android_GetOverlay), so what you see is what you can press.
enum Layout { k1PRow, k1PPad, k1PSplit, k2PRow, k2PPads, kNumLayouts };
const char *LayoutName(int l) {
    switch (l) {
    case k1PRow: return "1P · Row";
    case k1PPad: return "1P · Pad";
    case k1PSplit: return "1P · Two thumbs";
    case k2PRow: return "2P / Doubles · Row";
    default: return "2P / Doubles · Pads";
    }
}
constexpr int kMaxPanels = 10;
std::atomic<int> g_iLayout{k1PRow};
std::atomic<float> g_fDp{2.625f};   // pixels per dp (set from the configuration)

struct Rect {
    float x = 0, y = 0, w = 0, h = 0;
    bool Contains(float px, float py) const { return px >= x && px < x + w && py >= y && py < y + h; }
};

// Panel rectangles for a layout, in window pixels. Same rules as the iPad.
int ComputePanels(int layout, float W, float H, Rect out[kMaxPanels]) {
    const float dp = g_fDp, gap = 8 * dp;
    // The strip under the 16:9 game picture; if there is hardly any (a wide
    // phone in landscape: the game fills the height), the pads cover the
    // bottom of the game instead.
    int gx, gy, gw, gh;
    RIO_Android_GameRect(int(W), int(H), &gx, &gy, &gw, &gh);
    float strip = H - (gy + gh);
    const bool cover = strip < H * 0.18f;
    const bool portrait = H > W;
    if (portrait) strip -= 80 * dp;   // the buttons' row under the game (ButtonRect)
    if (cover) strip = H * 0.26f;
    // Off the bottom edge: a swipe up from there is the Home gesture.
    const float lift = std::max(30 * dp, H * 0.06f);
    const float Hb = H - lift + gap;
    strip -= lift - gap;
    // A row of five; returns its height. bottom = where its bottom gap ends.
    auto row = [&](int first, float x0, float x1, float bottom, float maxH) {
        const float w = (x1 - x0 - gap * 4) / 5, h = std::min(maxH, w * 1.6f + gap);
        for (int i = 0; i < 5; ++i) out[first + i] = Rect{x0 + i * (w + gap), bottom - h, w, h - gap};
        return h;
    };
    // Like the real pad: tall corner arrows (277 x 337 mm), a smaller centre square.
    auto pad = [&](int first, float x0, float size) {
        const float y0 = Hb - gap - size;
        const float u = (size - gap * 2) / 833, cw = (size - gap * 2) / 3;
        const float ch = 337 * u, cs = 277 * u;
        const float xr = x0 + size - cw, yb = y0 + size - ch;
        out[first + 0] = Rect{x0, yb, cw, ch};                                    // DownLeft
        out[first + 1] = Rect{x0, y0, cw, ch};                                    // UpLeft
        out[first + 2] = Rect{x0 + (size - cs) / 2, y0 + (size - cs) / 2, cs, cs}; // Center
        out[first + 3] = Rect{xr, y0, cw, ch};                                    // UpRight
        out[first + 4] = Rect{xr, yb, cw, ch};                                    // DownRight
    };
    switch (layout) {
    case k1PRow: row(0, gap, W - gap, Hb, strip); return 5;
    // Pad-shaped layouts: in the strip on the iPad. On a phone in landscape
    // the strip is only a band over the game, and a pad squeezed into it would
    // be ~2 cm - make them half the screen tall instead: 1P in the middle, 2P
    // in the bottom corners (over the black side strips as much as possible).
    case k1PPad: {
        const float g = cover ? std::min(H * 0.5f, W - gap * 2) : std::min(strip - gap * 2, W - gap * 2);
        pad(0, (W - g) / 2, g); return 5;
    }
    // Two full-height pads, one per thumb, both playing player 1 (screen
    // panels 5-9 press the same game panels as 0-4, see EnginePanel).
    case k1PSplit: {
        // 88% of the full height and a little in from the edges: the thumbs
        // don't have to reach as far for the top-inner arrows.
        if (portrait) {   // only half the width each: no shrinking, just a gap
            const float g = std::min(strip - gap * 2, W / 2 - gap * 1.5f);
            pad(0, gap, g); pad(5, W - gap - g, g); return 10;
        }
        float g = std::min(Hb - gap * 2 - 12 * dp, W / 2 - gap * 3) * 0.88f;
        if (!cover) g = std::min(g, strip - gap * 2);
        pad(0, gap * 3, g); pad(5, W - gap * 3 - g, g); return 10;
    }
    case k2PRow:
        if (portrait) {   // ten across a phone's width would be ~6 mm each: P2's row above P1's
            const float h = row(0, gap, W - gap, Hb, strip / 2);
            row(5, gap, W - gap, Hb - h, strip / 2);
            return 10;
        }
        row(0, gap, W / 2 - gap * 3, Hb, strip); row(5, W / 2 + gap * 3, W - gap, Hb, strip); return 10;
    default: {
        if (portrait) {   // side by side they'd be half the width: P2's pad above P1's
            const float g = std::min(strip / 2 - gap * 2, W - gap * 2);
            pad(0, (W - g) / 2, g);
            pad(5, (W - g) / 2, g);
            for (int i = 5; i < 10; ++i) out[i].y -= g + gap * 2;
            return 10;
        }
        if (cover) {
            const float g = std::min(H * 0.5f, W / 2 - gap * 3);
            pad(0, gap, g); pad(5, W - gap - g, g); return 10;
        }
        const float g = std::min(strip - gap * 2, W / 2 - gap * 3);
        pad(0, W / 4 - g / 2, g); pad(5, W * 3 / 4 - g / 2, g); return 10;
    }
    }
}

// The two buttons, top right: [menu] [switch].
enum { kButtonSwitch, kButtonMenu, kNumButtons };
// Stacked in the black strip right of the game when there is one (a wide
// phone in landscape), else side by side like the iPad.
Rect ButtonRect(int b, float W, float H) {
    const float dp = g_fDp, size = 56 * dp, m = 12 * dp;
    const float side = W / H > 16.0f / 9.0f ? (W - H * 16.0f / 9.0f) / 2 : 0;
    if (g_iLayout == k1PSplit && H <= W) {   // the pads fill both sides: top middle, between them
        Rect r{W / 2 + 4 * dp, m, size, size};
        if (b == kButtonMenu) r.x = W / 2 - 4 * dp - size;
        return r;
    }
    if (H > W) {   // portrait: just under the game picture, on the right
        int gx, gy, gw, gh;
        RIO_Android_GameRect(int(W), int(H), &gx, &gy, &gw, &gh);
        Rect r{W - size - m, gy + gh + m, size, size};
        if (b == kButtonMenu) r.x -= size + 8 * dp;
        return r;
    }
    if (side >= size + m) {
        Rect r{W - side / 2 - size / 2, m, size, size};
        if (b == kButtonMenu) r.y += size + 8 * dp;
        return r;
    }
    Rect r{W - size - m, m, size, size};
    if (b == kButtonMenu) r.x -= size + 8 * dp;
    return r;
}

// Each finger is a circle the size of its contact (like the iPad): it presses
// every panel the circle overlaps, so a finger on the line between two panels
// presses both, like a foot on a real pad, and it slides from panel to panel.
// A touch that starts on no panel is a menu Center press instead.
struct Finger { int32_t id = -1; unsigned mask = 0; bool menu = false; int button = -1; };
Finger g_Fingers[10];
std::atomic<int> g_PanelFingers[kMaxPanels];   // per pad on screen (lighting)
std::atomic<int> g_GameFingers[kMaxPanels];    // per game panel (press/release)

// The game panel a screen pad presses: the same, except in "two thumbs" where
// both pads are player 1.
int EnginePanel(int i) { return g_iLayout == k1PSplit ? i % 5 : i; }
std::atomic<int> g_ButtonFingers[kNumButtons];

Finger *FindFinger(int32_t id, bool create) {
    for (auto &f : g_Fingers) if (f.id == id) return &f;
    if (!create) return nullptr;
    for (auto &f : g_Fingers) if (f.id == -1) { f = Finger{}; f.id = id; return &f; }
    return nullptr;
}

unsigned PanelsAt(float x, float y, float rad, int w, int h) {
    if (w <= 0 || h <= 0) return 0;
    Rect r[kMaxPanels];
    const int n = ComputePanels(g_iLayout, w, h, r);
    unsigned mask = 0;
    for (int i = 0; i < n; ++i) {
        const float dx = x - std::clamp(x, r[i].x, r[i].x + r[i].w);
        const float dy = y - std::clamp(y, r[i].y, r[i].y + r[i].h);
        if (dx * dx + dy * dy <= rad * rad) mask |= 1u << i;
    }
    return mask;
}

// Contact radius from the touch size, kept between 10 and 40 dp like the iPad's
// 10-40 pt, so even a fingertip spans the gaps between panels.
float ContactRadius(const AInputEvent *e, size_t p) {
    const float dp = g_fDp;
    return std::clamp(AMotionEvent_getTouchMajor(e, p) * 0.5f, 10 * dp, 40 * dp);
}

// A panel goes down when its first finger arrives and up when its last one
// leaves, so two fingers on one panel don't release it early.
void SetFingerPanels(Finger &f, unsigned mask, double t) {
    const unsigned changed = mask ^ f.mask;
    for (int i = 0; i < kMaxPanels; ++i) {
        if (!(changed & (1u << i))) continue;
        if (mask & (1u << i)) {
            ++g_PanelFingers[i];
            const int e = EnginePanel(i);
            if (g_GameFingers[e]++ == 0) RIO_Android_PanelEvent(e, 1, t);
        } else {
            --g_PanelFingers[i];
            const int e = EnginePanel(i);
            if (--g_GameFingers[e] == 0) RIO_Android_PanelEvent(e, 0, t);
        }
    }
    f.mask = mask;
}

void PanEnd(int32_t id, float x, float y, double t, bool cancelled);

void ReleaseFinger(Finger &f, double t) {
    SetFingerPanels(f, 0, t);
    if (f.menu) PanEnd(f.id, NAN, NAN, t, true);
    if (f.button >= 0) --g_ButtonFingers[f.button];
    f = Finger{};
}

void ReleaseAll(double t) {
    for (auto &f : g_Fingers) if (f.id != -1) ReleaseFinger(f, t);
}

double NowSeconds() {
    timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec + ts.tv_nsec * 1e-9;
}

// ---- menu gestures (a port of the iPad's) ---------------------------------
// Touches off the pads steer the menus: swipe sideways to turn the song wheel
// (finger left = DownRight = next, like a carousel), a fast flick keeps it
// going a few more and slows down, swipe up/down = next/previous song group
// (UpRight / UpLeft, once per swipe), tap = Center. The engine ignores menu
// presses during gameplay. Distances in dp (the iPad's points).
constexpr float kSwipeStep = 70, kGroupSwipe = 60, kAxisDecide = 18;

// A short press, held ~40 ms like a foot on a panel: the song wheel only moves
// if the button is still down when the game reads it.
void MenuTap(int panel) {
    RIO_Android_MenuEvent(panel, 1, NowSeconds());
    std::thread([panel] {
        std::this_thread::sleep_for(std::chrono::milliseconds(40));
        RIO_Android_MenuEvent(panel, 0, NowSeconds());
    }).detach();
}

// Wheel steps aren't a queue: g_iPending is a net count (+ next, - previous),
// so back-and-forth cancels out and the wheel never lags more than two songs
// behind the finger. After the finger lifts only a flick carries on, each step
// a little later than the last (g_iCoast). The menu thread presses them.
std::mutex g_MenuLock;
std::condition_variable g_MenuCv;
int g_iPending = 0, g_iCoast = -1;   // guarded by g_MenuLock

void MenuThread() {
    std::unique_lock<std::mutex> l(g_MenuLock);
    for (;;) {
        g_MenuCv.wait(l, [] { return g_iPending != 0; });
        while (g_iPending != 0) {
            const int panel = g_iPending > 0 ? 4 : 0;   // DownRight = next, DownLeft = previous
            g_iPending += g_iPending > 0 ? -1 : 1;
            double delay = 0.070;
            if (g_iCoast >= 0) delay += 0.030 * g_iCoast++;
            l.unlock();
            RIO_Android_MenuEvent(panel, 1, NowSeconds());
            std::this_thread::sleep_for(std::chrono::milliseconds(40));
            RIO_Android_MenuEvent(panel, 0, NowSeconds());
            std::this_thread::sleep_for(std::chrono::duration<double>(delay - 0.040));
            l.lock();
        }
        g_iCoast = -1;
    }
}

void MenuStep(int dir) {
    std::lock_guard<std::mutex> l(g_MenuLock);
    g_iPending = std::clamp(g_iPending + dir, -2, 2);
    g_MenuCv.notify_all();
}

// The one finger steering the menus (the first off-pad touch).
struct Pan {
    int32_t id = -1;
    float x0 = 0, y0 = 0, lastX = 0;
    double lastT = 0;
    float vx = 0;        // dp/s, smoothed
    int axis = 0;        // 0 undecided, 1 sideways (wheel), 2 up/down (group)
    int steps = 0;       // wheel steps sent during this swipe
    bool groupSent = false;
} g_Pan;

void PanBegin(int32_t id, float x, float y, double t) {
    if (g_Pan.id != -1) return;
    g_Pan = Pan{};
    g_Pan.id = id; g_Pan.x0 = g_Pan.lastX = x; g_Pan.y0 = y; g_Pan.lastT = t;
    std::lock_guard<std::mutex> l(g_MenuLock);
    g_iPending = 0;   // a new touch stops any coasting
    g_iCoast = -1;
}

void PanMove(int32_t id, float x, float y, double t) {
    if (id != g_Pan.id) return;
    const float dp = g_fDp, dx = (x - g_Pan.x0) / dp, dy = (y - g_Pan.y0) / dp;
    const double dt = t - g_Pan.lastT;
    if (dt > 0.001) {
        const float v = (x - g_Pan.lastX) / dp / float(dt);
        g_Pan.vx = dt > 0.1 ? v : g_Pan.vx * 0.5f + v * 0.5f;
        g_Pan.lastX = x; g_Pan.lastT = t;
    }
    if (g_Pan.axis == 0 && std::hypot(dx, dy) >= kAxisDecide)
        g_Pan.axis = std::fabs(dy) > std::fabs(dx) ? 2 : 1;
    if (g_Pan.axis == 2) {
        if (!g_Pan.groupSent && std::fabs(dy) >= kGroupSwipe) {
            g_Pan.groupSent = true;
            MenuTap(dy < 0 ? 3 : 1);   // up = UpRight, down = UpLeft
        }
    } else if (g_Pan.axis == 1) {
        const int steps = int(-dx / kSwipeStep);
        for (; g_Pan.steps < steps; ++g_Pan.steps) MenuStep(+1);
        for (; g_Pan.steps > steps; --g_Pan.steps) MenuStep(-1);
    }
}

// x/y NAN = the touch was taken away (cancel, layout change, rotation).
void PanEnd(int32_t id, float x, float y, double t, bool cancelled) {
    if (id != g_Pan.id) return;
    if (!std::isnan(x)) PanMove(id, x, y, t);
    const Pan p = g_Pan;
    g_Pan = Pan{};
    if (p.axis == 0) {
        if (!cancelled) MenuTap(2);   // a tap: Center
        return;
    }
    if (p.axis != 1) return;
    // Only the finger's last direction counts. A flick coasts a few songs and
    // slows down; a slow release just finishes the step in progress.
    const float v = (t - p.lastT > 0.1) ? 0 : -p.vx;   // + = toward next
    const int dir = v > 0 ? 1 : -1;
    const int extra = cancelled ? 0 : std::min(6, int(std::fabs(v) / 1000));
    std::lock_guard<std::mutex> l(g_MenuLock);
    if (extra > 0) g_iPending = dir * extra;
    else if (g_iPending * dir < 0 || std::fabs(v) < 150) g_iPending = 0;
    else g_iPending = dir * std::min(1, std::abs(g_iPending));
    g_iCoast = 0;
    g_MenuCv.notify_all();
}

// A short press of a cabinet key (Back P1 / Back P2 / Operator), like tapping
// it on a keyboard.
void TapKey(int key) {
    RIO_Android_KeyEvent(key, 1, NowSeconds());
    std::thread([key] {
        std::this_thread::sleep_for(std::chrono::milliseconds(80));
        RIO_Android_KeyEvent(key, 0, NowSeconds());
    }).detach();
}

// ---- Java (RaveItOutActivity): the layout toast and the Back/Operator menu --
// Called on the android_main thread; the Java side moves to its UI thread.
JNIEnv *ActivityEnv() {
    thread_local JNIEnv *s_pEnv = nullptr;   // each activity has its own android_main thread
    if (!s_pEnv && g_pApp) g_pApp->activity->vm->AttachCurrentThread(&s_pEnv, nullptr);
    return s_pEnv;
}

void CallActivity(const char *method, const char *sig, const char *text = nullptr) {
    JNIEnv *env = ActivityEnv();
    if (!env || !g_pApp) return;
    jobject act = g_pApp->activity->clazz;
    jclass cls = env->GetObjectClass(act);
    jmethodID m = env->GetMethodID(cls, method, sig);
    if (m) {
        if (text) {
            jstring s = env->NewStringUTF(text);
            env->CallVoidMethod(act, m, s);
            env->DeleteLocalRef(s);
        } else {
            env->CallVoidMethod(act, m);
        }
    }
    if (env->ExceptionCheck()) env->ExceptionClear();
    env->DeleteLocalRef(cls);
}

std::string LayoutFile() { return g_sDataDir + "/Save/AndroidPadLayout.txt"; }

void LoadLayout() {
    if (FILE *f = fopen(LayoutFile().c_str(), "r")) {
        int l = 0;
        if (fscanf(f, "%d", &l) == 1 && l >= 0 && l < kNumLayouts) g_iLayout = l;
        fclose(f);
    }
}

void NextLayout(double t) {
    ReleaseAll(t);
    g_iLayout = (g_iLayout + 1) % kNumLayouts;
    if (FILE *f = fopen(LayoutFile().c_str(), "w")) { fprintf(f, "%d\n", g_iLayout.load()); fclose(f); }
    CallActivity("showMessage", "(Ljava/lang/String;)V", LayoutName(g_iLayout));
}

int32_t HandleInput(android_app *app, AInputEvent *event) {
    const double t = AInputEvent_getType(event) == AINPUT_EVENT_TYPE_MOTION
        ? AMotionEvent_getEventTime(event) * 1e-9 : AKeyEvent_getEventTime(event) * 1e-9;

    if (AInputEvent_getType(event) == AINPUT_EVENT_TYPE_KEY) {
        if (AKeyEvent_getKeyCode(event) != AKEYCODE_BACK) return 0;
        const int a = AKeyEvent_getAction(event);
        if (a == AKEY_EVENT_ACTION_DOWN && AKeyEvent_getRepeatCount(event) == 0)
            RIO_Android_KeyEvent(RIO_Android_KeyBackP1, 1, t);
        else if (a == AKEY_EVENT_ACTION_UP)
            RIO_Android_KeyEvent(RIO_Android_KeyBackP1, 0, t);
        return 1;   // don't let Android close the app
    }
    if (AInputEvent_getType(event) != AINPUT_EVENT_TYPE_MOTION || !app->window) return 0;

    const int w = ANativeWindow_getWidth(app->window), h = ANativeWindow_getHeight(app->window);
    static int s_iLastW = 0, s_iLastH = 0;
    if (w != s_iLastW || h != s_iLastH) {   // rotated: the fingers no longer match the pads
        if (s_iLastW) ReleaseAll(t);
        s_iLastW = w; s_iLastH = h;
    }
    const int32_t raw = AMotionEvent_getAction(event);
    const int action = raw & AMOTION_EVENT_ACTION_MASK;
    const size_t idx = (raw & AMOTION_EVENT_ACTION_POINTER_INDEX_MASK) >> AMOTION_EVENT_ACTION_POINTER_INDEX_SHIFT;

    switch (action) {
    case AMOTION_EVENT_ACTION_DOWN:
    case AMOTION_EVENT_ACTION_POINTER_DOWN: {
        Finger *f = FindFinger(AMotionEvent_getPointerId(event, idx), true);
        if (!f) break;
        const float x = AMotionEvent_getX(event, idx), y = AMotionEvent_getY(event, idx);
        for (int b = 0; b < kNumButtons; ++b) {
            if (ButtonRect(b, w, h).Contains(x, y)) { f->button = b; ++g_ButtonFingers[b]; break; }
        }
        if (f->button >= 0) break;   // acts on release, like a button
        const unsigned mask = PanelsAt(x, y, ContactRadius(event, idx), w, h);
        if (mask) SetFingerPanels(*f, mask, t);
        else { f->menu = true; PanBegin(f->id, x, y, t); }
        break;
    }
    case AMOTION_EVENT_ACTION_MOVE:
        for (size_t p = 0; p < AMotionEvent_getPointerCount(event); ++p) {
            Finger *f = FindFinger(AMotionEvent_getPointerId(event, p), false);
            if (f && f->menu)
                PanMove(f->id, AMotionEvent_getX(event, p), AMotionEvent_getY(event, p), t);
            else if (f && f->button < 0)
                SetFingerPanels(*f, PanelsAt(AMotionEvent_getX(event, p), AMotionEvent_getY(event, p),
                                             ContactRadius(event, p), w, h), t);
        }
        break;
    case AMOTION_EVENT_ACTION_UP:
    case AMOTION_EVENT_ACTION_POINTER_UP:
        if (Finger *f = FindFinger(AMotionEvent_getPointerId(event, idx), false)) {
            const int b = f->button;
            const float x = AMotionEvent_getX(event, idx), y = AMotionEvent_getY(event, idx);
            const bool inside = b >= 0 && ButtonRect(b, w, h).Contains(x, y);
            if (f->menu) { PanEnd(f->id, x, y, t, false); f->menu = false; }
            ReleaseFinger(*f, t);
            if (inside && b == kButtonSwitch) NextLayout(t);
            else if (inside && b == kButtonMenu) CallActivity("showKeysMenu", "()V");
        }
        break;
    case AMOTION_EVENT_ACTION_CANCEL:
        ReleaseAll(t);
        break;
    }
    return 1;
}

// ---- lifecycle --------------------------------------------------------------
void HandleCmd(android_app *app, int32_t cmd) {
    std::unique_lock<std::mutex> l(g_Lock);
    // After an install Android starts a second activity while the first is
    // still shutting down, and the old one's PAUSE / TERM_WINDOW arrive after
    // the new one took over. They must not touch the new one's state (that was
    // the black screen after installs: the new window was cleared and the game
    // waited forever). The old one only has to wait for the game to let go of
    // its window.
    if (app != g_pApp) {
        if (cmd == APP_CMD_TERM_WINDOW) {
            const int cur = g_iGeneration;
            g_Changed.wait_for(l, std::chrono::seconds(2), [&] { return g_iGameHolds == cur || g_iGameHolds == 0; });
            LOGI("old activity's window released");
        }
        return;
    }
    switch (cmd) {
    case APP_CMD_INIT_WINDOW:
        g_pWindow = app->window;
        ++g_iGeneration;
        LOGI("window %dx%d (generation %d)", ANativeWindow_getWidth(g_pWindow),
             ANativeWindow_getHeight(g_pWindow), g_iGeneration);
        break;
    case APP_CMD_TERM_WINDOW: {
        const int old = g_iGeneration;
        g_pWindow = nullptr;
        ++g_iGeneration;
        g_Changed.notify_all();
        // Android destroys the window when we return: wait (up to 2 s) until
        // the game has dropped its EGL surface on it.
        g_Changed.wait_for(l, std::chrono::seconds(2), [&] { return g_iGameHolds != old; });
        LOGI("window released");
        break;
    }
    case APP_CMD_RESUME: g_bResumed = true; break;
    case APP_CMD_PAUSE: g_bResumed = false; break;
    case APP_CMD_GAINED_FOCUS: g_bFocused = true; break;
    case APP_CMD_LOST_FOCUS: g_bFocused = false; break;
    // DESTROY doesn't stop the game: Android can destroy this activity and
    // create a new one in the same process (e.g. the post-update relaunch),
    // and the new one takes over the running game (see android_main).
    default: break;
    }
    g_Changed.notify_all();
}

} // namespace

// ---- AndroidBridge.h: called by the game thread -----------------------------
extern "C" ANativeWindow *RIO_Android_AcquireWindow(int *piGeneration) {
    std::unique_lock<std::mutex> l(g_Lock);
    g_iGameHolds = 0;          // whatever we had is gone
    g_Changed.notify_all();
    g_Changed.wait(l, [] { return g_pWindow != nullptr || g_bQuit; });
    if (g_bQuit) return nullptr;
    g_iGameHolds = *piGeneration = g_iGeneration;
    return g_pWindow;
}

extern "C" int RIO_Android_WindowGeneration(void) {
    std::lock_guard<std::mutex> l(g_Lock);
    return g_pWindow ? g_iGeneration : 0;
}

extern "C" void RIO_Android_GetWindowSize(int *pWidth, int *pHeight) {
    std::unique_lock<std::mutex> l(g_Lock);
    g_Changed.wait_for(l, std::chrono::seconds(5), [] { return g_pWindow != nullptr || g_bQuit; });
    *pWidth = g_pWindow ? ANativeWindow_getWidth(g_pWindow) : 0;
    *pHeight = g_pWindow ? ANativeWindow_getHeight(g_pWindow) : 0;
}

std::atomic<int> g_iTopInset{0};
extern "C" int RIO_Android_GetTopInset(void) { return g_iTopInset; }
extern "C" JNIEXPORT void JNICALL
Java_io_github_raveitoutofficial_raveitout_RaveItOutActivity_nativeInsets(JNIEnv *, jobject, jint top) {
    g_iTopInset = top;
}

extern "C" int RIO_Android_GetRefreshRate(void) { return 120; }   // Pixel 10 Pro XL panel max

extern "C" const char *RIO_Android_GetDataDir(void) { return g_sDataDir.c_str(); }

extern "C" int RIO_Android_WaitWhileInactive(void) {
    std::unique_lock<std::mutex> l(g_Lock);
    if (ActiveLocked() || g_bQuit) return 0;
    g_Changed.wait(l, [] { return ActiveLocked() || g_bQuit; });
    return 1;
}

extern "C" int RIO_Android_GetOverlay(int w, int h, struct RIO_Android_Overlay *o) {
    if (w <= 0 || h <= 0) return 0;
    Rect r[kMaxPanels];
    o->iNumPanels = ComputePanels(g_iLayout, w, h, r);
    for (int i = 0; i < o->iNumPanels; ++i) {
        o->fPanels[i][0] = r[i].x; o->fPanels[i][1] = r[i].y;
        o->fPanels[i][2] = r[i].w; o->fPanels[i][3] = r[i].h;
        o->bPanelLit[i] = g_PanelFingers[i].load() > 0;
    }
    for (int b = 0; b < kNumButtons; ++b) {
        const Rect br = ButtonRect(b, w, h);
        o->fButtons[b][0] = br.x; o->fButtons[b][1] = br.y;
        o->fButtons[b][2] = br.w; o->fButtons[b][3] = br.h;
        o->bButtonLit[b] = g_ButtonFingers[b].load() > 0;
    }
    return o->iNumPanels;
}

// From RaveItOutActivity's Back/Operator menu (UI thread).
extern "C" JNIEXPORT void JNICALL
Java_io_github_raveitoutofficial_raveitout_RaveItOutActivity_nativeKey(JNIEnv *, jobject, jint key) {
    if (key >= RIO_Android_KeyBackP1 && key < RIO_Android_NumKeys) TapKey(key);
}

extern "C" int RIO_Android_OpenURL(const char *) { return 0; }   // TODO: Intent via JNI

// ---- entry point ------------------------------------------------------------
void android_main(android_app *app) {
    app->onAppCmd = HandleCmd;
    app->onInputEvent = HandleInput;
    {
        std::lock_guard<std::mutex> l(g_Lock);
        g_pApp = app;
        const int32_t dpi = AConfiguration_getDensity(app->config);
        if (dpi > 0 && dpi != ACONFIGURATION_DENSITY_ANY && dpi != ACONFIGURATION_DENSITY_NONE)
            g_fDp = dpi / 160.0f;
        g_bResumed = g_bFocused = false;
    }

    // The game runs once per process. Android may destroy this activity and
    // start a new one in the same process (after an install, systemui reopens
    // the app while the first copy is still loading); the new activity just
    // hands the running game its window.
    static bool s_bStarted = false;
    if (!s_bStarted) {
        s_bStarted = true;
        g_sDataDir = app->activity->externalDataPath ? app->activity->externalDataPath : app->activity->internalDataPath;
        StartLogPipe();
        for (int sig : {SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGFPE}) signal(sig, CrashSignal);
        LOGI("Rave It Out (Android) starting; data dir %s", g_sDataDir.c_str());
        LoadLayout();
        std::thread(MenuThread).detach();
        std::thread game(GameThread);
        game.detach();   // sm_main exits the process itself on quit
    } else {
        LOGI("new activity; the game is already running");
    }

    while (!app->destroyRequested) {
        int events;
        android_poll_source *source;
        if (ALooper_pollOnce(-1, nullptr, &events, reinterpret_cast<void **>(&source)) >= 0 && source)
            source->process(app, source);
    }
    {
        std::lock_guard<std::mutex> l(g_Lock);
        if (g_pApp == app) {   // not when a newer activity has taken over
            g_pApp = nullptr;
            g_pWindow = nullptr;
            g_bResumed = g_bFocused = false;
        }
    }
    g_Changed.notify_all();
}
