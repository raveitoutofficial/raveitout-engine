// Rave It Out for Android — step 1 shell ("first light").
//
// Proves the pieces the engine port needs on the Pixel 10 Pro XL before the
// engine itself is linked in:
//   - NativeActivity + android_native_app_glue lifecycle (pause/resume/rotate)
//   - EGL with an OpenGL ES 3 context, vsync'd swaps, 120 Hz requested
//   - multi-touch: five pump panels in a strip at the bottom (scissor clears,
//     no shaders needed), lit while a finger is on them
//   - a bar sweeping across the screen to eyeball frame pacing
// Logs GPU strings and FPS once a second: `adb logcat -s RaveItOut`.

#include <android/log.h>
#include <android/native_window.h>
#include <android_native_app_glue.h>
#include <EGL/egl.h>
#include <GLES3/gl3.h>
#include <time.h>
#include <algorithm>
#include <cmath>

#define LOGI(...) __android_log_print(ANDROID_LOG_INFO, "RaveItOut", __VA_ARGS__)
#define LOGE(...) __android_log_print(ANDROID_LOG_ERROR, "RaveItOut", __VA_ARGS__)

namespace {

constexpr int kPanels = 5;   // DownLeft, UpLeft, Center, UpRight, DownRight

struct Engine {
    android_app *app = nullptr;
    EGLDisplay display = EGL_NO_DISPLAY;
    EGLSurface surface = EGL_NO_SURFACE;
    EGLContext context = EGL_NO_CONTEXT;
    EGLConfig config = nullptr;
    int width = 0, height = 0;
    bool focused = false;
    bool panelDown[kPanels] = {};
    double startTime = 0, statTime = 0;
    int statFrames = 0;
    double worstFrame = 0, lastFrame = 0;
};

double Now() {
    timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec + ts.tv_nsec * 1e-9;
}

bool InitDisplay(Engine &e) {
    if (e.display == EGL_NO_DISPLAY) {
        e.display = eglGetDisplay(EGL_DEFAULT_DISPLAY);
        eglInitialize(e.display, nullptr, nullptr);
        const EGLint attribs[] = {
            EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT,
            EGL_SURFACE_TYPE, EGL_WINDOW_BIT,
            EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8,
            EGL_DEPTH_SIZE, 16, EGL_NONE};
        EGLint n = 0;
        if (!eglChooseConfig(e.display, attribs, &e.config, 1, &n) || n < 1) {
            LOGE("eglChooseConfig failed");
            return false;
        }
        const EGLint ctxAttribs[] = {EGL_CONTEXT_MAJOR_VERSION, 3, EGL_CONTEXT_MINOR_VERSION, 2, EGL_NONE};
        e.context = eglCreateContext(e.display, e.config, EGL_NO_CONTEXT, ctxAttribs);
        if (e.context == EGL_NO_CONTEXT) {
            LOGE("eglCreateContext (ES 3.2) failed: 0x%x", eglGetError());
            return false;
        }
    }
    e.surface = eglCreateWindowSurface(e.display, e.config, e.app->window, nullptr);
    if (e.surface == EGL_NO_SURFACE || !eglMakeCurrent(e.display, e.surface, e.surface, e.context)) {
        LOGE("window surface failed: 0x%x", eglGetError());
        return false;
    }
    eglSwapInterval(e.display, 1);
    eglQuerySurface(e.display, e.surface, EGL_WIDTH, &e.width);
    eglQuerySurface(e.display, e.surface, EGL_HEIGHT, &e.height);
    // Ask the compositor for 120 Hz (the panel is LTPO 1-120 Hz).
    ANativeWindow_setFrameRate(e.app->window, 120.f, ANATIVEWINDOW_FRAME_RATE_COMPATIBILITY_FIXED_SOURCE);
    LOGI("GL_VENDOR=%s GL_RENDERER=%s GL_VERSION=%s", glGetString(GL_VENDOR),
         glGetString(GL_RENDERER), glGetString(GL_VERSION));
    LOGI("surface %dx%d", e.width, e.height);
    e.statTime = e.lastFrame = Now();
    if (e.startTime == 0) e.startTime = e.statTime;
    return true;
}

void TermSurface(Engine &e) {
    if (e.surface != EGL_NO_SURFACE) {
        eglMakeCurrent(e.display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
        eglDestroySurface(e.display, e.surface);
        e.surface = EGL_NO_SURFACE;
    }
}

void FillRect(int x, int y, int w, int h, float r, float g, float b) {
    glScissor(x, y, w, h);
    glClearColor(r, g, b, 1);
    glClear(GL_COLOR_BUFFER_BIT);
}

void DrawFrame(Engine &e) {
    if (e.surface == EGL_NO_SURFACE) return;
    const double now = Now();
    e.worstFrame = std::max(e.worstFrame, now - e.lastFrame);
    e.lastFrame = now;

    // Re-read the size every frame: after a rotation the surface is resized a
    // frame or two AFTER APP_CMD_CONFIG_CHANGED / WINDOW_RESIZED arrive, so a
    // size read at those events can still be the old orientation's.
    int w = 0, h = 0;
    eglQuerySurface(e.display, e.surface, EGL_WIDTH, &w);
    eglQuerySurface(e.display, e.surface, EGL_HEIGHT, &h);
    if (w != e.width || h != e.height) {
        e.width = w;
        e.height = h;
        LOGI("surface now %dx%d", w, h);
    }
    glViewport(0, 0, e.width, e.height);

    glDisable(GL_SCISSOR_TEST);
    glClearColor(0.05f, 0.02f, 0.10f, 1);   // Miami night purple
    glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT);
    glEnable(GL_SCISSOR_TEST);

    // Sweeping bar: one pass per second. Judder shows up as uneven steps.
    const double t = now - e.startTime;
    const int barW = e.width / 20;
    const int barX = int(std::fmod(t, 1.0) * (e.width + barW)) - barW;
    FillRect(barX, e.height / 2, barW, e.height / 6, 1.0f, 0.2f, 0.6f);

    // Pump panel strip along the bottom fifth of the screen.
    const int stripH = e.height / 5, panelW = e.width / kPanels;
    static const float colors[kPanels][3] = {
        {0.2f, 0.4f, 1.0f}, {1.0f, 0.2f, 0.2f}, {1.0f, 0.85f, 0.1f}, {1.0f, 0.2f, 0.2f}, {0.2f, 0.4f, 1.0f}};
    for (int i = 0; i < kPanels; ++i) {
        const float k = e.panelDown[i] ? 1.0f : 0.25f;
        FillRect(i * panelW + 4, 4, panelW - 8, stripH - 8,
                 colors[i][0] * k, colors[i][1] * k, colors[i][2] * k);
    }

    eglSwapBuffers(e.display, e.surface);

    ++e.statFrames;
    if (now - e.statTime >= 1.0) {
        LOGI("FPS %.1f, worst frame %.1f ms", e.statFrames / (now - e.statTime), e.worstFrame * 1000);
        e.statFrames = 0;
        e.statTime = now;
        e.worstFrame = 0;
    }
}

int32_t HandleInput(android_app *app, AInputEvent *event) {
    auto &e = *static_cast<Engine *>(app->userData);
    if (AInputEvent_getType(event) != AINPUT_EVENT_TYPE_MOTION) return 0;
    const int action = AMotionEvent_getAction(event) & AMOTION_EVENT_ACTION_MASK;
    const int liftIdx = (action == AMOTION_EVENT_ACTION_POINTER_UP)
        ? (AMotionEvent_getAction(event) & AMOTION_EVENT_ACTION_POINTER_INDEX_MASK) >> AMOTION_EVENT_ACTION_POINTER_INDEX_SHIFT
        : -1;
    std::fill(std::begin(e.panelDown), std::end(e.panelDown), false);
    if (action != AMOTION_EVENT_ACTION_UP && action != AMOTION_EVENT_ACTION_CANCEL && e.width > 0) {
        const size_t count = AMotionEvent_getPointerCount(event);
        for (size_t p = 0; p < count; ++p) {
            if (int(p) == liftIdx) continue;
            const float x = AMotionEvent_getX(event, p), y = AMotionEvent_getY(event, p);
            if (y < e.height - e.height / 5) continue;   // only the bottom strip
            const int panel = std::clamp(int(x / (e.width / kPanels)), 0, kPanels - 1);
            e.panelDown[panel] = true;
        }
    }
    return 1;
}

void HandleCmd(android_app *app, int32_t cmd) {
    auto &e = *static_cast<Engine *>(app->userData);
    switch (cmd) {
    case APP_CMD_INIT_WINDOW:
        if (app->window) InitDisplay(e);
        break;
    case APP_CMD_TERM_WINDOW:
        TermSurface(e);
        break;
    case APP_CMD_GAINED_FOCUS: e.focused = true; break;
    case APP_CMD_LOST_FOCUS: e.focused = false; break;
    default: break;
    }
}

} // namespace

void android_main(android_app *app) {
    Engine e;
    e.app = app;
    app->userData = &e;
    app->onAppCmd = HandleCmd;
    app->onInputEvent = HandleInput;
    LOGI("Rave It Out (Android shell) starting");

    while (!app->destroyRequested) {
        int events;
        android_poll_source *source;
        // Block when we have nothing to draw; otherwise poll and render.
        auto timeout = [&] { return (e.focused && e.surface != EGL_NO_SURFACE) ? 0 : -1; };
        while (ALooper_pollOnce(timeout(), nullptr, &events, reinterpret_cast<void **>(&source)) >= 0) {
            if (source) source->process(app, source);
            if (app->destroyRequested) break;
        }
        if (e.focused) DrawFrame(e);
    }
    TermSurface(e);
    if (e.context != EGL_NO_CONTEXT) eglDestroyContext(e.display, e.context);
    if (e.display != EGL_NO_DISPLAY) eglTerminate(e.display);
}
