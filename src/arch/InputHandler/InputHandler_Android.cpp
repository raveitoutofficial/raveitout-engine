#include "global.h"
#include "InputHandler_Android.h"
#include "RageTimer.h"
#include "RageThreads.h"
#include "archutils/Unix/AndroidBridge.h"
#include "ScreenManager.h"
#include "Screen.h"
#include "GameState.h"

#include <vector>

REGISTER_INPUT_HANDLER_CLASS2( Android, Android );

namespace
{
	struct PanelEvent
	{
		int iPanel;		// 0-4 = P1 DownLeft, UpLeft, Center, UpRight, DownRight; 5-9 = P2; 10+ = RIO_Android_Key*
		bool bDown;
		double fTimestamp;	// seconds on CLOCK_MONOTONIC (the engine clock)
		bool bMenuOnly;		// from a swipe/tap on the game picture: dropped in gameplay
	};

	RageMutex *g_pLock = NULL;
	std::vector<PanelEvent> g_Pending;

	const DeviceButton g_PanelKeys[RIO_Android_NumKeys] = {
		KEY_Cz, KEY_Cq, KEY_Cs, KEY_Ce, KEY_Cc,
		KEY_KP_C1, KEY_KP_C7, KEY_KP_C5, KEY_KP_C9, KEY_KP_C3,
		// Default keys (InputMapper): Esc = P1 Back, - = P2 Back, Scroll Lock = Operator
		KEY_ESC, KEY_HYPHEN, KEY_SCRLLOCK,
	};
}


extern "C" void RIO_Android_PanelEvent( int iPanel, int bDown, double fTimestamp )
{
	if( g_pLock == NULL || iPanel < 0 || iPanel >= 10 )
		return;
	PanelEvent ev = { iPanel, bDown != 0, fTimestamp, false };
	LockMut( *g_pLock );
	g_Pending.push_back( ev );
}

extern "C" void RIO_Android_KeyEvent( int iKey, int bDown, double fTimestamp )
{
	if( g_pLock == NULL || iKey < 10 || iKey >= RIO_Android_NumKeys )
		return;
	PanelEvent ev = { iKey, bDown != 0, fTimestamp, false };
	LockMut( *g_pLock );
	g_Pending.push_back( ev );
}

extern "C" void RIO_Android_MenuEvent( int iPanel, int bDown, double fTimestamp )
{
	if( g_pLock == NULL || iPanel < 0 || iPanel >= 10 )
		return;
	PanelEvent ev = { iPanel, bDown != 0, fTimestamp, true };
	LockMut( *g_pLock );
	g_Pending.push_back( ev );
}

InputHandler_Android::InputHandler_Android()
{
	g_pLock = new RageMutex( "InputHandler_Android" );
}

InputHandler_Android::~InputHandler_Android()
{
	RageMutex *pLock = g_pLock;
	g_pLock = NULL;
	delete pLock;
}

void InputHandler_Android::Update()
{
	std::vector<PanelEvent> events;
	{
		LockMut( *g_pLock );
		events.swap( g_Pending );
	}
	// Menu gestures press a JOINED player's buttons: with only Player 2 in, a
	// swipe or tap must not press Player 1's Center and join Player 1 by
	// accident.
	// Direction: on the song wheel the jackets follow the finger (drag right =
	// previous, like scrolling a carousel). On other menus (game mode, options)
	// the highlight follows the finger instead (drag right = move right).
	// The release always uses the same panel as its press.
	static int s_iMenuPanel[5] = { 0, 1, 2, 3, 4 };
	Screen *pTop = SCREENMAN ? SCREENMAN->GetTopScreen() : NULL;
	const bool bGameplay = pTop != NULL && pTop->GetScreenType() == gameplay;
	const bool bWheel = pTop != NULL && pTop->GetName().find( "SelectMusic" ) != RString::npos;
	for( size_t i = 0; i < events.size(); ++i )
	{
		PanelEvent ev = events[i];
		if( ev.bMenuOnly && bGameplay && ev.bDown )
			continue;	// gestures never step on notes (releases still pass, so nothing sticks)
		if( ev.bMenuOnly && ev.iPanel < 5 )
		{
			if( ev.bDown )
			{
				int p = ev.iPanel;
				if( !bWheel && (p == 0 || p == 4) )
					p = 4 - p;	// highlight follows the finger
				const bool bP2Only = GAMESTATE != NULL &&
					!GAMESTATE->m_bSideIsJoined[PLAYER_1] && GAMESTATE->m_bSideIsJoined[PLAYER_2];
				s_iMenuPanel[ev.iPanel] = p + (bP2Only ? 5 : 0);
			}
			ev.iPanel = s_iMenuPanel[ev.iPanel];
		}
		const int64_t us = int64_t( ev.fTimestamp * 1000000.0 );
		RageTimer when( int(us / 1000000), int(us % 1000000) );
		ButtonPressed( DeviceInput(DEVICE_KEYBOARD, g_PanelKeys[ev.iPanel], ev.bDown ? 1.0f : 0.0f, when) );
	}
	InputHandler::UpdateTimer();
}

void InputHandler_Android::GetDevicesAndDescriptions( vector<InputDeviceInfo> &vDevicesOut )
{
	vDevicesOut.push_back( InputDeviceInfo(DEVICE_KEYBOARD, "Touch panels and keyboard") );
}

/* Ported from InputHandler_iOS.mm.
 * (c) 2026 Rave It Out contributors. Unlicense (public domain).
 */
