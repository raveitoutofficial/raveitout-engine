#ifndef LOW_LEVEL_WINDOW_IOS_H
#define LOW_LEVEL_WINDOW_IOS_H

#include "archutils/Darwin/iOSBridge.h"
#include "LowLevelWindow.h"
#include "RageDisplay.h"

/* iPad/iPhone window (ios-port branch). The app shell owns the UIView and its
 * CAMetalLayer; this class only reports its size and hands the layer to
 * RageDisplay_Metal. The game always runs full screen at the layer's size. */
class LowLevelWindow_iOS : public LowLevelWindow
{
	ActualVideoModeParams m_CurrentParams;

public:
	LowLevelWindow_iOS( bool bMetal = true );

	void *GetMetalLayer() const;
	/* CAMetalLayer's nextDrawable already paces us to the display. */
	// No GPU work while the app is in the background: wait here until it is back.
	void WaitForVsync() { RIO_iOS_WaitWhileInactive(); }

	void *GetProcAddress( RString ) { return NULL; }
	RString TryVideoMode( const VideoModeParams &p, bool &bNewDeviceOut );
	void GetDisplaySpecs( DisplaySpecs &out ) const;
	void SwapBuffers() { }
	const ActualVideoModeParams GetActualVideoModeParams() const { return m_CurrentParams; }
};

#ifdef ARCH_LOW_LEVEL_WINDOW
#error "More than one LowLevelWindow selected!"
#endif
#define ARCH_LOW_LEVEL_WINDOW LowLevelWindow_iOS

#endif
