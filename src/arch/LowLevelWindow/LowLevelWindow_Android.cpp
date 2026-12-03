#include "global.h"
#include "LowLevelWindow_Android.h"
#include "DisplaySpec.h"
#include "RageLog.h"
#include "archutils/Unix/AndroidBridge.h"

#include <android/native_window.h>
#include <GLES3/gl3.h>

LowLevelWindow_Android::LowLevelWindow_Android():
	m_Display(EGL_NO_DISPLAY), m_Config(nullptr), m_Context(EGL_NO_CONTEXT), m_Surface(EGL_NO_SURFACE),
	m_iWindowGeneration(0), m_iWidth(0), m_iHeight(0)
{
}

LowLevelWindow_Android::~LowLevelWindow_Android()
{
	DestroySurface();
	if( m_Context != EGL_NO_CONTEXT )
		eglDestroyContext( m_Display, m_Context );
	if( m_Display != EGL_NO_DISPLAY )
		eglTerminate( m_Display );
}

void *LowLevelWindow_Android::GetProcAddress( RString s )
{
	return (void *) eglGetProcAddress( s.c_str() );
}

void LowLevelWindow_Android::ReadSize()
{
	if( m_Surface == EGL_NO_SURFACE )
		return;
	EGLint w = 0, h = 0;
	eglQuerySurface( m_Display, m_Surface, EGL_WIDTH, &w );
	eglQuerySurface( m_Display, m_Surface, EGL_HEIGHT, &h );
	if( w != m_iWidth || h != m_iHeight )
	{
		m_iWidth = w;
		m_iHeight = h;
		if( LOG )
			LOG->Info( "Android surface %dx%d", w, h );
	}
}

bool LowLevelWindow_Android::MakeSurface()
{
	ANativeWindow *pWindow = RIO_Android_AcquireWindow( &m_iWindowGeneration );
	if( pWindow == nullptr )
		return false;
	m_Surface = eglCreateWindowSurface( m_Display, m_Config, pWindow, nullptr );
	if( m_Surface == EGL_NO_SURFACE || !eglMakeCurrent(m_Display, m_Surface, m_Surface, m_Context) )
	{
		LOG->Warn( "EGL window surface failed: 0x%x", eglGetError() );
		return false;
	}
	eglSwapInterval( m_Display, 1 );
	ANativeWindow_setFrameRate( pWindow, float(RIO_Android_GetRefreshRate()),
		ANATIVEWINDOW_FRAME_RATE_COMPATIBILITY_FIXED_SOURCE );
	ReadSize();
	return true;
}

void LowLevelWindow_Android::DestroySurface()
{
	if( m_Surface == EGL_NO_SURFACE )
		return;
	eglMakeCurrent( m_Display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT );
	eglDestroySurface( m_Display, m_Surface );
	m_Surface = EGL_NO_SURFACE;
}

void LowLevelWindow_Android::GameRect( int w, int h, int &x, int &y, int &gw, int &gh )
{
	// Always exactly 16:9 (the theme is laid out once, at 16:9). Wider than
	// that (a phone in landscape): full height, centred, with strips at the
	// sides. Taller (portrait): full width at the top, just below the camera
	// cutout, and the rest of the screen below it is for the pads.
	const float kAspect = 16.0f / 9.0f;
	gw = w; gh = h;
	x = y = 0;
	if( w <= 0 || h <= 0 )
		return;
	if( float(w) / h > kAspect )
	{
		gw = int( h * kAspect + 0.5f );
		x = (w - gw) / 2;
	}
	else
	{
		gh = int( w / kAspect + 0.5f );
		y = std::min( std::max( RIO_Android_GetTopInset(), 0 ), h - gh );
	}
}

extern "C" void RIO_Android_GameRect( int w, int h, int *pX, int *pY, int *pW, int *pH )
{
	LowLevelWindow_Android::GameRect( w, h, *pX, *pY, *pW, *pH );
}

RString LowLevelWindow_Android::TryVideoMode( const VideoModeParams &p, bool &bNewDeviceOut )
{
	bNewDeviceOut = false;
	if( m_Context == EGL_NO_CONTEXT )
	{
		m_Display = eglGetDisplay( EGL_DEFAULT_DISPLAY );
		if( !eglInitialize(m_Display, nullptr, nullptr) )
			return "eglInitialize failed";
		const EGLint attribs[] = {
			EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT,
			EGL_SURFACE_TYPE, EGL_WINDOW_BIT,
			EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8,
			EGL_DEPTH_SIZE, 24, EGL_STENCIL_SIZE, 8, EGL_NONE };
		EGLint n = 0;
		if( !eglChooseConfig(m_Display, attribs, &m_Config, 1, &n) || n < 1 )
			return "No EGL config for OpenGL ES 3 with depth and stencil.";
		const EGLint ctx[] = { EGL_CONTEXT_MAJOR_VERSION, 3, EGL_CONTEXT_MINOR_VERSION, 2, EGL_NONE };
		m_Context = eglCreateContext( m_Display, m_Config, EGL_NO_CONTEXT, ctx );
		if( m_Context == EGL_NO_CONTEXT )
			return ssprintf( "eglCreateContext (ES 3.2) failed: 0x%x", eglGetError() );
		bNewDeviceOut = true;
	}
	if( m_Surface == EGL_NO_SURFACE && !MakeSurface() )
		return "Android: no window to draw into.";

	// Whatever resolution the preferences ask for, render at the window's
	// size, full screen.
	int gx, gy, gw, gh;
	GameRect( m_iWidth, m_iHeight, gx, gy, gw, gh );
	VideoModeParams params( p );
	params.windowed = false;
	params.width = gw;
	params.height = gh;
	params.rate = RIO_Android_GetRefreshRate();
	params.vsync = true;
	params.fDisplayAspectRatio = float(gw) / float(gh);
	m_CurrentParams = ActualVideoModeParams( params );
	LOG->Info( "Android video mode: %dx%d in a %dx%d window, %d Hz; GL %s on %s", gw, gh, m_iWidth, m_iHeight, params.rate,
		(const char *) glGetString(GL_VERSION), (const char *) glGetString(GL_RENDERER) );
	return RString();
}

void LowLevelWindow_Android::GetDisplaySpecs( DisplaySpecs &out ) const
{
	// Report the 16:9 game area, not the whole (tall) screen, so the Graphics
	// Options resolution and aspect rows only offer the shape the game uses.
	int x, y, w = m_iWidth, h = m_iHeight;
	GameRect( m_iWidth, m_iHeight, x, y, w, h );
	DisplayMode mode = { (unsigned) w, (unsigned) h, (double) RIO_Android_GetRefreshRate() };
	out.insert( DisplaySpec( "Android", "Built-in Display", mode ) );
}

void LowLevelWindow_Android::SwapBuffers()
{
	if( m_Surface != EGL_NO_SURFACE )
		eglSwapBuffers( m_Display, m_Surface );

	// Paused (home screen, screen off): wait here, then rebuild the surface if
	// Android gave us a new window meanwhile.
	RIO_Android_WaitWhileInactive();
	if( RIO_Android_WindowGeneration() != m_iWindowGeneration )
	{
		DestroySurface();
		MakeSurface();
	}
}

void LowLevelWindow_Android::Update()
{
	ReadSize();
}

/*
 * (c) 2026 Rave It Out contributors. Unlicense (public domain).
 */
