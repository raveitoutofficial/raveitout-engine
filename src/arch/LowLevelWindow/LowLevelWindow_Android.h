#ifndef LOW_LEVEL_WINDOW_ANDROID_H
#define LOW_LEVEL_WINDOW_ANDROID_H

#include "LowLevelWindow.h"
#include "RageDisplay.h"

#include <EGL/egl.h>

/* Android window (android-port branch): EGL + OpenGL ES 3.2 on the
 * NativeActivity window the shell hands over (AndroidBridge.h). The game
 * always runs full screen at the window's size, like on the iPad.
 *
 * The EGL context lives as long as the game; the window surface is rebuilt
 * whenever Android replaces the window (app sent to the background and back),
 * so textures survive. Size is re-read every frame: after a rotation the
 * surface changes size a frame or two after Android's "resized" message. */
class LowLevelWindow_Android : public LowLevelWindow
{
public:
	LowLevelWindow_Android();
	~LowLevelWindow_Android();

	void *GetProcAddress( RString s );
	RString TryVideoMode( const VideoModeParams &p, bool &bNewDeviceOut );
	void GetDisplaySpecs( DisplaySpecs &out ) const;
	void SwapBuffers();
	void Update();
	const ActualVideoModeParams GetActualVideoModeParams() const { return m_CurrentParams; }

	// The renderer checks this each frame and resizes its viewport/projection.
	bool GetSurfaceSize( int &w, int &h ) const { w = m_iWidth; h = m_iHeight; return w > 0 && h > 0; }

	// The game's picture inside a w x h window: the largest 16:9 rectangle
	// (narrower shapes are used as they are), centred. GL coordinates (y up).
	static void GameRect( int w, int h, int &x, int &y, int &gw, int &gh );

private:
	bool MakeSurface();
	void DestroySurface();
	void ReadSize();

	EGLDisplay m_Display;
	EGLConfig m_Config;
	EGLContext m_Context;
	EGLSurface m_Surface;
	int m_iWindowGeneration;
	int m_iWidth, m_iHeight;
	ActualVideoModeParams m_CurrentParams;
};

#ifdef ARCH_LOW_LEVEL_WINDOW
#error "More than one LowLevelWindow selected!"
#endif
#define ARCH_LOW_LEVEL_WINDOW LowLevelWindow_Android

#endif

/*
 * (c) 2026 Rave It Out contributors. Unlicense (public domain).
 */
