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
#include <android_native_app_glue.h>
#include <unistd.h>
#include <algorithm>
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

// ---- touch ------------------------------------------------------------------
// Each finger is a circle the size of its contact (like the iPad): it presses
// every panel the circle overlaps, so a finger on the line between two panels
// presses both, like a foot on a real pad, and it slides from panel to panel.
// A touch that starts on no panel is a menu Center press instead.
struct Finger { int32_t id = -1; unsigned mask = 0; bool menu = false; };
Finger g_Fingers[10];

Finger *FindFinger(int32_t id, bool create) {
    for (auto &f : g_Fingers) if (f.id == id) return &f;
    if (!create) return nullptr;
    for (auto &f : g_Fingers) if (f.id == -1) { f = Finger{id, 0, false}; return &f; }
    return nullptr;
}

// The pads: a row of five along the bottom (DownLeft, UpLeft, Center, UpRight,
// DownRight), a fifth of the screen tall, lifted off the bottom edge - a finger
// sliding up from there is Android's Home gesture. The engine draws them from
// the same rectangles (RIO_Android_GetPanels).
struct Rect { float x, y, w, h; };
Rect PanelRect(int i, int w, int h) {
    const float gap = h * 0.012f, lift = h * 0.06f;   // lift: keep in step with RaveItOutActivity
    const float ph = h * 0.20f, pw = (w - gap * (kPanels + 1)) / kPanels;
    return Rect{gap + i * (pw + gap), h - lift - ph, pw, ph};
}

// Every panel the contact circle overlaps (bit i = panel i).
unsigned PanelsAt(float x, float y, float rad, int w, int h) {
    if (w <= 0 || h <= 0) return 0;
    unsigned mask = 0;
    for (int i = 0; i < kPanels; ++i) {
        const Rect r = PanelRect(i, w, h);
        const float dx = x - std::clamp(x, r.x, r.x + r.w);
        const float dy = y - std::clamp(y, r.y, r.y + r.h);
        if (dx * dx + dy * dy <= rad * rad) mask |= 1u << i;
    }
    return mask;
}

// Contact radius from the touch size, kept between ~10 and ~40 pt like the iPad
// (2.2-9% of the screen's short side), so even a fingertip spans the gaps.
float ContactRadius(const AInputEvent *e, size_t p, int h) {
    const float r = AMotionEvent_getTouchMajor(e, p) * 0.5f;
    return std::clamp(r, h * 0.022f, h * 0.09f);
}

std::atomic<int> g_PanelFingers[kPanels];   // fingers on each panel

// A panel goes down when its first finger arrives and up when its last one
// leaves, so two fingers on one panel don't release it early.
void SetFingerPanels(Finger &f, unsigned mask, double t) {
    const unsigned changed = mask ^ f.mask;
    for (int i = 0; i < kPanels; ++i) {
        if (!(changed & (1u << i))) continue;
        if (mask & (1u << i)) {
            if (g_PanelFingers[i]++ == 0) RIO_Android_PanelEvent(i, 1, t);
        } else {
            if (--g_PanelFingers[i] == 0) RIO_Android_PanelEvent(i, 0, t);
        }
    }
    f.mask = mask;
}

void ReleaseFinger(Finger &f, double t) {
    SetFingerPanels(f, 0, t);
    if (f.menu) RIO_Android_MenuEvent(2, 0, t);
    f = Finger{};
}

int32_t HandleInput(android_app *app, AInputEvent *event) {
    const double t = AInputEvent_getType(event) == AINPUT_EVENT_TYPE_MOTION
        ? AMotionEvent_getEventTime(event) * 1e-9 : AKeyEvent_getEventTime(event) * 1e-9;

    if (AInputEvent_getType(event) == AINPUT_EVENT_TYPE_KEY) {
        if (AKeyEvent_getKeyCode(event) != AKEYCODE_BACK) return 0;
        const int a = AKeyEvent_getAction(event);
        if (a == AKEY_EVENT_ACTION_DOWN && AKeyEvent_getRepeatCount(event) == 0)
            RIO_Android_PanelEvent(RIO_Android_KeyBackP1, 1, t);
        else if (a == AKEY_EVENT_ACTION_UP)
            RIO_Android_PanelEvent(RIO_Android_KeyBackP1, 0, t);
        return 1;   // don't let Android close the app
    }
    if (AInputEvent_getType(event) != AINPUT_EVENT_TYPE_MOTION || !app->window) return 0;

    const int w = ANativeWindow_getWidth(app->window), h = ANativeWindow_getHeight(app->window);
    const int32_t raw = AMotionEvent_getAction(event);
    const int action = raw & AMOTION_EVENT_ACTION_MASK;
    const size_t idx = (raw & AMOTION_EVENT_ACTION_POINTER_INDEX_MASK) >> AMOTION_EVENT_ACTION_POINTER_INDEX_SHIFT;

    switch (action) {
    case AMOTION_EVENT_ACTION_DOWN:
    case AMOTION_EVENT_ACTION_POINTER_DOWN: {
        Finger *f = FindFinger(AMotionEvent_getPointerId(event, idx), true);
        if (!f) break;
        const unsigned mask = PanelsAt(AMotionEvent_getX(event, idx), AMotionEvent_getY(event, idx),
                                       ContactRadius(event, idx, h), w, h);
        if (mask) SetFingerPanels(*f, mask, t);
        else { f->menu = true; RIO_Android_MenuEvent(2, 1, t); }
        break;
    }
    case AMOTION_EVENT_ACTION_MOVE:
        for (size_t p = 0; p < AMotionEvent_getPointerCount(event); ++p) {
            Finger *f = FindFinger(AMotionEvent_getPointerId(event, p), false);
            if (f && !f->menu)
                SetFingerPanels(*f, PanelsAt(AMotionEvent_getX(event, p), AMotionEvent_getY(event, p),
                                             ContactRadius(event, p, h), w, h), t);
        }
        break;
    case AMOTION_EVENT_ACTION_UP:
    case AMOTION_EVENT_ACTION_POINTER_UP:
        if (Finger *f = FindFinger(AMotionEvent_getPointerId(event, idx), false)) ReleaseFinger(*f, t);
        break;
    case AMOTION_EVENT_ACTION_CANCEL:
        for (auto &f : g_Fingers) if (f.id != -1) ReleaseFinger(f, t);
        break;
    }
    return 1;
}

// ---- lifecycle --------------------------------------------------------------
void HandleCmd(android_app *app, int32_t cmd) {
    std::unique_lock<std::mutex> l(g_Lock);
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

extern "C" int RIO_Android_GetRefreshRate(void) { return 120; }   // Pixel 10 Pro XL panel max

extern "C" const char *RIO_Android_GetDataDir(void) { return g_sDataDir.c_str(); }

extern "C" int RIO_Android_WaitWhileInactive(void) {
    std::unique_lock<std::mutex> l(g_Lock);
    if (ActiveLocked() || g_bQuit) return 0;
    g_Changed.wait(l, [] { return ActiveLocked() || g_bQuit; });
    return 1;
}

extern "C" int RIO_Android_GetPanels(int w, int h, float *pRects, int *pLit, int iMax) {
    const int n = std::min(iMax, kPanels);
    for (int i = 0; i < n; ++i) {
        const Rect r = PanelRect(i, w, h);
        pRects[i * 4 + 0] = r.x; pRects[i * 4 + 1] = r.y;
        pRects[i * 4 + 2] = r.w; pRects[i * 4 + 3] = r.h;
        pLit[i] = g_PanelFingers[i].load() > 0;
    }
    return n;
}

extern "C" int RIO_Android_OpenURL(const char *) { return 0; }   // TODO: Intent via JNI

// ---- entry point ------------------------------------------------------------
void android_main(android_app *app) {
    app->onAppCmd = HandleCmd;
    app->onInputEvent = HandleInput;
    {
        std::lock_guard<std::mutex> l(g_Lock);
        g_pApp = app;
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
        if (g_pApp == app) g_pApp = nullptr;
        g_pWindow = nullptr;
        g_bResumed = g_bFocused = false;
    }
    g_Changed.notify_all();
}
