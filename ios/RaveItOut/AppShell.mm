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
- (void)releaseAll;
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

// ---------------------------------------------------------------------------
// Touch editor panel. Shown in place of the pads while the step editor is
// editing (RIO_iOS_EditorMode). Every control presses the editor's own
// keyboard keys (USB HID usages, the same path as a hardware keyboard), so it
// does exactly what StepMania 5's editor does with a keyboard.
//   Portrait:  toolbar row, navigation row, tall note lanes.
//   Landscape: navigation 2x2 | note lanes | actions 2x3 (rest in More).
// Lanes: tap = note on/off (keys 1-5, doubles 1-0); hold a lane and step the
// cursor = hold note; two fingers on a lane = roll (Shift held).
enum
{
	HID_A = 0x04, HID_P = 0x13, HID_R = 0x15, HID_S = 0x16, HID_T = 0x17, HID_U = 0x18,
	HID_1 = 0x1E, HID_0 = 0x27, HID_ENTER = 0x28, HID_ESC = 0x29, HID_SPACE = 0x2C,
	HID_F1 = 0x3A, HID_F4 = 0x3D, HID_F5 = 0x3E, HID_F6 = 0x3F,
	HID_INSERT = 0x49, HID_HOME = 0x4A, HID_PGUP = 0x4B, HID_DELETE = 0x4C, HID_END = 0x4D, HID_PGDN = 0x4E,
	HID_RIGHT = 0x4F, HID_LEFT = 0x50, HID_DOWN = 0x51, HID_UP = 0x52,
	HID_LCTRL = 0xE0, HID_LSHIFT = 0xE1,
};

static void EditorKeys( NSArray<NSNumber *> *keys, BOOL bDown )
{
	const double now = NSProcessInfo.processInfo.systemUptime;
	if( bDown )
		for( NSNumber *k in keys ) RIO_iOS_RawKeyEvent( k.intValue, 1, now );
	else
		for( NSNumber *k in keys.reverseObjectEnumerator ) RIO_iOS_RawKeyEvent( k.intValue, 0, now );
}

// Press and release, like tapping the keys on a keyboard (modifiers first).
static void EditorTap( NSArray<NSNumber *> *keys )
{
	EditorKeys( keys, YES );
	dispatch_after( dispatch_time(DISPATCH_TIME_NOW, (int64_t) (0.06 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
		EditorKeys( keys, NO );
	} );
}

@interface RIOEditorButton : UIButton
@property (nonatomic, copy) NSArray<NSNumber *> *keys;	// held while the finger is down
@end
@implementation RIOEditorButton
@end

@interface RIOEditorView : UIView
@property (nonatomic) int lanes;	// 5 or 10
@property (nonatomic) BOOL portrait;
- (void)releaseAll;
@end

@implementation RIOEditorView
{
	NSMutableArray<RIOEditorButton *> *_toolbar, *_nav, *_actions;
	RIOEditorButton *_more;
	NSMutableArray<CAShapeLayer *> *_laneLayers;
	NSMutableArray<UILabel *> *_laneLabels;
	CGRect _laneRects[10];
	std::map<void *, int> _touchLane;	// UITouch -> lane
	int _laneCount[10];			// fingers on each lane
	BOOL _shiftHeld;
}

- (RIOEditorButton *)button:(NSString *)icon title:(NSString *)title keys:(NSArray<NSNumber *> *)keys
{
	RIOEditorButton *b = [RIOEditorButton buttonWithType:UIButtonTypeSystem];
	UIButtonConfiguration *c = [UIButtonConfiguration filledButtonConfiguration];
	c.image = [UIImage systemImageNamed:icon];
	c.imagePlacement = NSDirectionalRectEdgeTop;
	c.imagePadding = 4;
	c.preferredSymbolConfigurationForImage = [UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightSemibold];
	c.attributedTitle = [[NSAttributedString alloc] initWithString:title attributes:@{ NSFontAttributeName: [UIFont systemFontOfSize:11 weight:UIFontWeightSemibold] }];
	c.baseBackgroundColor = [UIColor colorWithRed:0.12 green:0.12 blue:0.16 alpha:1];
	c.baseForegroundColor = [UIColor colorWithWhite:0.95 alpha:1];
	c.cornerStyle = UIButtonConfigurationCornerStyleMedium;
	c.contentInsets = NSDirectionalEdgeInsetsMake( 4, 2, 4, 2 );
	b.configuration = c;
	b.keys = keys;
	if( keys )
	{
		// Held like a key: holding Line down repeats, and works together with
		// a finger held on a lane (hold notes).
		[b addTarget:self action:@selector(buttonDown:) forControlEvents:UIControlEventTouchDown];
		[b addTarget:self action:@selector(buttonUp:) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
	}
	[self addSubview:b];
	return b;
}

- (void)buttonDown:(RIOEditorButton *)b { EditorKeys( b.keys, YES ); }
- (void)buttonUp:(RIOEditorButton *)b { EditorKeys( b.keys, NO ); }

static UIAction *EditorAction( NSString *title, NSString *icon, NSArray<NSNumber *> *keys )
{
	return [UIAction actionWithTitle:title image:[UIImage systemImageNamed:icon] identifier:nil
		handler:^( UIAction * ) { EditorTap( keys ); }];
}

- (instancetype)initWithFrame:(CGRect)frame
{
	if( (self = [super initWithFrame:frame]) )
	{
		self.multipleTouchEnabled = YES;
		self.backgroundColor = UIColor.blackColor;
		_lanes = 5;
		_toolbar = [NSMutableArray array];
		_nav = [NSMutableArray array];
		_actions = [NSMutableArray array];

		// Portrait toolbar row
		[_toolbar addObject:[self button:@"arrow.uturn.backward" title:@"Undo" keys:@[@(HID_U)]]];
		[_toolbar addObject:[self button:@"play.fill" title:@"Play here" keys:@[@(HID_LSHIFT), @(HID_P)]]];
		[_toolbar addObject:[self button:@"record.circle" title:@"Record" keys:@[@(HID_LCTRL), @(HID_R)]]];
		[_toolbar addObject:[self button:@"selection.pin.in.out" title:@"Select" keys:@[@(HID_SPACE)]]];
		[_toolbar addObject:[self button:@"scissors" title:@"Copy/paste" keys:@[@(HID_ENTER)]]];
		[_toolbar addObject:[self button:@"square.and.arrow.down" title:@"Save" keys:@[@(HID_LCTRL), @(HID_S)]]];
		[_toolbar addObject:[self button:@"line.3.horizontal" title:@"Edit menu" keys:@[@(HID_ESC)]]];
		// Portrait navigation row
		[_nav addObject:[self button:@"chevron.up.2" title:@"Measure up" keys:@[@(HID_PGUP)]]];
		[_nav addObject:[self button:@"chevron.up" title:@"Line up" keys:@[@(HID_UP)]]];
		[_nav addObject:[self button:@"chevron.down" title:@"Line down" keys:@[@(HID_DOWN)]]];
		[_nav addObject:[self button:@"chevron.down.2" title:@"Measure down" keys:@[@(HID_PGDN)]]];
		[_nav addObject:[self button:@"chevron.left" title:@"Snap" keys:@[@(HID_LEFT)]]];
		[_nav addObject:[self button:@"chevron.right" title:@"Snap" keys:@[@(HID_RIGHT)]]];
		[_nav addObject:[self button:@"minus.magnifyingglass" title:@"Zoom" keys:@[@(HID_LCTRL), @(HID_DOWN)]]];
		[_nav addObject:[self button:@"plus.magnifyingglass" title:@"Zoom" keys:@[@(HID_LCTRL), @(HID_UP)]]];
		// Landscape: navigation 2x2 and actions 2x3 (the More button is shared)
		[_actions addObject:[self button:@"arrow.uturn.backward" title:@"Undo" keys:@[@(HID_U)]]];
		[_actions addObject:[self button:@"play.fill" title:@"Play" keys:@[@(HID_LSHIFT), @(HID_P)]]];
		[_actions addObject:[self button:@"record.circle" title:@"Record" keys:@[@(HID_LCTRL), @(HID_R)]]];
		[_actions addObject:[self button:@"selection.pin.in.out" title:@"Select" keys:@[@(HID_SPACE)]]];
		[_actions addObject:[self button:@"square.and.arrow.down" title:@"Save" keys:@[@(HID_LCTRL), @(HID_S)]]];
		for( RIOEditorButton *b in @[_toolbar[2], _actions[2]] )
		{
			UIButtonConfiguration *c = b.configuration;
			c.baseForegroundColor = [UIColor colorWithRed:1 green:0.35 blue:0.35 alpha:1];
			b.configuration = c;
		}

		_more = [self button:@"ellipsis" title:@"More" keys:nil];
		_more.menu = [UIMenu menuWithTitle:@"" children:@[
			[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[
				EditorAction( @"Copy / paste (area menu)", @"scissors", @[@(HID_ENTER)] ),
				EditorAction( @"Edit menu", @"line.3.horizontal", @[@(HID_ESC)] ),
				EditorAction( @"Timing (BPM, stops…)", @"metronome", @[@(HID_F4)] ),
				EditorAction( @"Help (all keys)", @"questionmark.circle", @[@(HID_F1)] ),
			]],
			[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[
				EditorAction( @"Play from start", @"backward.end.fill", @[@(HID_LCTRL), @(HID_P)] ),
				EditorAction( @"Play selection", @"play.square", @[@(HID_P)] ),
				EditorAction( @"Go to start", @"arrow.up.to.line", @[@(HID_HOME)] ),
				EditorAction( @"Go to end", @"arrow.down.to.line", @[@(HID_END)] ),
			]],
			[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[
				EditorAction( @"Snap finer", @"chevron.left", @[@(HID_LEFT)] ),
				EditorAction( @"Snap coarser", @"chevron.right", @[@(HID_RIGHT)] ),
				EditorAction( @"Zoom in", @"plus.magnifyingglass", @[@(HID_LCTRL), @(HID_UP)] ),
				EditorAction( @"Zoom out", @"minus.magnifyingglass", @[@(HID_LCTRL), @(HID_DOWN)] ),
			]],
			[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[
				EditorAction( @"Insert beat", @"plus.square", @[@(HID_INSERT)] ),
				EditorAction( @"Delete beat", @"minus.square", @[@(HID_DELETE)] ),
				EditorAction( @"Switch song/step timing", @"clock.arrow.2.circlepath", @[@(HID_T)] ),
				EditorAction( @"Previous chart", @"chevron.backward.square", @[@(HID_F5)] ),
				EditorAction( @"Next chart", @"chevron.forward.square", @[@(HID_F6)] ),
			]],
		]];
		_more.showsMenuAsPrimaryAction = YES;

		_laneLayers = [NSMutableArray array];
		_laneLabels = [NSMutableArray array];
		for( int i = 0; i < 10; ++i )
		{
			CAShapeLayer *l = [CAShapeLayer layer];
			l.lineWidth = 3;
			[self.layer addSublayer:l];
			[_laneLayers addObject:l];
			UILabel *t = [[UILabel alloc] init];
			t.textAlignment = NSTextAlignmentCenter;
			t.text = @[@"↙", @"↖", @"■", @"↗", @"↘"][i % 5];
			t.textColor = PanelColor( i );
			[self addSubview:t];
			[_laneLabels addObject:t];
			_laneCount[i] = 0;
		}
	}
	return self;
}

- (void)setLanes:(int)lanes
{
	if( lanes == _lanes ) return;
	[self releaseAll];
	_lanes = lanes;
	[self setNeedsLayout];
}

- (void)setPortrait:(BOOL)portrait
{
	if( portrait == _portrait ) return;
	_portrait = portrait;
	[self setNeedsLayout];
}

static void LayRow( NSArray<UIView *> *views, CGFloat x0, CGFloat y, CGFloat x1, CGFloat h, CGFloat gap )
{
	const NSUInteger n = views.count;
	const CGFloat w = (x1 - x0 - gap * (n - 1)) / n;
	for( NSUInteger i = 0; i < n; ++i )
		views[i].frame = CGRectMake( x0 + i * (w + gap), y, w, h );
}

static void LayGrid( NSArray<UIView *> *views, int cols, CGRect r, CGFloat gap )
{
	const int rows = (int) ((views.count + cols - 1) / cols);
	const CGFloat w = (r.size.width - gap * (cols - 1)) / cols, h = (r.size.height - gap * (rows - 1)) / rows;
	for( NSUInteger i = 0; i < views.count; ++i )
		views[i].frame = CGRectMake( r.origin.x + (i % cols) * (w + gap), r.origin.y + (i / cols) * (h + gap), w, h );
}

- (void)layoutSubviews
{
	[super layoutSubviews];
	const CGFloat W = self.bounds.size.width, H = self.bounds.size.height;
	const CGFloat m = 12, gap = 8;
	CGRect lanes;
	for( UIView *v in _toolbar ) v.hidden = !_portrait;
	for( UIView *v in _actions ) v.hidden = _portrait;
	if( _portrait )
	{
		const CGFloat rowH = MAX( 44, MIN( 68, H * 0.13 ) );
		NSMutableArray *top = [_toolbar mutableCopy];
		[top addObject:_more];
		LayRow( top, m, m, W - m, rowH, gap );
		LayRow( _nav, m, m + rowH + gap, W - m, rowH, gap );
		const CGFloat y = m + 2 * (rowH + gap) + 4;
		lanes = CGRectMake( m, y, W - 2 * m, H - y - m );
	}
	else
	{
		const CGFloat h = H - 2 * m;
		const CGFloat navW = MIN( 190, W * 0.14 ), actW = MIN( 280, W * 0.2 );
		// navigation 2x2: Measure up, Line up / Measure down, Line down
		LayGrid( @[_nav[0], _nav[1], _nav[3], _nav[2]], 2, CGRectMake( m, m, navW, h ), gap );
		for( NSUInteger i = 4; i < _nav.count; ++i ) _nav[i].hidden = YES;
		NSMutableArray *acts = [_actions mutableCopy];
		[acts addObject:_more];
		LayGrid( acts, 3, CGRectMake( W - m - actW, m, actW, h ), gap );
		lanes = CGRectMake( m + navW + 16, m, W - 2 * m - navW - actW - 32, h );
	}
	if( _portrait )
		for( UIView *v in _nav ) v.hidden = NO;

	const CGFloat lg = _lanes > 5 ? 6 : 12;
	const CGFloat lw = (lanes.size.width - lg * (_lanes - 1)) / _lanes;
	[CATransaction begin];
	[CATransaction setDisableActions:YES];
	for( int i = 0; i < 10; ++i )
	{
		const BOOL on = i < _lanes;
		_laneLayers[i].hidden = !on;
		_laneLabels[i].hidden = !on;
		if( !on ) { _laneRects[i] = CGRectZero; continue; }
		CGRect r = CGRectMake( lanes.origin.x + i * (lw + lg), lanes.origin.y, lw, lanes.size.height );
		_laneRects[i] = r;
		_laneLayers[i].path = [UIBezierPath bezierPathWithRoundedRect:r cornerRadius:14].CGPath;
		_laneLabels[i].frame = r;
		_laneLabels[i].font = [UIFont systemFontOfSize:MIN( r.size.width, r.size.height ) * 0.4 weight:UIFontWeightBold];
		[self paintLane:i];
	}
	[CATransaction commit];
}

- (void)paintLane:(int)i
{
	UIColor *c = PanelColor( i );
	_laneLayers[i].strokeColor = [c colorWithAlphaComponent:0.75].CGColor;
	_laneLayers[i].fillColor = (_laneCount[i] > 0 ? [c colorWithAlphaComponent:0.35] : [UIColor colorWithWhite:0.06 alpha:1]).CGColor;
}

- (int)laneAt:(CGPoint)p
{
	for( int i = 0; i < _lanes; ++i )
		if( CGRectContainsPoint( _laneRects[i], p ) ) return i;
	return -1;
}

static int LaneKey( int i ) { return i < 9 ? HID_1 + i : HID_0; }	// 1-9, then 0

- (void)setTouch:(UITouch *)t lane:(int)lane
{
	void *key = (__bridge void *) t;
	auto it = _touchLane.find( key );
	const int old = it == _touchLane.end() ? -1 : it->second;
	if( old == lane ) return;
	const double now = t.timestamp;
	if( old >= 0 )
	{
		if( --_laneCount[old] == 0 ) RIO_iOS_RawKeyEvent( LaneKey( old ), 0, now );
		[self paintLane:old];
		_touchLane.erase( key );
	}
	if( lane >= 0 )
	{
		if( _laneCount[lane]++ == 0 ) RIO_iOS_RawKeyEvent( LaneKey( lane ), 1, now );
		[self paintLane:lane];
		_touchLane[key] = lane;
	}
	// Two fingers on one lane = roll: Shift held while laying the hold.
	BOOL roll = NO;
	for( int i = 0; i < _lanes; ++i ) if( _laneCount[i] >= 2 ) roll = YES;
	if( roll != _shiftHeld )
	{
		_shiftHeld = roll;
		RIO_iOS_RawKeyEvent( HID_LSHIFT, roll ? 1 : 0, now );
	}
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
	for( UITouch *t in touches ) [self setTouch:t lane:[self laneAt:[t locationInView:self]]];
}
- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
	for( UITouch *t in touches ) [self setTouch:t lane:[self laneAt:[t locationInView:self]]];
}
- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
	for( UITouch *t in touches ) [self setTouch:t lane:-1];
}
- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
	for( UITouch *t in touches ) [self setTouch:t lane:-1];
}

// Lets go of everything (panel hidden, lanes changed, app in background).
- (void)releaseAll
{
	const double now = NSProcessInfo.processInfo.systemUptime;
	for( int i = 0; i < 10; ++i )
	{
		if( _laneCount[i] > 0 ) RIO_iOS_RawKeyEvent( LaneKey( i ), 0, now );
		_laneCount[i] = 0;
		if( i < (int) _laneLayers.count ) [self paintLane:i];
	}
	_touchLane.clear();
	if( _shiftHeld ) RIO_iOS_RawKeyEvent( HID_LSHIFT, 0, now );
	_shiftHeld = NO;
	for( NSArray<RIOEditorButton *> *row in @[_toolbar, _nav, _actions] )
		for( RIOEditorButton *b in row )
			if( b.tracking || b.highlighted ) EditorKeys( b.keys, NO );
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
	int _editSteps;		// editor: cursor/snap steps sent during this swipe
	CGFloat _pinchBase;	// editor: pinch scale at the last zoom step
	int _editorMode;	// last RIO_iOS_EditorMode()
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

// Editor: swipe the chart. Up/down moves the cursor one snap step per
// kEditStep points (the chart follows the finger: dragging up goes later in
// the song); left/right changes the snap. No coasting: editing wants exact
// steps.
static const CGFloat kEditStep = 34, kEditSnapStep = 90;
- (void)onEditorPan:(UIPanGestureRecognizer *)g
{
	CGPoint t = [g translationInView:g.view];
	if( g.state == UIGestureRecognizerStateBegan )
	{
		_panAxis = 0;
		_editSteps = 0;
	}
	if( _panAxis == 0 && hypot( t.x, t.y ) >= kAxisDecide )
		_panAxis = fabs( t.y ) > fabs( t.x ) ? 2 : 1;
	if( _panAxis == 0 || (g.state != UIGestureRecognizerStateBegan && g.state != UIGestureRecognizerStateChanged) )
		return;
	const int steps = _panAxis == 2 ? (int) (-t.y / kEditStep) : (int) (t.x / kEditSnapStep);
	for( ; _editSteps < steps; ++_editSteps )
		EditorTap( @[@(_panAxis == 2 ? HID_DOWN : HID_RIGHT)] );
	for( ; _editSteps > steps; --_editSteps )
		EditorTap( @[@(_panAxis == 2 ? HID_UP : HID_LEFT)] );
}

- (void)onPinch:(UIPinchGestureRecognizer *)g
{
	if( RIO_iOS_EditorMode() == 0 )
		return;
	if( g.state == UIGestureRecognizerStateBegan )
		_pinchBase = 1;
	else if( g.state == UIGestureRecognizerStateChanged )
	{
		// Each 25% of spread or squeeze is one zoom step (Ctrl+Up / Ctrl+Down).
		while( g.scale > _pinchBase * 1.25 ) { _pinchBase *= 1.25; EditorTap( @[@(HID_LCTRL), @(HID_UP)] ); }
		while( g.scale < _pinchBase / 1.25 ) { _pinchBase /= 1.25; EditorTap( @[@(HID_LCTRL), @(HID_DOWN)] ); }
	}
}

- (void)onPan:(UIPanGestureRecognizer *)g
{
	if( RIO_iOS_EditorMode() != 0 )
	{
		[self onEditorPan:g];
		return;
	}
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
	if( RIO_iOS_EditorMode() != 0 )
		return;	// the lanes place notes; a tap on the chart does nothing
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
	[game addGestureRecognizer:[[UIPinchGestureRecognizer alloc] initWithTarget:self action:@selector(onPinch:)]];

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

	RIOEditorView *editor = [[RIOEditorView alloc] initWithFrame:CGRectZero];
	editor.tag = 43;
	editor.hidden = YES;
	[view addSubview:editor];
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
	// The editor panel needs a strip under the game. Where the game would
	// fill (almost) the whole height (iPhone in landscape), shrink it while
	// the editor is open: still 16:9 and centered, it just leaves room.
	const CGFloat kEditorStrip = 150;
	if( _editorMode != 0 && b.size.height - gameH < kEditorStrip )
	{
		gameH = MAX( 120, b.size.height - kEditorStrip );
		gameW = round( gameH * 16 / 9 );
	}
	[self.view viewWithTag:41].frame = CGRectMake( b.origin.x + round((b.size.width - gameW) / 2), b.origin.y, gameW, gameH );
	RIOPanelView *panels = (RIOPanelView *) [self.view viewWithTag:42];
	panels.stripTop = gameH;
	panels.frame = b;	// panels are placed per layout
	[panels setNeedsLayout];
	// The editor panel fills the strip under the game, above the Home swipe.
	RIOEditorView *editor = (RIOEditorView *) [self.view viewWithTag:43];
	const CGFloat lift = MAX( 30.0, self.view.safeAreaInsets.bottom + 12 ) - 12;
	editor.frame = CGRectMake( b.origin.x, b.origin.y + gameH, b.size.width, MAX( 0, b.size.height - gameH - lift ) );
	editor.portrait = self.view.bounds.size.height > self.view.bounds.size.width;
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
		usingBlock:^(NSNotification *) { ReleaseHeldKeys(); [(RIOEditorView *) [self.view viewWithTag:43] releaseAll]; }];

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

// Asks for the full refresh rate, and swaps the pads for the editor panel
// when the step editor starts or stops editing.
- (void)rateTick:(CADisplayLink *)link
{
	const int mode = RIO_iOS_EditorMode();
	if( mode == _editorMode )
		return;
	_editorMode = mode;
	RIOPanelView *panels = (RIOPanelView *) [self.view viewWithTag:42];
	RIOEditorView *editor = (RIOEditorView *) [self.view viewWithTag:43];
	if( mode != 0 )
	{
		[panels releaseAll];
		editor.lanes = mode == 2 ? 10 : 5;
	}
	else
		[editor releaseAll];
	panels.hidden = mode != 0;
	editor.hidden = mode == 0;
	[self.view setNeedsLayout];	// the game may shrink to make room (iPhone landscape)
	RIO_iOS_Log( mode ? "editor panel shown" : "editor panel hidden" );
}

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
