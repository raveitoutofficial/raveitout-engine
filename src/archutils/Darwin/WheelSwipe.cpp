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
 * the editor, other menus) a swipe does nothing. */
void MacOSX_ApplyWheelSwipes()
{
	const int iSteps = g_iWheelSwipeSteps.exchange( 0 );
	if( iSteps == 0 || !g_bTouchpadWheelSwipe.Get() || SCREENMAN == NULL || INPUTMAPPER == NULL || INPUTFILTER == NULL )
		return;
	Screen *pTop = SCREENMAN->GetTopScreen();
	if( pTop == NULL || pTop->GetName().find("SelectMusic") == RString::npos )
		return;
	const PlayerNumber pn = (GAMESTATE != NULL && !GAMESTATE->m_bSideIsJoined[PLAYER_1] &&
		GAMESTATE->m_bSideIsJoined[PLAYER_2]) ? PLAYER_2 : PLAYER_1;
	vector<GameInput> vGI;
	INPUTMAPPER->MenuToGame( iSteps > 0 ? GAME_BUTTON_RIGHT : GAME_BUTTON_LEFT, pn, vGI );
	DeviceInput di;
	bool bFound = false;
	for( size_t i = 0; i < vGI.size() && !bFound; ++i )
		for( int slot = 0; slot < NUM_GAME_TO_DEVICE_SLOTS && !bFound; ++slot )
			bFound = INPUTMAPPER->GameToDevice( vGI[i], slot, di );
	if( !bFound )
		return;
	const RageTimer now;
	for( int i = 0; i < abs(iSteps); ++i )
	{
		INPUTFILTER->ButtonPressed( DeviceInput(di.device, di.button, 1, now) );
		INPUTFILTER->ButtonPressed( DeviceInput(di.device, di.button, 0, now) );
	}
}

/*
 * (c) 2026 Rave It Out contributors. Unlicense (public domain).
 */
