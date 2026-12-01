#include "global.h"
#include "InputHandler_iOS.h"
#include "RageTimer.h"
#include "RageThreads.h"
#include "archutils/Darwin/iOSBridge.h"
#include "ScreenManager.h"
#include "Screen.h"
#include "GameState.h"
#include "ScreenEdit.h"
#include "Style.h"

#include <vector>
#include <atomic>

REGISTER_INPUT_HANDLER_CLASS2( iOS, iOS );

namespace
{
	struct PanelEvent
	{
		int iPanel;		// 0-4 = P1 DownLeft, UpLeft, Center, UpRight, DownRight; 5-9 = P2; 10+ = RIO_iOS_Key*
		bool bDown;
		double fTimestamp;	// seconds, same clock as mach_absolute_time (UITouch.timestamp)
		bool bMenuOnly;		// from a swipe/tap on the game picture: dropped in gameplay
		int iRawKey;		// hardware keyboard: a DeviceButton (iPanel unused); -1 = none
	};

	RageMutex *g_pLock = NULL;
	std::vector<PanelEvent> g_Pending;

	const DeviceButton g_PanelKeys[RIO_iOS_NumKeys] = {
		KEY_Cz, KEY_Cq, KEY_Cs, KEY_Ce, KEY_Cc,
		KEY_KP_C1, KEY_KP_C7, KEY_KP_C5, KEY_KP_C9, KEY_KP_C3,
		// Default keys (InputMapper): Esc = P1 Back, - = P2 Back, Scroll Lock = Operator
		KEY_ESC, KEY_HYPHEN, KEY_SCRLLOCK,
	};
}

static std::atomic<int> g_iEditorMode( 0 );
extern "C" int RIO_iOS_EditorMode( void ) { return g_iEditorMode.load(); }

extern "C" void RIO_iOS_PanelEvent( int iPanel, int bDown, double fTimestamp )
{
	if( g_pLock == NULL || iPanel < 0 || iPanel >= 10 )
		return;
	PanelEvent ev = { iPanel, bDown != 0, fTimestamp, false, -1 };
	LockMut( *g_pLock );
	g_Pending.push_back( ev );
}

// USB HID keyboard usage -> engine key. DeviceButton_Invalid = not used.
static DeviceButton HIDToKey( int u )
{
	if( u >= 0x04 && u <= 0x1D ) return DeviceButton( KEY_Ca + (u - 0x04) );	// a-z
	if( u >= 0x1E && u <= 0x26 ) return DeviceButton( KEY_C1 + (u - 0x1E) );	// 1-9
	if( u >= 0x3A && u <= 0x45 ) return DeviceButton( KEY_F1 + (u - 0x3A) );	// F1-F12
	if( u >= 0x68 && u <= 0x6B ) return DeviceButton( KEY_F13 + (u - 0x68) );	// F13-F16
	if( u >= 0x59 && u <= 0x61 ) return DeviceButton( KEY_KP_C1 + (u - 0x59) );	// keypad 1-9
	switch( u )
	{
	case 0x27: return KEY_C0;
	case 0x28: return KEY_ENTER;
	case 0x29: return KEY_ESC;
	case 0x2A: return KEY_BACK;
	case 0x2B: return KEY_TAB;
	case 0x2C: return KEY_SPACE;
	case 0x2D: return KEY_HYPHEN;
	case 0x2E: return KEY_EQUAL;
	case 0x2F: return KEY_LBRACKET;
	case 0x30: return KEY_RBRACKET;
	case 0x31: return KEY_BACKSLASH;
	case 0x33: return KEY_SEMICOLON;
	case 0x34: return KEY_SQUOTE;
	case 0x35: return KEY_ACCENT;
	case 0x36: return KEY_COMMA;
	case 0x37: return KEY_PERIOD;
	case 0x38: return KEY_SLASH;
	case 0x39: return KEY_CAPSLOCK;
	case 0x46: return KEY_PRTSC;
	case 0x47: return KEY_SCRLLOCK;
	case 0x48: return KEY_PAUSE;
	case 0x49: return KEY_INSERT;
	case 0x4A: return KEY_HOME;
	case 0x4B: return KEY_PGUP;
	case 0x4C: return KEY_DEL;
	case 0x4D: return KEY_END;
	case 0x4E: return KEY_PGDN;
	case 0x4F: return KEY_RIGHT;
	case 0x50: return KEY_LEFT;
	case 0x51: return KEY_DOWN;
	case 0x52: return KEY_UP;
	case 0x53: return KEY_NUMLOCK;
	case 0x54: return KEY_KP_SLASH;
	case 0x55: return KEY_KP_ASTERISK;
	case 0x56: return KEY_KP_HYPHEN;
	case 0x57: return KEY_KP_PLUS;
	case 0x58: return KEY_KP_ENTER;
	case 0x62: return KEY_KP_C0;
	case 0x63: return KEY_KP_PERIOD;
	case 0x67: return KEY_KP_EQUAL;
	case 0xE0: return KEY_LCTRL;
	case 0xE1: return KEY_LSHIFT;
	case 0xE2: return KEY_LALT;
	case 0xE3: return KEY_LMETA;	// Command
	case 0xE4: return KEY_RCTRL;
	case 0xE5: return KEY_RSHIFT;
	case 0xE6: return KEY_RALT;
	case 0xE7: return KEY_RMETA;
	}
	return DeviceButton_Invalid;
}

extern "C" void RIO_iOS_RawKeyEvent( int iHIDUsage, int bDown, double fTimestamp )
{
	const DeviceButton key = HIDToKey( iHIDUsage );
	if( g_pLock == NULL || key == DeviceButton_Invalid )
		return;
	PanelEvent ev = { 0, bDown != 0, fTimestamp, false, int(key) };
	LockMut( *g_pLock );
	g_Pending.push_back( ev );
}

extern "C" void RIO_iOS_KeyEvent( int iKey, int bDown, double fTimestamp )
{
	if( g_pLock == NULL || iKey < 10 || iKey >= RIO_iOS_NumKeys )
		return;
	PanelEvent ev = { iKey, bDown != 0, fTimestamp, false, -1 };
	LockMut( *g_pLock );
	g_Pending.push_back( ev );
}

extern "C" void RIO_iOS_MenuEvent( int iPanel, int bDown, double fTimestamp )
{
	if( g_pLock == NULL || iPanel < 0 || iPanel >= 10 )
		return;
	PanelEvent ev = { iPanel, bDown != 0, fTimestamp, true, -1 };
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
	{
		// Tell the shell when the step editor is editing (its touch panel).
		int iMode = 0;
		ScreenEdit *pEdit = dynamic_cast<ScreenEdit *>( pTop );
		if( pEdit != NULL && pEdit->GetEditState() == STATE_EDITING )
		{
			const Style *pStyle = GAMESTATE ? GAMESTATE->GetCurrentStyle( PLAYER_1 ) : NULL;
			iMode = (pStyle != NULL && pStyle->m_iColsPerPlayer > 5) ? 2 : 1;
		}
		g_iEditorMode.store( iMode );
	}
	for( size_t i = 0; i < events.size(); ++i )
	{
		PanelEvent ev = events[i];
		if( ev.iRawKey >= 0 )
		{
			const int64_t us = int64_t( ev.fTimestamp * 1000000.0 );
			RageTimer when( int(us / 1000000), int(us % 1000000) );
			ButtonPressed( DeviceInput(DEVICE_KEYBOARD, DeviceButton(ev.iRawKey), ev.bDown ? 1.0f : 0.0f, when) );
			continue;
		}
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

void InputHandler_iOS::GetDevicesAndDescriptions( vector<InputDeviceInfo> &vDevicesOut )
{
	vDevicesOut.push_back( InputDeviceInfo(DEVICE_KEYBOARD, "Touch panels and keyboard") );
}

/*
 * (c) 2026 Rave It Out contributors. Unlicense (public domain).
 */
