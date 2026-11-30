#include "global.h"
#include "LowLevelWindow_iOS.h"
#include "DisplaySpec.h"
#include "RageLog.h"
#include "archutils/Darwin/iOSBridge.h"

LowLevelWindow_iOS::LowLevelWindow_iOS( bool )
{
}

void *LowLevelWindow_iOS::GetMetalLayer() const
{
	return RIO_iOS_GetMetalLayer();
}

RString LowLevelWindow_iOS::TryVideoMode( const VideoModeParams &p, bool &bNewDeviceOut )
{
	// Whatever resolution the preferences ask for, the iPad renders at the
	// layer's drawable size, full screen.
	int w = 0, h = 0;
	RIO_iOS_GetRenderSize( &w, &h );
	if( w <= 0 || h <= 0 )
		return "iOS: the Metal layer has no size yet.";

	VideoModeParams params( p );
	params.windowed = false;
	params.width = w;
	params.height = h;
	params.rate = RIO_iOS_GetRefreshRate();
	params.vsync = true;
	params.fDisplayAspectRatio = float(w) / float(h);
	m_CurrentParams = ActualVideoModeParams( params );

	bNewDeviceOut = false;
	LOG->Info( "iOS video mode: %dx%d, %d Hz", w, h, params.rate );
	return RString();
}

void LowLevelWindow_iOS::GetDisplaySpecs( DisplaySpecs &out ) const
{
	int w = 0, h = 0;
	RIO_iOS_GetRenderSize( &w, &h );
	DisplayMode mode = { (unsigned) w, (unsigned) h, (double) RIO_iOS_GetRefreshRate() };
	out.insert( DisplaySpec( "iPad", "Built-in Display", mode ) );
}

/*
 * (c) 2026 Rave It Out contributors. Unlicense (public domain).
 */
