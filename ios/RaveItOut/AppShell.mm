// Rave It Out for iPad: app shell (ios-port branch, proof of concept 2026-11-30).
//
// UIKit owns the main thread. The engine (libStepMania.a) runs sm_main() on its
// own thread and draws with Metal into the CAMetalLayer of RIOGameView. Touches
// on the translucent pump panels go to the engine as panel
// presses (see InputHandler_iOS). The engine reaches this file through the plain
// C functions in archutils/Darwin/iOSBridge.h.

#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <Metal/Metal.h>
#import <GameController/GameController.h>
#include <algorithm>
#include <atomic>
#include <condition_variable>
#include <map>
#include <mutex>
#include <set>
#include <vector>
#include "iOSBridge.h"

@class GCKeyboard;
static void WatchKeyboard( GCKeyboard *kb );
static void ReleaseHeldKeys();

extern "C" int sm_main( int argc, char *argv[] );

// ---------------------------------------------------------------------------
// State shared with the engine thread
// ---------------------------------------------------------------------------
static CAMetalLayer *g_Layer = nil;
static std::atomic<int> g_RenderW( 0 ), g_RenderH( 0 ), g_RefreshRate( 60 );
static char g_DataDir[1024], g_DocsDir[1024];

extern "C" void *RIO_iOS_GetMetalLayer( void ) { return (__bridge void *) g_Layer; }
extern "C" void RIO_iOS_GetRenderSize( int *w, int *h ) { *w = g_RenderW; *h = g_RenderH; }
extern "C" int RIO_iOS_GetRefreshRate( void ) { return g_RefreshRate; }
extern "C" const char *RIO_iOS_GetDataDir( void ) { return g_DataDir; }
extern "C" const char *RIO_iOS_GetDocumentsDir( void ) { return g_DocsDir; }
// The engine waits here each frame while the app isn't active (no GPU work in
// the background).
static std::mutex g_ActiveLock;
static std::condition_variable g_ActiveCV;
static bool g_bActive = true;
static void SetAppActive( bool b )
{
	{
		std::lock_guard<std::mutex> l( g_ActiveLock );
		g_bActive = b;
	}
	g_ActiveCV.notify_all();
}
extern "C" int RIO_iOS_WaitWhileInactive( void )
{
	std::unique_lock<std::mutex> l( g_ActiveLock );
	if( g_bActive )
		return 0;
	g_ActiveCV.wait( l, [] { return g_bActive; } );
	return 1;
}

extern "C" int RIO_iOS_OpenURL( const char *szUrl )
{
	NSURL *url = [NSURL URLWithString:@(szUrl)];
	if( url == nil )
		return 0;
	dispatch_async( dispatch_get_main_queue(), ^{
		[[UIApplication sharedApplication] openURL:url options:@{} completionHandler:nil];
	} );
	return 1;
}

// ---------------------------------------------------------------------------
// Files: game data is read-only in the bundle; Documents holds what the game
// writes. First launch copies the seed preferences (theme, game type, Metal).
// ---------------------------------------------------------------------------
static void PrepareFolders()
{
	NSFileManager *fm = [NSFileManager defaultManager];
	NSString *data = [[[NSBundle mainBundle] resourcePath] stringByAppendingPathComponent:@"GameData"];
	NSString *docs = NSSearchPathForDirectoriesInDomains( NSDocumentDirectory, NSUserDomainMask, YES ).firstObject;
	strlcpy( g_DataDir, data.fileSystemRepresentation, sizeof(g_DataDir) );
	strlcpy( g_DocsDir, docs.fileSystemRepresentation, sizeof(g_DocsDir) );

	for( NSString *sub in @[@"Save", @"Songs", @"Courses", @"Logs", @"Cache", @"Screenshots", @"Packages"] )
		[fm createDirectoryAtPath:[docs stringByAppendingPathComponent:sub] withIntermediateDirectories:YES attributes:nil error:nil];

	NSString *prefs = [docs stringByAppendingPathComponent:@"Save/Preferences.ini"];
	NSString *seed = [data stringByAppendingPathComponent:@"SeedPreferences.ini"];
	if( ![fm fileExistsAtPath:prefs] && [fm fileExistsAtPath:seed] )
		[fm copyItemAtPath:seed toPath:prefs error:nil];
}

// ---------------------------------------------------------------------------
// Pump panels (translucent). Same behaviour as RIO Touch Lab: each finger is
// tracked; sliding onto another panel releases the old one. Panels 0-4 are
// Player 1 (DownLeft, UpLeft, Center, UpRight, DownRight), 5-9 Player 2.
// The button in the top-right corner cycles through the layouts; the choice is
// remembered. The 2P layouts also serve doubles (the same 10 panels).
// ---------------------------------------------------------------------------
enum RIOLayout { RIOLayout1PRow, RIOLayout1PPad, RIOLayout2PRow, RIOLayout2PPads, NUM_RIOLayout };
static NSString *const kLayoutKey = @"RIOPanelLayout";
static NSString *LayoutName( int l )
{
	switch( l )
	{
	case RIOLayout1PRow: return @"1P · Row";
	case RIOLayout1PPad: return @"1P · Pad";
	case RIOLayout2PRow: return @"2P / Doubles · Row";
	default: return @"2P / Doubles · Pads";
	}
}

@interface RIOPanelView : UIView
@property (nonatomic) CGFloat stripTop;	// the pads live below this y (under the 16:9 game)
@end

@implementation RIOPanelView
{
	NSMutableArray<CAShapeLayer *> *_panels;
	CGRect _rects[10];
	int _numPanels;
	int _layout;
	int _fingers[10];
	std::map<void *, unsigned> _touchPanels;	// UITouch -> bitmask of panels it presses
	UIButton *_switch;
	UIButton *_controls;	// Back P1 / Back P2 / Operator (keys the pads don't have)
	UILabel *_toast;
}

static UIColor *PanelColor( int i )
{
	switch( i % 5 )
	{
	case 0: case 4: return [UIColor colorWithRed:0.20 green:0.55 blue:1.00 alpha:1];
	case 1: case 3: return [UIColor colorWithRed:1.00 green:0.25 blue:0.35 alpha:1];
	default: return [UIColor colorWithRed:1.00 green:0.85 blue:0.20 alpha:1];
	}
}

- (instancetype)initWithFrame:(CGRect)frame
{
	if( (self = [super initWithFrame:frame]) )
	{
		self.multipleTouchEnabled = YES;
		self.backgroundColor = UIColor.clearColor;
		_panels = [NSMutableArray array];
		for( int i = 0; i < 10; ++i )
		{
			CAShapeLayer *l = [CAShapeLayer layer];
			l.lineWidth = 3;
			[self.layer addSublayer:l];
			[_panels addObject:l];
			_fingers[i] = 0;
		}
		_layout = (int) [[NSUserDefaults standardUserDefaults] integerForKey:kLayoutKey];
		if( _layout < 0 || _layout >= NUM_RIOLayout )
			_layout = RIOLayout1PRow;

		_switch = [UIButton buttonWithType:UIButtonTypeSystem];
		[_switch setImage:[UIImage systemImageNamed:@"square.grid.3x3"] forState:UIControlStateNormal];
		_switch.tintColor = [UIColor colorWithWhite:1 alpha:0.75];
		_switch.backgroundColor = [UIColor colorWithWhite:0 alpha:0.35];
		_switch.layer.cornerRadius = 12;
		_switch.accessibilityLabel = @"Switch pad layout";
		[_switch addTarget:self action:@selector(nextLayout) forControlEvents:UIControlEventTouchUpInside];
		[self addSubview:_switch];

		// Cabinet buttons the pads don't have. A short press of the engine's
		// default key for each, like tapping it on a keyboard.
		_controls = [UIButton buttonWithType:UIButtonTypeSystem];
		[_controls setImage:[UIImage systemImageNamed:@"ellipsis"] forState:UIControlStateNormal];
		_controls.tintColor = _switch.tintColor;
		_controls.backgroundColor = _switch.backgroundColor;
		_controls.layer.cornerRadius = 12;
		_controls.accessibilityLabel = @"Back and operator";
		UIAction *(^key)(NSString *, NSString *, int) = ^UIAction *( NSString *title, NSString *icon, int iKey ) {
			return [UIAction actionWithTitle:title image:[UIImage systemImageNamed:icon] identifier:nil handler:^( UIAction *a ) {
				RIO_iOS_KeyEvent( iKey, 1, NSProcessInfo.processInfo.systemUptime );
				dispatch_after( dispatch_time(DISPATCH_TIME_NOW, (int64_t) (0.08 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
					RIO_iOS_KeyEvent( iKey, 0, NSProcessInfo.processInfo.systemUptime );
				} );
			}];
		};
		_controls.menu = [UIMenu menuWithTitle:@"" children:@[
			key( @"Back (Player 1)", @"arrow.uturn.backward", RIO_iOS_KeyBackP1 ),
			key( @"Back (Player 2)", @"arrow.uturn.backward", RIO_iOS_KeyBackP2 ),
			key( @"Operator Menu", @"wrench.and.screwdriver", RIO_iOS_KeyOperator ),
		]];
		_controls.showsMenuAsPrimaryAction = YES;
		[self addSubview:_controls];

		_toast = [[UILabel alloc] init];
		_toast.textColor = UIColor.whiteColor;
		_toast.font = [UIFont systemFontOfSize:22 weight:UIFontWeightSemibold];
		_toast.textAlignment = NSTextAlignmentCenter;
		_toast.backgroundColor = [UIColor colorWithWhite:0 alpha:0.6];
		_toast.layer.cornerRadius = 12;
		_toast.layer.masksToBounds = YES;
		_toast.alpha = 0;
		[self addSubview:_toast];
	}
	return self;
}

- (void)nextLayout
{
	[self releaseAll];
	_layout = (_layout + 1) % NUM_RIOLayout;
	[[NSUserDefaults standardUserDefaults] setInteger:_layout forKey:kLayoutKey];
	[self setNeedsLayout];

	_toast.text = LayoutName( _layout );
	CGSize sz = [_toast sizeThatFits:CGSizeMake(1000, 100)];
	_toast.bounds = CGRectMake( 0, 0, sz.width + 40, sz.height + 20 );
	_toast.center = CGPointMake( self.bounds.size.width / 2, self.bounds.size.height * 0.3 );
	_toast.alpha = 1;
	[UIView animateWithDuration:0.4 delay:1.2 options:0 animations:^{ self->_toast.alpha = 0; } completion:nil];
}

// The panel rectangles for the current layout, in this view's coordinates.
- (void)computeRects
{
	CGRect b = self.bounds;
	CGFloat W = b.size.width, H = b.size.height, gap = 8;
	// The strip under the game; if there is hardly any (a 16:9 screen), the
	// pads cover the bottom of the game instead.
	CGFloat strip = H - self.stripTop;
	if( strip < H * 0.18 )
		strip = H * 0.26;
	// Keep the pads off the bottom edge: a finger sliding up from there is
	// the system's Home swipe, which steals the touch (stutters, missed steps,
	// even going Home). The pads end above the home-indicator zone.
	const CGFloat lift = MAX( 30.0, self.safeAreaInsets.bottom + 12 );
	const CGFloat Hb = H - lift + gap;	// where the pads' bottom gap ends
	strip -= lift - gap;
	// Portrait leaves a tall strip: keep row panels at most 1.6x as tall as
	// wide, sitting at the bottom where the hands are.
	auto row = [&]( int first, CGFloat x0, CGFloat x1 ) {
		CGFloat w = (x1 - x0 - gap * 4) / 5, h = MIN( strip, w * 1.6 + gap );
		for( int i = 0; i < 5; ++i )
			self->_rects[first + i] = CGRectMake( x0 + i * (w + gap), Hb - h, w, h - gap );
	};
	// Like the real pad (about 877 mm square): the corner arrows are tall
	// rectangles, 277 x 337 mm; the center is a smaller 277 mm square. The
	// corners run past the center's top and bottom; small plates fill the
	// gaps between the side arrows. Proportions from a full-size replica.
	auto pad = [&]( int first, CGFloat x0, CGFloat size ) {
		CGFloat y0 = Hb - gap - size;
		CGFloat u = (size - gap * 2) / 833;	// one column: 337 + 159 + 337 mm
		CGFloat cw = (size - gap * 2) / 3;	// column width (277 mm)
		CGFloat ch = 337 * u, cs = 277 * u;	// corner height, center size
		CGFloat xr = x0 + size - cw, yb = y0 + size - ch;
		self->_rects[first + 0] = CGRectMake( x0, yb, cw, ch );	// DownLeft
		self->_rects[first + 1] = CGRectMake( x0, y0, cw, ch );	// UpLeft
		self->_rects[first + 2] = CGRectMake( x0 + (size - cs) / 2, y0 + (size - cs) / 2, cs, cs );	// Center
		self->_rects[first + 3] = CGRectMake( xr, y0, cw, ch );	// UpRight
		self->_rects[first + 4] = CGRectMake( xr, yb, cw, ch );	// DownRight
	};
	switch( _layout )
	{
	case RIOLayout1PRow:
		_numPanels = 5; row( 0, gap, W - gap ); break;
	case RIOLayout1PPad: {
		_numPanels = 5; CGFloat g = MIN( strip - gap * 2, W - gap * 2 ); pad( 0, (W - g) / 2, g ); break; }
	case RIOLayout2PRow:
		_numPanels = 10; row( 0, gap, W / 2 - gap * 3 ); row( 5, W / 2 + gap * 3, W - gap ); break;
	default: {
		_numPanels = 10; CGFloat g = MIN( strip - gap * 2, W / 2 - gap * 3 ); pad( 0, W / 4 - g / 2, g ); pad( 5, W * 3 / 4 - g / 2, g ); break; }
	}
}

- (void)layoutSubviews
{
	[super layoutSubviews];
	static CGSize s_lastSize;
	if( !CGSizeEqualToSize(s_lastSize, self.bounds.size) )
	{
		s_lastSize = self.bounds.size;	// rotated: fingers no longer match
		[self releaseAll];
	}
	[self computeRects];
	CGRect b = self.bounds;
	_switch.frame = CGRectMake( b.size.width - 56 - 12, 12, 56, 56 );
	_controls.frame = CGRectOffset( _switch.frame, -(56 + 8), 0 );

	[CATransaction begin];
	[CATransaction setDisableActions:YES];
	for( int i = 0; i < 10; ++i )
	{
		CAShapeLayer *l = _panels[i];
		l.hidden = i >= _numPanels;
		if( l.hidden )
			continue;
		CGRect r = _rects[i];
		l.frame = r;
		CGFloat s = MIN( r.size.width, r.size.height ) * 0.55;
		UIBezierPath *p;
		if( i % 5 == 2 )
			p = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(-s/2, -s/2, s, s) cornerRadius:s * 0.18];
		else
		{
			p = [UIBezierPath bezierPath];	// arrow pointing up-left, then rotated
			[p moveToPoint:CGPointMake(-s/2, -s/2)];
			[p addLineToPoint:CGPointMake(s*0.25, -s/2)];
			[p addLineToPoint:CGPointMake(s*0.02, -s*0.27)];
			[p addLineToPoint:CGPointMake(s/2, s*0.21)];
			[p addLineToPoint:CGPointMake(s*0.21, s/2)];
			[p addLineToPoint:CGPointMake(-s*0.27, s*0.02)];
			[p addLineToPoint:CGPointMake(-s/2, s*0.25)];
			[p closePath];
			const CGFloat angle[5] = { -M_PI_2, 0, 0, M_PI_2, M_PI };	// DL, UL, C, UR, DR
			[p applyTransform:CGAffineTransformMakeRotation(angle[i % 5])];
		}
		[p applyTransform:CGAffineTransformMakeTranslation(r.size.width/2, r.size.height/2)];
		l.path = p.CGPath;
		l.cornerRadius = 16;
		l.borderWidth = 2;
		[self applyState:i];
	}
	[CATransaction commit];
}

- (void)applyState:(int)i
{
	BOOL on = _fingers[i] > 0;
	CAShapeLayer *l = _panels[i];
	UIColor *c = PanelColor( i );
	l.fillColor = [c colorWithAlphaComponent:on ? 0.95 : 0.22].CGColor;
	l.strokeColor = (on ? UIColor.whiteColor : [c colorWithAlphaComponent:0.5]).CGColor;
	l.backgroundColor = [UIColor colorWithWhite:1 alpha:on ? 0.18 : 0.03].CGColor;
	l.borderColor = [UIColor colorWithWhite:1 alpha:0.10].CGColor;
}

// Every panel a touch covers. A touch is a circle (its contact radius), so a
// finger on the line between two panels presses both, like a foot on a pad.
- (unsigned)panelsAt:(CGPoint)pt radius:(CGFloat)rad
{
	unsigned mask = 0;
	for( int i = 0; i < _numPanels; ++i )
	{
		CGRect r = _rects[i];
		CGFloat dx = pt.x - MAX( CGRectGetMinX(r), MIN(pt.x, CGRectGetMaxX(r)) );
		CGFloat dy = pt.y - MAX( CGRectGetMinY(r), MIN(pt.y, CGRectGetMaxY(r)) );
		if( dx * dx + dy * dy <= rad * rad )
			mask |= 1u << i;
	}
	return mask;
}

- (unsigned)panelsForTouch:(UITouch *)t
{
	CGFloat rad = MIN( MAX(t.majorRadius, 10.0), 40.0 );
	return [self panelsAt:[t locationInView:self] radius:rad];
}

// Only the panels and the two buttons take touches.
- (BOOL)pointInside:(CGPoint)pt withEvent:(UIEvent *)event
{
	return [self panelsAt:pt radius:10] != 0 || CGRectContainsPoint( _switch.frame, pt ) ||
		CGRectContainsPoint( _controls.frame, pt );
}

- (void)releaseAll
{
	double now = NSProcessInfo.processInfo.systemUptime;	// same clock as UITouch.timestamp
	for( int i = 0; i < 10; ++i )
		if( _fingers[i] > 0 )
		{
			_fingers[i] = 0;
			RIO_iOS_PanelEvent( i, 0, now );
			[self applyState:i];
		}
	_touchPanels.clear();
}

- (void)setTouch:(UITouch *)t panels:(unsigned)mask
{
	void *key = (__bridge void *) t;
	auto it = _touchPanels.find( key );
	unsigned old = it == _touchPanels.end() ? 0 : it->second;
	if( old == mask )
		return;
	[CATransaction begin];
	[CATransaction setDisableActions:YES];
	for( int i = 0; i < 10; ++i )	// releases first, then presses
		if( (old & ~mask) & (1u << i) && --_fingers[i] == 0 )
		{
			RIO_iOS_PanelEvent( i, 0, t.timestamp );
			[self applyState:i];
		}
	for( int i = 0; i < 10; ++i )
		if( (mask & ~old) & (1u << i) && _fingers[i]++ == 0 )
		{
			RIO_iOS_PanelEvent( i, 1, t.timestamp );
			[self applyState:i];
		}
	[CATransaction commit];
	if( mask )
		_touchPanels[key] = mask;
	else
		_touchPanels.erase( key );
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
	for( UITouch *t in touches )
		[self setTouch:t panels:[self panelsForTouch:t]];
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
	for( UITouch *t in touches )
		[self setTouch:t panels:[self panelsForTouch:t]];
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
	for( UITouch *t in touches )
		[self setTouch:t panels:0];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
	// The system took these touches (usually a multitasking gesture).
	char line[96];
	snprintf( line, sizeof(line), "%d touch(es) cancelled by the system", (int) touches.count );
	RIO_iOS_Log( line );
	[self touchesEnded:touches withEvent:event];
}
@end

// ---------------------------------------------------------------------------
// Game view: a CAMetalLayer the engine draws into.
// ---------------------------------------------------------------------------
@interface RIOGameView : UIView
@end

@implementation RIOGameView
+ (Class)layerClass { return [CAMetalLayer class]; }

- (void)layoutSubviews
{
	[super layoutSubviews];
	CAMetalLayer *layer = (CAMetalLayer *) self.layer;
	CGFloat scale = self.window.screen.nativeScale ?: UIScreen.mainScreen.nativeScale;
	// Always render the landscape 16:9 size (screen's long side wide), even
	// in portrait: the view is still 16:9 there, just smaller, so the layer
	// scales it down. The engine never sees a size change on rotation.
	// Width: the biggest 16:9 that fits the screen in landscape (iPad: the
	// full width; iPhone: limited by the height), or the portrait width.
	CGSize screen = (self.window.screen ?: UIScreen.mainScreen).bounds.size;
	CGFloat longSide = MAX( screen.width, screen.height ), shortSide = MIN( screen.width, screen.height );
	CGFloat w = MAX( MIN(longSide, round(shortSide * 16 / 9)), shortSide );
	CGSize px = CGSizeMake( round(w * scale), round(round(w * 9 / 16) * scale) );
	layer.contentsScale = scale;
	layer.drawableSize = px;
	g_RenderW = (int) px.width;
	g_RenderH = (int) px.height;
}
@end

@interface RIOGameViewController : UIViewController
@end

@implementation RIOGameViewController
{
	BOOL _started;
	int _panSteps;
	int _panAxis;		// 0 = not decided yet, 1 = sideways (wheel), 2 = up/down (song group)
	BOOL _groupSent;
}

// Menus: swipe across the game picture to move (finger left = DownRight =
// next, like a carousel), a fast flick keeps going a few more, tap = Center.
// The engine ignores these during gameplay.
static const CGFloat kSwipeStep = 70;	// points of finger travel per wheel step
// Swipe up = UpRight (next song group), swipe down = UpLeft (previous group),
// once per swipe. The theme turns on ChangeGroupsWithGameButtons, so these
// do the same as stepping on those panels.
static const CGFloat kGroupSwipe = 60;	// points of upward/downward travel
static const CGFloat kAxisDecide = 18;	// travel before the swipe's direction is decided

// Each menu step is a short "press": held ~40 ms, like a finger on a pad. The
// song wheel only moves if the button is still down when the game reads the
// press, so press+release at the same instant does nothing.
//
// Steps aren't a queue (that replayed every back-and-forth after letting go).
// g_iPending is a net count: + = next song, - = previous; opposite moves cancel
// out, and the wheel never lags more than a couple of songs behind the finger.
// When the finger lifts, only the flick in its last direction carries on,
// slowing down; touching the screen again stops it.
static int g_iPending = 0;
static int g_iCoast = -1;	// -1 = following the finger; 0+ = coasting step count
static bool g_bMenuBusy = false;

static void SendMenuPress( int iPanel )
{
	RIO_iOS_MenuEvent( iPanel, 1, NSProcessInfo.processInfo.systemUptime );	// UITouch.timestamp clock
	dispatch_after( dispatch_time(DISPATCH_TIME_NOW, (int64_t) (0.040 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
		RIO_iOS_MenuEvent( iPanel, 0, NSProcessInfo.processInfo.systemUptime );
	} );
}

static void MenuPump()
{
	if( g_iPending == 0 )
	{
		g_bMenuBusy = false;
		g_iCoast = -1;
		return;
	}
	g_bMenuBusy = true;
	SendMenuPress( g_iPending > 0 ? 4 : 0 );	// DownRight = next, DownLeft = previous
	g_iPending += g_iPending > 0 ? -1 : 1;
	// Following the finger: a step every 70 ms. Coasting: each step a bit later
	// than the last, so the wheel eases to a stop.
	double fDelay = 0.070;
	if( g_iCoast >= 0 )
		fDelay += 0.030 * g_iCoast++;
	dispatch_after( dispatch_time(DISPATCH_TIME_NOW, (int64_t) (fDelay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
		MenuPump();
	} );
}

static void MenuStep( int iDir )	// +1 next, -1 previous
{
	g_iPending = std::max( -2, std::min( 2, g_iPending + iDir ) );
	if( !g_bMenuBusy )
		MenuPump();
}

- (void)onPan:(UIPanGestureRecognizer *)g
{
	CGPoint t = [g translationInView:g.view];
	if( g.state == UIGestureRecognizerStateBegan )
	{
		_panSteps = 0;
		_panAxis = 0;
		_groupSent = NO;
		g_iPending = 0;	// a new touch stops any coasting
		g_iCoast = -1;
	}
	if( _panAxis == 0 && hypot( t.x, t.y ) >= kAxisDecide )
		_panAxis = fabs( t.y ) > fabs( t.x ) ? 2 : 1;
	if( _panAxis == 2 )
	{
		if( !_groupSent && fabs( t.y ) >= kGroupSwipe &&
		    (g.state == UIGestureRecognizerStateBegan || g.state == UIGestureRecognizerStateChanged) )
		{
			_groupSent = YES;
			SendMenuPress( t.y < 0 ? 3 : 1 );	// up = UpRight, down = UpLeft
		}
		return;
	}
	if( _panAxis == 0 && g.state != UIGestureRecognizerStateEnded && g.state != UIGestureRecognizerStateCancelled )
		return;
	if( g.state == UIGestureRecognizerStateBegan || g.state == UIGestureRecognizerStateChanged )
	{
		int steps = (int) (-t.x / kSwipeStep);
		for( ; _panSteps < steps; ++_panSteps ) MenuStep( +1 );
		for( ; _panSteps > steps; --_panSteps ) MenuStep( -1 );
	}
	else if( g.state == UIGestureRecognizerStateEnded || g.state == UIGestureRecognizerStateCancelled )
	{
		// Only the finger's last direction counts. A flick coasts a few songs
		// and slows down; a slow release just finishes the step in progress.
		CGFloat v = -[g velocityInView:g.view].x;	// + = toward next
		int iDir = v > 0 ? 1 : -1;
		int extra = g.state == UIGestureRecognizerStateEnded ? std::min( 6, (int) (fabs(v) / 1000) ) : 0;
		if( extra > 0 )
			g_iPending = iDir * extra;
		else if( g_iPending * iDir < 0 || fabs(v) < 150 )
			g_iPending = 0;	// don't replay a step against the last movement
		else
			g_iPending = iDir * std::min( 1, abs(g_iPending) );
		g_iCoast = 0;
		if( !g_bMenuBusy )
			MenuPump();
	}
}

- (void)onTap:(UITapGestureRecognizer *)g
{
	g_iPending = 0;	// a tap stops any coasting, then selects
	SendMenuPress( 2 );
}

- (void)loadView
{
	// Root: black. The game view is 16:9 at the top; the pads fill the strip below.
	UIView *view = [[UIView alloc] initWithFrame:UIScreen.mainScreen.bounds];
	view.backgroundColor = UIColor.blackColor;
	RIOGameView *game = [[RIOGameView alloc] initWithFrame:CGRectZero];
	game.tag = 41;
	game.backgroundColor = UIColor.blackColor;
	[view addSubview:game];
	CAMetalLayer *layer = (CAMetalLayer *) game.layer;
	layer.device = MTLCreateSystemDefaultDevice();
	layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
	layer.framebufferOnly = NO;	// RageDisplay_Metal blits its offscreen frame into it
	g_Layer = layer;
	self.view = view;

	[game addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(onPan:)]];
	[game addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(onTap:)]];

	NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
	// Pause rendering only when the app is really in the background (no GPU
	// work allowed there). "Resign active" also fires for brief interruptions
	// while the game stays on screen, e.g. a four/five-finger multitasking
	// gesture starting when several fingers are on the pads (doubles); pausing
	// on that froze the game for about half a second. It is only logged now.
	[nc addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:nil
		usingBlock:^(NSNotification *) { RIO_iOS_Log( "entered background" ); SetAppActive( false ); }];
	[nc addObserverForName:UIApplicationWillEnterForegroundNotification object:nil queue:nil
		usingBlock:^(NSNotification *) { SetAppActive( true ); RIO_iOS_Log( "back in foreground" ); }];
	[nc addObserverForName:UIApplicationWillResignActiveNotification object:nil queue:nil
		usingBlock:^(NSNotification *) { RIO_iOS_Log( "resign active (system gesture or alert?)" ); }];
	[nc addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:nil
		usingBlock:^(NSNotification *) { RIO_iOS_Log( "active again" ); }];

	RIOPanelView *panels = [[RIOPanelView alloc] initWithFrame:CGRectZero];
	panels.tag = 42;
	[view addSubview:panels];
}

- (void)viewDidLayoutSubviews
{
	[super viewDidLayoutSubviews];
	// Keep clear of the iPhone's camera cutout (top in portrait, a side in
	// landscape). The bottom inset (home bar) is ignored: pads may go there.
	UIEdgeInsets in = self.view.safeAreaInsets;
	in.bottom = 0;
	CGRect b = UIEdgeInsetsInsetRect( self.view.bounds, in );
	// The theme is 16:9: render exactly 16:9 at full width, pinned to the top
	// (iPad Pro 13": 2752x1548 pixels, leaving a 516-pixel strip for the pads).
	// Any window shape (landscape, portrait, a resized window): the biggest
	// 16:9 that fits, centered across, pinned to the top.
	CGFloat gameW = MIN( b.size.width, round(b.size.height * 16 / 9) );
	CGFloat gameH = round( gameW * 9 / 16 );
	[self.view viewWithTag:41].frame = CGRectMake( b.origin.x + round((b.size.width - gameW) / 2), b.origin.y, gameW, gameH );
	RIOPanelView *panels = (RIOPanelView *) [self.view viewWithTag:42];
	panels.stripTop = gameH;
	panels.frame = b;	// panels are placed per layout
	[panels setNeedsLayout];
}

- (void)viewDidAppear:(BOOL)animated
{
	[super viewDidAppear:animated];
	if( _started )
		return;
	_started = YES;
	g_RefreshRate = (int) self.view.window.screen.maximumFramesPerSecond;
	[self.view layoutIfNeeded];

	// ProMotion iPhones run a plain CAMetalLayer at 60 Hz unless the app asks
	// for more. An idle display link asking for the full rate tells iOS to
	// drive the screen at 120 Hz (with CADisableMinimumFrameDurationOnPhone).
	// It is paused while the app is in the background.
	static CADisplayLink *s_rateLink;
	s_rateLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(rateTick:)];
	float fMax = (float) g_RefreshRate;
	s_rateLink.preferredFrameRateRange = CAFrameRateRangeMake( fMax * 0.66f, fMax, fMax );
	[s_rateLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
	NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
	[nc addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:nil
		usingBlock:^(NSNotification *) { s_rateLink.paused = YES; }];
	[nc addObserverForName:UIApplicationWillEnterForegroundNotification object:nil queue:nil
		usingBlock:^(NSNotification *) { s_rateLink.paused = NO; }];

	if( GCKeyboard.coalescedKeyboard )
		WatchKeyboard( GCKeyboard.coalescedKeyboard );
	[nc addObserverForName:GCKeyboardDidConnectNotification object:nil queue:NSOperationQueue.mainQueue
		usingBlock:^(NSNotification *n) { RIO_iOS_Log( "keyboard connected" ); WatchKeyboard( (GCKeyboard *) n.object ); }];
	[nc addObserverForName:GCKeyboardDidDisconnectNotification object:nil queue:NSOperationQueue.mainQueue
		usingBlock:^(NSNotification *) { RIO_iOS_Log( "keyboard disconnected" ); ReleaseHeldKeys(); }];
	[nc addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:NSOperationQueue.mainQueue
		usingBlock:^(NSNotification *) { ReleaseHeldKeys(); }];

	NSThread *game = [[NSThread alloc] initWithBlock:^{
		static char arg0[] = "StepMania";
		char *argv[] = { arg0, NULL };
		int ret = sm_main( 1, argv );
		NSLog( @"sm_main returned %d", ret );
		exit( ret );
	}];
	game.name = @"Game";
	game.stackSize = 8 * 1024 * 1024;
	game.qualityOfService = NSQualityOfServiceUserInteractive;
	[game start];
}

- (void)rateTick:(CADisplayLink *)link {}	// only there to ask for the full refresh rate

// Hardware keyboards (Magic Keyboard, Bluetooth, USB). The GameController
// framework reports every key down and up, modifiers on their own included,
// which the editor needs (Shift/Ctrl/Alt held with other keys). The engine
// turns the HID usage into its own keys. Keys still held when the app goes
// to the background are released, so none stay stuck.
static std::set<int> g_HeldKeys;	// main thread only

static void WatchKeyboard( GCKeyboard *kb )
{
	kb.keyboardInput.keyChangedHandler = ^( GCKeyboardInput *input, GCControllerButtonInput *button, GCKeyCode code, BOOL pressed ) {
		const int usage = (int) code;
		if( pressed )
			g_HeldKeys.insert( usage );
		else
			g_HeldKeys.erase( usage );
		RIO_iOS_RawKeyEvent( usage, pressed ? 1 : 0, NSProcessInfo.processInfo.systemUptime );
	};
}

static void ReleaseHeldKeys()
{
	const double now = NSProcessInfo.processInfo.systemUptime;
	for( int usage : g_HeldKeys )
		RIO_iOS_RawKeyEvent( usage, 0, now );
	g_HeldKeys.clear();
}
- (BOOL)prefersStatusBarHidden { return YES; }
- (BOOL)prefersHomeIndicatorAutoHidden { return YES; }
- (UIRectEdge)preferredScreenEdgesDeferringSystemGestures { return UIRectEdgeAll; }
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return UIInterfaceOrientationMaskAll; }
@end

// ---------------------------------------------------------------------------
// App and scene
// ---------------------------------------------------------------------------
@interface RIOSceneDelegate : UIResponder <UIWindowSceneDelegate>
@property (strong, nonatomic) UIWindow *window;
@end

@implementation RIOSceneDelegate
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)options
{
	self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *) scene];
	self.window.rootViewController = [[RIOGameViewController alloc] init];
	[self.window makeKeyAndVisible];
}
@end

@interface RIOAppDelegate : UIResponder <UIApplicationDelegate>
@end

@implementation RIOAppDelegate
- (BOOL)application:(UIApplication *)app didFinishLaunchingWithOptions:(NSDictionary *)options
{
	PrepareFolders();
	return YES;
}

- (UISceneConfiguration *)application:(UIApplication *)app configurationForConnectingSceneSession:(UISceneSession *)session options:(UISceneConnectionOptions *)options
{
	UISceneConfiguration *config = [[UISceneConfiguration alloc] initWithName:@"Game" sessionRole:session.role];
	config.delegateClass = [RIOSceneDelegate class];
	return config;
}
@end

int main( int argc, char *argv[] )
{
	@autoreleasepool {
		return UIApplicationMain( argc, argv, nil, NSStringFromClass([RIOAppDelegate class]) );
	}
}

/*
 * (c) 2026 Rave It Out contributors. Unlicense (public domain).
 */
