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

/* Open a URL in Safari. */
int RIO_iOS_OpenURL( const char *szUrl );

#ifdef __cplusplus
}
#endif

#endif
