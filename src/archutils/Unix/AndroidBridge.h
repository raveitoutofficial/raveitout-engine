#ifndef ANDROID_BRIDGE_H
#define ANDROID_BRIDGE_H

/* The link between the engine (a static library on Android) and the
 * NativeActivity shell (android/app/src/main/cpp/main.cpp). Same idea as
 * iOSBridge.h: the shell owns the activity, its looper and the window; the
 * engine runs sm_main() on its own thread and asks the shell for these through
 * plain C calls. "Implemented in the shell" unless noted. */

#ifdef __cplusplus
extern "C" {
#endif

struct ANativeWindow;

/* The window to draw into. Blocks until the shell has one (the app may start
 * or come back from the background without a window). *piGeneration changes
 * every time the window is replaced, so the engine knows to rebuild its EGL
 * surface. Returns NULL only when the app is shutting down. */
struct ANativeWindow *RIO_Android_AcquireWindow( int *piGeneration );

/* Current window generation (cheap; called every frame). 0 = no window now. */
int RIO_Android_WindowGeneration( void );

/* Current window size in pixels (0x0 if there is no window). */
void RIO_Android_GetWindowSize( int *pWidth, int *pHeight );

/* Pixels at the top of the window the camera cutout covers (portrait), so the
 * game can sit below it. Set by the Java activity from the window insets. */
int RIO_Android_GetTopInset( void );

/* Where the game's 16:9 picture goes in a window of w x h (origin top-left):
 * centred in landscape, at the top (below the camera) in portrait. One rule for
 * the engine (LowLevelWindow_Android::GameRect) and the shell's pad layouts. */
void RIO_Android_GameRect( int w, int h, int *pX, int *pY, int *pW, int *pH );

/* Display refresh rate in Hz (120 on the Pixel 10 Pro XL). */
int RIO_Android_GetRefreshRate( void );

/* The app's external files dir: game data, Songs, Save, Logs all live here
 * (/sdcard/Android/data/<package>/files). */
const char *RIO_Android_GetDataDir( void );

/* Called by the engine once a frame. Blocks while the app is paused or has no
 * window (home screen, recents, screen off). Returns 1 if it waited. */
int RIO_Android_WaitWhileInactive( void );

/* The on-screen controls, for drawing, in pixels (x, y, w, h; origin top-left)
 * for a window of iWidth x iHeight: the pad panels of the current layout
 * (0-4 P1 DownLeft..DownRight, 5-9 P2) and the two buttons (switch layout,
 * Back/Operator menu), each with whether a finger is on it. The shell owns the
 * layout so drawing and touch always agree. Returns the number of panels. */
struct RIO_Android_Overlay
{
	int iNumPanels;
	float fPanels[10][4];
	int bPanelLit[10];
	float fButtons[2][4];	/* 0 = switch layout, 1 = Back/Operator menu */
	int bButtonLit[2];
};
int RIO_Android_GetOverlay( int iWidth, int iHeight, struct RIO_Android_Overlay *pOut );

/* Open a URL in the browser. */
int RIO_Android_OpenURL( const char *szUrl );

/* Implemented by the engine (InputHandler_Android), called by the shell from
 * its thread: panel 0-4 = P1 DownLeft, UpLeft, Center, UpRight, DownRight,
 * 5-9 = P2; 10 = P1 Back, 11 = P2 Back, 12 = Operator.
 * fTimestamp = seconds on CLOCK_MONOTONIC (AMotionEvent_getEventTime / 1e9),
 * the same clock the engine's timers use. */
enum { RIO_Android_KeyBackP1 = 10, RIO_Android_KeyBackP2, RIO_Android_KeyOperator, RIO_Android_NumKeys };
void RIO_Android_PanelEvent( int iPanel, int bDown, double fTimestamp );

/* Implemented by the engine: the keys the pads don't have, iKey =
 * RIO_Android_KeyBackP1 / KeyBackP2 / KeyOperator. */
void RIO_Android_KeyEvent( int iKey, int bDown, double fTimestamp );

/* Like RIO_Android_PanelEvent, but from a gesture on the game picture (swipe =
 * DownLeft/DownRight steps, tap = Center). Ignored during gameplay. */
void RIO_Android_MenuEvent( int iPanel, int bDown, double fTimestamp );

/* Implemented by the engine: the game's own log, callable from the shell. */
void RIO_Android_Log( const char *szLine );

#ifdef __cplusplus
}

/* Implemented by the engine (StepMania.cpp): the game's main(). */
int sm_main( int argc, char *argv[] );
#endif

#endif
