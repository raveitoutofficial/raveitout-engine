#include "global.h"
#include "WheelSwipe.h"
#include "InputFilter.h"
#include "InputMapper.h"
#include "GameState.h"
#include "ScreenManager.h"
#include "Screen.h"
#include "RageTimer.h"
#include "Preference.h"
#include <atomic>
#include <cstdlib>

static std::atomic<int> g_iWheelSwipeSteps( 0 );

/* Operator menu > macOS Options > Touchpad Song Swipe. Only the Mac build has
 * this preference; the theme shows the page only when it exists. */
static Preference<bool> g_bTouchpadWheelSwipe( "TouchpadWheelSwipe", true );

void MacOSX_AddWheelSwipeSteps( int iSteps )
{
	g_iWheelSwipeSteps += iSteps;
}

/* Press the joined player's Left/Right menu button (DownLeft/DownRight in
 * pump) once per song, through the player's own mapping, so a swipe is exactly
 * like stepping on the pad. Only on the song select: anywhere else (gameplay,
 * the editor, other menus) a swipe does nothing.
 *
 * Each press is held for one frame and released on the next: the song select
 * only moves while it sees the button down (INPUTMAPPER->IsBeingPressed), so a
 * press and release in the same frame did nothing. A long swipe queues its
 * songs and plays them out one press every other frame. */
static int g_iPendingSongs = 0;
static bool g_bHeld = false;
static DeviceInput g_diHeld;

static bool FindMenuButton( int iDir, DeviceInput &diOut )
{
	const PlayerNumber pn = (GAMESTATE != NULL && !GAMESTATE->m_bSideIsJoined[PLAYER_1] &&
		GAMESTATE->m_bSideIsJoined[PLAYER_2]) ? PLAYER_2 : PLAYER_1;
	vector<GameInput> vGI;
	INPUTMAPPER->MenuToGame( iDir > 0 ? GAME_BUTTON_RIGHT : GAME_BUTTON_LEFT, pn, vGI );
	// Prefer the keyboard key, so it works with no pad plugged in; else any
	// mapped button (a pad's mapping works too, connected or not).
	for( int pass = 0; pass < 2; ++pass )
		for( size_t i = 0; i < vGI.size(); ++i )
			for( int slot = 0; slot < NUM_GAME_TO_DEVICE_SLOTS; ++slot )
				if( INPUTMAPPER->GameToDevice( vGI[i], slot, diOut ) &&
					( pass == 1 || diOut.device == DEVICE_KEYBOARD ) )
					return true;
	return false;
}

void MacOSX_ApplyWheelSwipes()
{
	g_iPendingSongs += g_iWheelSwipeSteps.exchange( 0 );
	if( SCREENMAN == NULL || INPUTMAPPER == NULL || INPUTFILTER == NULL )
		return;
	const RageTimer now;
	if( g_bHeld )
	{
		INPUTFILTER->ButtonPressed( DeviceInput(g_diHeld.device, g_diHeld.button, 0, now) );
		g_bHeld = false;
		return;
	}
	if( g_iPendingSongs == 0 )
		return;
	Screen *pTop = SCREENMAN->GetTopScreen();
	if( !g_bTouchpadWheelSwipe.Get() || pTop == NULL || pTop->GetName().find("SelectMusic") == RString::npos )
	{
		g_iPendingSongs = 0;
		return;
	}
	const int iDir = g_iPendingSongs > 0 ? +1 : -1;
	if( !FindMenuButton(iDir, g_diHeld) )
	{
		g_iPendingSongs = 0;
		return;
	}
	g_iPendingSongs -= iDir;
	INPUTFILTER->ButtonPressed( DeviceInput(g_diHeld.device, g_diHeld.button, 1, now) );
	g_bHeld = true;
}

/*
 * (c) 2026 Rave It Out contributors. Unlicense (public domain).
 */
