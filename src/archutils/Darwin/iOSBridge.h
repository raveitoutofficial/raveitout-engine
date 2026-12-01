#ifndef IOS_BRIDGE_H
#define IOS_BRIDGE_H

/* The link between the engine (a static library on iOS) and the iPad app shell
 * (Objective-C, in the Xcode project under ios/RaveItOut). The shell owns UIKit
 * and the main thread; the engine runs sm_main() on its own thread and asks the
 * shell for these through plain C calls. Implemented in the shell. */

#ifdef __cplusplus
extern "C" {
#endif

/* The CAMetalLayer the game draws into (a CAMetalLayer *). Created by the shell
 * on the main thread before the game thread starts. */
void *RIO_iOS_GetMetalLayer( void );

/* Size in pixels the game should render at (the layer's drawable size). */
void RIO_iOS_GetRenderSize( int *pWidth, int *pHeight );

/* Display refresh rate in Hz (120 on ProMotion iPads). */
int RIO_iOS_GetRefreshRate( void );

/* Read-only game data inside the app bundle (Themes, NoteSkins, Data...). */
const char *RIO_iOS_GetDataDir( void );

/* The app's Documents folder (Save, Songs, Logs...); visible in the Files app. */
const char *RIO_iOS_GetDocumentsDir( void );

/* Implemented by the engine (InputHandler_iOS), called by the shell from any
 * thread: panel 0-4 = P1 DownLeft, UpLeft, Center, UpRight, DownRight, 5-9 = P2;
 * timestamp = UITouch.timestamp. */
void RIO_iOS_PanelEvent( int iPanel, int bDown, double fTimestamp );

/* Like RIO_iOS_PanelEvent, but from a gesture on the game picture (swipe =
 * DownLeft/DownRight steps, tap = Center). Ignored during gameplay, so only
 * menus such as the song wheel react to it. */
void RIO_iOS_MenuEvent( int iPanel, int bDown, double fTimestamp );

/* Cabinet buttons the pads don't have, pressed from the shell's controls menu.
 * They are the engine's default keyboard keys for those buttons. */
enum { RIO_iOS_KeyBackP1 = 10, RIO_iOS_KeyBackP2, RIO_iOS_KeyOperator, RIO_iOS_NumKeys };
void RIO_iOS_KeyEvent( int iKey, int bDown, double fTimestamp );

/* A key on a hardware keyboard (Magic Keyboard, Bluetooth, USB): iHIDUsage is
 * the USB HID usage (GCKeyCode / UIKeyboardHIDUsage). The engine turns it into
 * its own KEY_*, so the whole keyboard works (the editor needs most of it). */
void RIO_iOS_RawKeyEvent( int iHIDUsage, int bDown, double fTimestamp );

/* 0 = not editing; 1 = the step editor is in its editing state with 5 lanes,
 * 2 = with 10 lanes (doubles). The shell shows its touch editor panel then.
 * Playing or recording in the editor reports 0, so the pads come back. */
int RIO_iOS_EditorMode( void );

/* Called by the engine once a frame before presenting. Blocks while the app is
 * not active (home screen, app switcher, Control Center): iOS doesn't allow GPU
 * work in the background. Returns 1 if it waited. Implemented in the shell. */
int RIO_iOS_WaitWhileInactive( void );

/* Open a URL in Safari. */
int RIO_iOS_OpenURL( const char *szUrl );

/* Write a line to the game log (callable from the shell, any thread). */
void RIO_iOS_Log( const char *szLine );

#ifdef __cplusplus
}
#endif

#endif
