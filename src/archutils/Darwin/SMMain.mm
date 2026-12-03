#include "global.h"
#include "RageUtil.h"
#include "RageThreads.h"
#include "RageLog.h"
#include "CommandLineActions.h"

#import <Cocoa/Cocoa.h>
#include "ProductInfo.h"
#include "arch/ArchHooks/ArchHooks.h"
#include "StepMania.h"
#include "PrefsManager.h"
#include "InputFilter.h"
#include "RageTimer.h"
#include "archutils/Darwin/WheelSwipe.h"

@interface NSApplication (PrivateShutUpWarning)
- (void) setAppleMenu:(NSMenu *)menu;
@end

/* Replacement NSApplication class.
 * Replaces sendEvent so that key down events are only sent to the
 * menu bar. We handle all other input by reading HID events from the
 * keyboard directly. */
@interface SMApplication : NSApplication
- (void) fullscreen:(id)sender;
- (void) scrollWheelToInput:(NSEvent *)event;
@end

@implementation SMApplication
- (void)fullscreen:(id)sender
{
	/* Use the game's own windowed/fullscreen toggle (flips the Windowed
	 * preference and re-applies graphics options on the game thread), so the
	 * shortcut, the options menu and Preferences.ini all agree. Fullscreen is a
	 * borderless screen-sized window (LowLevelWindow_MacOSX), not macOS's
	 * native full screen Space. */
	ArchHooks::SetToggleWindowed();
}

- (BOOL)validateMenuItem:(NSMenuItem *)item
{
	if( [item action] == @selector(fullscreen:) )
	{
		bool bWindowed = PREFSMAN == NULL || PREFSMAN->m_bWindowed;
		[item setTitle:bWindowed ? NSLocalizedString( @"Enter Full Screen", @"Menu item" )
					 : NSLocalizedString( @"Exit Full Screen", @"Menu item" )];
		return YES;
	}
	return [super validateMenuItem:item];
}

- (void)sendEvent:(NSEvent *)event
{
	if( [event type] == NSEventTypeKeyDown )
	{
		/* Option-Enter is a second shortcut for the full screen item (the menu
		 * item itself shows ctrl-cmd-F; an NSMenuItem holds only one). Ignore key
		 * repeat so holding the keys doesn't flip back and forth. */
		NSEventModifierFlags mods = [event modifierFlags] & NSEventModifierFlagDeviceIndependentFlagsMask;
		NSString *chars = [event charactersIgnoringModifiers];
		bool bReturn = [chars length] == 1 &&
			( [chars characterAtIndex:0] == '\r' || [chars characterAtIndex:0] == 3 /* keypad enter */ );
		if( bReturn && (mods & ~NSEventModifierFlagNumericPad) == NSEventModifierFlagOption )
		{
			if( ![event isARepeat] )
				[self fullscreen:nil];
			return;
		}
		if( [event isARepeat] && ( mods & NSEventModifierFlagCommand ) && ( mods & NSEventModifierFlagControl ) )
			return;
		[[self mainMenu] performKeyEquivalent:event];
	}
	else if( [event type] == NSEventTypeScrollWheel )
	{
		[self scrollWheelToInput:event];
		[super sendEvent:event];
	}
	else
		[super sendEvent:event];
}

/* Scroll wheel, touchpad and Magic Mouse scrolling -> MOUSE_WHEELUP/DOWN
 * presses (the step editor scrolls one line per press, like the arrow keys).
 * macOS makes two-finger touchpad scrolling itself, so the HID mouse reader
 * never sees it; Cocoa's scroll events cover every kind of device. Deltas
 * already follow the user's "natural scrolling" setting: positive = up
 * (earlier in the chart).
 * - A notched mouse wheel: one press per notch.
 * - Touchpad / Magic Mouse (precise deltas): one press per kTouchStep points
 *   of finger travel. The coasting after the fingers lift (momentum) is
 *   ignored, so the chart stops where you stop. */
static const CGFloat kTouchStep = 30;
static CGFloat g_fScrollAccum = 0;

/* Touchpad / Magic Mouse sideways swipes move the song wheel (song select
 * only; see InputHandler_MacOSX_HID::Update): one song per kSwipeStep points,
 * and the jackets follow the fingers like the iPad (fingers right = previous
 * song). Unlike the editor scroll, macOS's momentum coasting counts, so a
 * flick glides through several songs. Each gesture locks to the direction it
 * starts in, so a sideways swipe never also scrolls up/down. */
static const CGFloat kSwipeStep = 45;
static const CGFloat kAxisDecide = 4;
static CGFloat g_fSwipeAccum = 0;
static int g_iScrollAxis = 0;	// 0 = undecided, 1 = sideways, 2 = up/down
static CGFloat g_fAxisX = 0, g_fAxisY = 0;

- (void)scrollWheelToInput:(NSEvent *)event
{
	if( INPUTFILTER == NULL )
		return;
	const bool bMomentum = [event momentumPhase] != NSEventPhaseNone;
	if( [event phase] == NSEventPhaseBegan || [event phase] == NSEventPhaseMayBegin )
	{
		g_fScrollAccum = 0;
		g_fSwipeAccum = 0;
		g_iScrollAxis = 0;
		g_fAxisX = g_fAxisY = 0;
	}

	if( [event hasPreciseScrollingDeltas] )
	{
		if( g_iScrollAxis == 0 && !bMomentum )
		{
			g_fAxisX += [event scrollingDeltaX];
			g_fAxisY += [event scrollingDeltaY];
			if( hypot(g_fAxisX, g_fAxisY) >= kAxisDecide )
				g_iScrollAxis = fabs(g_fAxisX) > fabs(g_fAxisY) ? 1 : 2;
		}
		if( g_iScrollAxis == 1 )
		{
			g_fSwipeAccum += [event scrollingDeltaX];
			const int iSongs = (int) (g_fSwipeAccum / kSwipeStep);
			g_fSwipeAccum -= iSongs * kSwipeStep;
			if( iSongs != 0 )
				MacOSX_AddWheelSwipeSteps( -iSongs );
			return;
		}
		if( g_iScrollAxis != 2 || bMomentum )
			return;
	}
	else if( bMomentum )
		return;
	else if( [event scrollingDeltaX] != 0 && [event scrollingDeltaY] == 0 )
	{
		// A mouse's tilt wheel (or shift + wheel): one song per notch.
		MacOSX_AddWheelSwipeSteps( [event scrollingDeltaX] > 0 ? -1 : +1 );
		return;
	}

	int iSteps = 0;
	if( [event hasPreciseScrollingDeltas] )
	{
		g_fScrollAccum += [event scrollingDeltaY];
		iSteps = (int) (g_fScrollAccum / kTouchStep);
		g_fScrollAccum -= iSteps * kTouchStep;
	}
	else if( [event scrollingDeltaY] != 0 )
	{
		iSteps = [event scrollingDeltaY] > 0 ? 1 : -1;
	}

	const DeviceButton db = iSteps > 0 ? MOUSE_WHEELUP : MOUSE_WHEELDOWN;
	const RageTimer now;
	for( int i = 0; i < abs(iSteps); ++i )
	{
		INPUTFILTER->ButtonPressed( DeviceInput(DEVICE_MOUSE, db, 1, now) );
		INPUTFILTER->ButtonPressed( DeviceInput(DEVICE_MOUSE, db, 0, now) );
	}
}
@end

// The main class of the application, the application's delegate.
@interface SMMain : NSObject
{
	int	m_iArgc;
	char	**m_pArgv;
	BOOL	m_bApplicationLaunched;
}
- (id) initWithArgc:(int)argc argv:(char **)argv;
- (void) startGame:(id)sender;
- (NSApplicationTerminateReply) applicationShouldTerminate:(NSApplication *)sender;
- (BOOL) application:(NSApplication *)app openFile:(NSString *)file;
- (void) application:(NSApplication *)app openFiles:(NSArray *)files;
- (void) setForInstall:(NSArray *)files;
@end

@implementation SMMain

- (id) initWithArgc:(int)argc argv:(char **)argv
{
	self = [super init];
	if( argc == 2 && !strncmp(argv[1], "-psn_", 5) )
		argc = 1;
	m_iArgc = argc;
	m_pArgv = new char*[argc];
	for( int i = 0; i < argc; ++i )
		m_pArgv[i] = argv[i];
	m_bApplicationLaunched = NO;
	return self;
}

- (void) startGame:(id)sender
{
	// Hand off to main application code.
	exit( sm_main(m_iArgc, m_pArgv) );
}

/* From here:
 * http://www.cocoadev.com/index.pl?HowToRegisterURLHandler */
- (void) getUrl:(NSAppleEventDescriptor *)event withReplyEvent:(NSAppleEventDescriptor *)replyEvent
{
	const char *url = [[[event paramDescriptorForKeyword:keyDirectObject] stringValue] UTF8String];

	LOG->Info("Parsing URL: %s", url);

	// I'm not sure this handles everything it needs to. - Colby
	CommandLineActions::CommandLineArgs args;
	args.argv.push_back(url);

	CommandLineActions::ToProcess.push_back(args);
}

// Called when the internal event loop has just started running.
- (void) applicationDidFinishLaunching:(NSNotification *)note
{
	m_bApplicationLaunched = YES;
	[NSThread detachNewThreadSelector:@selector(startGame:) toTarget:self withObject:nil];

	// Register ourselves as a URL handler.
	[
		[NSAppleEventManager sharedAppleEventManager] setEventHandler:self
		andSelector:@selector(getUrl:withReplyEvent:)
		forEventClass:kInternetEventClass
		andEventID:kAEGetURL
	];
}

- (BOOL) application:(NSApplication *)app openFile:(NSString *)file
{
	NSArray *files = [NSArray arrayWithObject:file];
	if( m_bApplicationLaunched )
		[NSTask launchedTaskWithLaunchPath:[NSString stringWithUTF8String:m_pArgv[0]] arguments:files];
	else
		[self setForInstall:files];
	return YES;
}

- (void) application:(NSApplication *)app openFiles:(NSArray *)files
{
	if( m_bApplicationLaunched )
		[NSTask launchedTaskWithLaunchPath:[NSString stringWithUTF8String:m_pArgv[0]] arguments:files];
	else
		[self setForInstall:files];
	[app replyToOpenOrPrint:NSApplicationDelegateReplySuccess];
}

- (void) setForInstall:(NSArray *)files
{
	char **temp = new char*[[files count] + m_iArgc];
	for( int i = 0; i < m_iArgc; ++i )
		temp[i] = m_pArgv[i];
	for( unsigned i = 0; i < [files count]; ++i, ++m_iArgc )
	{
		const char *p = [[files objectAtIndex:i] fileSystemRepresentation];
		temp[m_iArgc] = new char[strlen(p)+1];
		strcpy( temp[m_iArgc], p );
	}
	delete[] m_pArgv;
	m_pArgv = temp;
}

- (NSApplicationTerminateReply) applicationShouldTerminate:(NSApplication *)sender
{
	ArchHooks::SetUserQuit();
	return NSTerminateCancel;
}
@end

static void HandleNSException( NSException *exception )
{
	FAIL_M( ssprintf("%s raised: %s", [[exception name] UTF8String], [[exception reason] UTF8String]) );
}

static NSMenuItem *MenuItem( NSString *title, SEL action, NSString *code )
{
	// Autorelease these because they'll be retained by the NSMenu.
	return [[[NSMenuItem alloc] initWithTitle:title action:action keyEquivalent:code] autorelease];
}

static void SetupMenus( void )
{
	/* Stop AppKit from adding its own "Enter Full Screen" item (native full
	 * screen Space, also on ctrl-cmd-F); ours below uses the game's toggle. */
	[[NSUserDefaults standardUserDefaults] setBool:NO forKey:@"NSFullScreenMenuItemEverywhere"];

	// Get the localized strings from the file.
	NSString *sWindow =          NSLocalizedString( @"Window",                @"Menu title" );
	NSString *sHideOthers =      NSLocalizedString( @"Hide Others",           @"Menu item" );
	NSString *sAbout =           NSLocalizedString( @"About " PRODUCT_FAMILY, @"Menu item" );
	NSString *sHide =            NSLocalizedString( @"Hide " PRODUCT_FAMILY,  @"Menu item" );
	NSString *sShowAll =         NSLocalizedString( @"Show All",              @"Menu item" );
	NSString *sQuit =            NSLocalizedString( @"Quit " PRODUCT_FAMILY,  @"Menu item" );
	NSString *sMinimize =        NSLocalizedString( @"Minimize",              @"Menu item" );
	NSString *sEnterFullScreen = NSLocalizedString( @"Enter Full Screen",     @"Menu item" );

	NSMenu *mainMenu = [[[NSMenu alloc] initWithTitle:@""] autorelease];
	NSMenu *appMenu = [[[NSMenu alloc] initWithTitle:@PRODUCT_FAMILY] autorelease];
	NSMenu *windowMenu = [[[NSMenu alloc] initWithTitle:sWindow] autorelease];
	NSMenuItem *hideOthers = MenuItem( sHideOthers, @selector(hideOtherApplications:), @"h" );

	[hideOthers setKeyEquivalentModifierMask:NSEventModifierFlagOption | NSEventModifierFlagCommand ];

	[appMenu addItem:MenuItem( sAbout, @selector(orderFrontStandardAboutPanel:), @"" )];
	[appMenu addItem:[NSMenuItem separatorItem]];
	[appMenu addItem:MenuItem( sHide, @selector(hide:), @"h" )];
	[appMenu addItem:hideOthers];
	[appMenu addItem:MenuItem( sShowAll, @selector(unhideAllApplications:), @"" )];
	[appMenu addItem:[NSMenuItem separatorItem]];
	[appMenu addItem:MenuItem( sQuit, @selector(terminate:), @"q" )];

	[windowMenu addItem:MenuItem( sMinimize, @selector(performMiniaturize:), @"m" )];
	[windowMenu addItem:[NSMenuItem separatorItem]];

	// Add a Full Screen item: ctrl-cmd-F, the standard macOS shortcut
	// (opt-enter also works; see -[SMApplication sendEvent:]).
	NSMenuItem *item = MenuItem( sEnterFullScreen, @selector(fullscreen:), @"f" );

	[item setKeyEquivalentModifierMask:NSEventModifierFlagControl | NSEventModifierFlagCommand];
	[windowMenu addItem:item];

	[[mainMenu addItemWithTitle:[appMenu title] action:nil keyEquivalent:@""] setSubmenu:appMenu];
	[[mainMenu addItemWithTitle:[windowMenu title] action:nil keyEquivalent:@""] setSubmenu:windowMenu];

	[NSApp setMainMenu:mainMenu];
	[NSApp setAppleMenu:appMenu]; // This isn't the apple menu, but it doesn't work without this.
	[NSApp setWindowsMenu:windowMenu];
}

#undef main

int main( int argc, char **argv )
{
	RageThreadRegister guiThread( "GUI thread" );
	NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
	SMMain *sm;

	// Ensure the application object is initialised, this sets NSApp.
	[SMApplication sharedApplication];

	// Set up NSException handler.
	NSSetUncaughtExceptionHandler( HandleNSException );

	// Set up the menubar.
	SetupMenus();

	// Create SMMain and make it the app delegate.
	sm = [[SMMain alloc] initWithArgc:argc argv:argv];
	[NSApp setDelegate:static_cast<id<NSApplicationDelegate>>(sm)];

	[pool release];
	// Start the main event loop.
	[NSApp run];
	[sm release];
	return 0;
}

/*
 * (c) 2005-2009 Steve Checkoway
 * All rights reserved.
 * 
 * Permission is hereby granted, free of charge, to any person obtaining a
 * copy of this software and associated documentation files (the
 * "Software"), to deal in the Software without restriction, including
 * without limitation the rights to use, copy, modify, merge, publish,
 * distribute, and/or sell copies of the Software, and to permit persons to
 * whom the Software is furnished to do so, provided that the above
 * copyright notice(s) and this permission notice appear in all copies of
 * the Software and that both the above copyright notice(s) and this
 * permission notice appear in supporting documentation.
 * 
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS
 * OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
 * MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT OF
 * THIRD PARTY RIGHTS. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR HOLDERS
 * INCLUDED IN THIS NOTICE BE LIABLE FOR ANY CLAIM, OR ANY SPECIAL INDIRECT
 * OR CONSEQUENTIAL DAMAGES, OR ANY DAMAGES WHATSOEVER RESULTING FROM LOSS
 * OF USE, DATA OR PROFITS, WHETHER IN AN ACTION OF CONTRACT, NEGLIGENCE OR
 * OTHER TORTIOUS ACTION, ARISING OUT OF OR IN CONNECTION WITH THE USE OR
 * PERFORMANCE OF THIS SOFTWARE.
 */
