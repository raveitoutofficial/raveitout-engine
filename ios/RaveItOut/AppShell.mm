// Rave It Out for iPad: app shell (ios-port branch, proof of concept 2026-11-30).
//
// UIKit owns the main thread. The engine (libStepMania.a) runs sm_main() on its
// own thread and draws with Metal into the CAMetalLayer of RIOGameView. Touches
// on the translucent pump panels at the bottom go to the engine as panel
// presses (see InputHandler_iOS). The engine reaches this file through the plain
// C functions in archutils/Darwin/iOSBridge.h.

#import <UIKit/UIKit.h>
#import <QuartzCore/CAMetalLayer.h>
#import <Metal/Metal.h>
#include <atomic>
#include <map>
#include "iOSBridge.h"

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
// Pump panels (translucent, along the bottom). Same behaviour as RIO Touch Lab:
// each finger is tracked; sliding onto another panel releases the old one.
// ---------------------------------------------------------------------------
@interface RIOPanelView : UIView
@end

@implementation RIOPanelView
{
	NSMutableArray<CAShapeLayer *> *_panels;
	int _fingers[5];
	std::map<void *, int> _touchPanel;	// UITouch -> panel index (-1 = none)
}

static UIColor *PanelColor( int i )
{
	switch( i )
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
		for( int i = 0; i < 5; ++i )
		{
			CAShapeLayer *l = [CAShapeLayer layer];
			l.lineWidth = 3;
			[self.layer addSublayer:l];
			[_panels addObject:l];
			_fingers[i] = 0;
		}
	}
	return self;
}

- (CGRect)rectForPanel:(int)i
{
	CGRect b = self.bounds;
	CGFloat gap = 8, w = (b.size.width - gap * 6) / 5;
	return CGRectMake( gap + i * (w + gap), 0, w, b.size.height - gap );
}

- (void)layoutSubviews
{
	[super layoutSubviews];
	[CATransaction begin];
	[CATransaction setDisableActions:YES];
	for( int i = 0; i < 5; ++i )
	{
		CGRect r = [self rectForPanel:i];
		CAShapeLayer *l = _panels[i];
		l.frame = r;
		CGFloat s = MIN( r.size.width, r.size.height ) * 0.55;
		UIBezierPath *p;
		if( i == 2 )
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
			[p applyTransform:CGAffineTransformMakeRotation(angle[i])];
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

- (int)panelAt:(CGPoint)pt
{
	for( int i = 0; i < 5; ++i )
		if( CGRectContainsPoint([self rectForPanel:i], pt) )
			return i;
	return -1;
}

- (void)setTouch:(UITouch *)t panel:(int)p
{
	void *key = (__bridge void *) t;
	auto it = _touchPanel.find( key );
	int old = it == _touchPanel.end() ? -1 : it->second;
	if( old == p )
		return;
	[CATransaction begin];
	[CATransaction setDisableActions:YES];
	if( old >= 0 && --_fingers[old] == 0 )
	{
		RIO_iOS_PanelEvent( old, 0, t.timestamp );
		[self applyState:old];
	}
	if( p >= 0 && _fingers[p]++ == 0 )
	{
		RIO_iOS_PanelEvent( p, 1, t.timestamp );
		[self applyState:p];
	}
	[CATransaction commit];
	if( p >= 0 )
		_touchPanel[key] = p;
	else
		_touchPanel.erase( key );
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
	for( UITouch *t in touches )
		[self setTouch:t panel:[self panelAt:[t locationInView:self]]];
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
	for( UITouch *t in touches )
		[self setTouch:t panel:[self panelAt:[t locationInView:self]]];
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
	for( UITouch *t in touches )
		[self setTouch:t panel:-1];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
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
	CGSize px = CGSizeMake( round(self.bounds.size.width * scale), round(self.bounds.size.height * scale) );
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
}

- (void)loadView
{
	RIOGameView *view = [[RIOGameView alloc] initWithFrame:UIScreen.mainScreen.bounds];
	view.backgroundColor = UIColor.blackColor;
	CAMetalLayer *layer = (CAMetalLayer *) view.layer;
	layer.device = MTLCreateSystemDefaultDevice();
	layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
	layer.framebufferOnly = NO;	// RageDisplay_Metal blits its offscreen frame into it
	g_Layer = layer;
	self.view = view;

	RIOPanelView *panels = [[RIOPanelView alloc] initWithFrame:CGRectZero];
	panels.tag = 42;
	[view addSubview:panels];
}

- (void)viewDidLayoutSubviews
{
	[super viewDidLayoutSubviews];
	CGRect b = self.view.bounds;
	CGFloat h = b.size.height * 0.26;
	[self.view viewWithTag:42].frame = CGRectMake( 0, b.size.height - h, b.size.width, h );
}

- (void)viewDidAppear:(BOOL)animated
{
	[super viewDidAppear:animated];
	if( _started )
		return;
	_started = YES;
	g_RefreshRate = (int) self.view.window.screen.maximumFramesPerSecond;
	[self.view layoutIfNeeded];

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

- (BOOL)prefersStatusBarHidden { return YES; }
- (BOOL)prefersHomeIndicatorAutoHidden { return YES; }
- (UIRectEdge)preferredScreenEdgesDeferringSystemGestures { return UIRectEdgeAll; }
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return UIInterfaceOrientationMaskLandscape; }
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
