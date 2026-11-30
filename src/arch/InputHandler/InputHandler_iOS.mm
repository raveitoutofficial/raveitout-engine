#include "global.h"
#include "InputHandler_iOS.h"
#include "RageTimer.h"
#include "RageThreads.h"
#include "archutils/Darwin/iOSBridge.h"

#include <vector>

REGISTER_INPUT_HANDLER_CLASS2( iOS, iOS );

namespace
{
	struct PanelEvent
	{
		int iPanel;		// 0-4 = P1 DownLeft, UpLeft, Center, UpRight, DownRight; 5-9 = P2
		bool bDown;
		double fTimestamp;	// seconds, same clock as mach_absolute_time (UITouch.timestamp)
	};

	RageMutex *g_pLock = NULL;
	std::vector<PanelEvent> g_Pending;

	const DeviceButton g_PanelKeys[10] = {
		KEY_Cz, KEY_Cq, KEY_Cs, KEY_Ce, KEY_Cc,
		KEY_KP_C1, KEY_KP_C7, KEY_KP_C5, KEY_KP_C9, KEY_KP_C3,
	};
}

extern "C" void RIO_iOS_PanelEvent( int iPanel, int bDown, double fTimestamp )
{
	if( g_pLock == NULL || iPanel < 0 || iPanel >= 10 )
		return;
	PanelEvent ev = { iPanel, bDown != 0, fTimestamp };
	LockMut( *g_pLock );
	g_Pending.push_back( ev );
}

InputHandler_iOS::InputHandler_iOS()
{
	g_pLock = new RageMutex( "InputHandler_iOS" );
}

InputHandler_iOS::~InputHandler_iOS()
{
	RageMutex *pLock = g_pLock;
	g_pLock = NULL;
	delete pLock;
}

void InputHandler_iOS::Update()
{
	std::vector<PanelEvent> events;
	{
		LockMut( *g_pLock );
		events.swap( g_Pending );
	}
	for( size_t i = 0; i < events.size(); ++i )
	{
		const PanelEvent &ev = events[i];
		const int64_t us = int64_t( ev.fTimestamp * 1000000.0 );
		RageTimer when( int(us / 1000000), int(us % 1000000) );
		ButtonPressed( DeviceInput(DEVICE_KEYBOARD, g_PanelKeys[ev.iPanel], ev.bDown ? 1.0f : 0.0f, when) );
	}
	InputHandler::UpdateTimer();
}

void InputHandler_iOS::GetDevicesAndDescriptions( vector<InputDeviceInfo> &vDevicesOut )
{
	vDevicesOut.push_back( InputDeviceInfo(DEVICE_KEYBOARD, "Touch panels") );
}

/*
 * (c) 2026 Rave It Out contributors. Unlicense (public domain).
 */
