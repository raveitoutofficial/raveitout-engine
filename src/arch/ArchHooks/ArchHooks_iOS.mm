#include "global.h"
#include "ArchHooks_iOS.h"
#include "RageLog.h"
#include "RageUtil.h"
#include "RageFileManager.h"
#include "SpecialFiles.h"
#include "archutils/Darwin/iOSBridge.h"

#include <mach/mach_time.h>
#include <sys/sysctl.h>
#include <CoreFoundation/CoreFoundation.h>

void ArchHooks_iOS::Init()
{
}

void ArchHooks_iOS::DumpDebugInfo()
{
	char model[64] = "";
	size_t size = sizeof(model);
	sysctlbyname( "hw.machine", model, &size, NULL, 0 );
	int w = 0, h = 0;
	RIO_iOS_GetRenderSize( &w, &h );
	LOG->Info( "Device: %s, render size %dx%d, %d Hz", model, w, h, RIO_iOS_GetRefreshRate() );
}

bool ArchHooks_iOS::GoToURL( RString sUrl )
{
	return RIO_iOS_OpenURL( sUrl ) != 0;
}

float ArchHooks_iOS::GetDisplayAspectRatio()
{
	int w = 0, h = 0;
	RIO_iOS_GetRenderSize( &w, &h );
	return h > 0 ? float(w) / float(h) : 4.0f / 3.0f;
}

RString ArchHooks::GetPreferredLanguage()
{
	RString ret = "en";
	CFArrayRef languages = CFLocaleCopyPreferredLanguages();
	if( languages == NULL )
		return ret;
	if( CFArrayGetCount(languages) > 0 )
	{
		CFStringRef lang = (CFStringRef) CFArrayGetValueAtIndex( languages, 0 );
		char buf[16];
		if( lang && CFStringGetCString(lang, buf, sizeof(buf), kCFStringEncodingUTF8) )
			ret = RString( buf, 2 );
	}
	CFRelease( languages );
	return ret;
}

int64_t ArchHooks::GetMicrosecondsSinceStart( bool bAccurate )
{
	static double factor = 0.0;
	if( unlikely(factor == 0.0) )
	{
		mach_timebase_info_data_t timeBase;
		mach_timebase_info( &timeBase );
		factor = timeBase.numer / ( 1000.0 * timeBase.denom );
	}
	return int64_t( mach_absolute_time() * factor );
}

/* Game data (Themes, NoteSkins, Data, a few songs) is read-only inside the app.
 * Everything the game writes goes to Documents, which the Files app shows, so
 * songs can be added there too. */
void ArchHooks::MountInitialFilesystems( const RString & )
{
	FILEMAN->Mount( "dir", RIO_iOS_GetDataDir(), "/" );
}

void ArchHooks::MountUserFilesystems( const RString & )
{
	const RString docs = RIO_iOS_GetDocumentsDir();
	FILEMAN->Mount( "dir", docs + "/Save", "/Save" );
	FILEMAN->Mount( "dir", docs + "/Songs", "/Songs" );
	FILEMAN->Mount( "dir", docs + "/Courses", "/Courses" );
	FILEMAN->Mount( "dir", docs + "/Logs", "/Logs" );
	FILEMAN->Mount( "dir", docs + "/Cache", "/Cache" );
	FILEMAN->Mount( "dir", docs + "/Screenshots", "/Screenshots" );
	FILEMAN->Mount( "dir", docs + "/Packages", "/" + SpecialFiles::USER_PACKAGES_DIR );
}

extern "C" void RIO_iOS_Log( const char *szLine )
{
	if( LOG != NULL )
		LOG->Info( "iOS: %s", szLine );
}

/*
 * (c) 2026 Rave It Out contributors. Unlicense (public domain).
 */
