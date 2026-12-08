/*
 * SceneDelegate.m, part of VCMI engine
 *
 * Authors: listed in file AUTHORS in main folder
 *
 * License: GNU General Public License v2.0 or later
 * Full text of license available in license.txt file, in main folder
 *
 */
#import <UIKit/UIKit.h>

#import <objc/runtime.h>

static BOOL isApplicationScene(UIScene * scene)
{
	return [scene isKindOfClass:UIWindowScene.class] && [scene.session.role isEqualToString:UIWindowSceneSessionRoleApplication];
}

/// UIKit also connects a private screen-based scene, which must not host the application windows
static UIWindowScene * activeWindowScene(void)
{
	for(UIScene * scene in UIApplication.sharedApplication.connectedScenes)
		if(isApplicationScene(scene))
			return (UIWindowScene *)scene;
	return nil;
}

static void attachToScene(UIWindow * window, UIWindowScene * scene)
{
	if(!scene || isApplicationScene(window.windowScene))
		return;
	const BOOL wasVisible = !window.hidden;
	window.windowScene = scene;
	window.frame = scene.coordinateSpace.bounds;
	if(wasVisible)
		[window makeKeyAndVisible];
}

/// Windows created before the application scene connected; UIApplication.windows does not list windows of other scenes
static NSHashTable<UIWindow *> * pendingWindows(void)
{
	static NSHashTable<UIWindow *> * windows;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		windows = [NSHashTable weakObjectsHashTable];
	});
	return windows;
}

static void attachAllWindows(UIScene * scene)
{
	if(!isApplicationScene(scene))
		return;
	for(UIWindow * window in pendingWindows().allObjects)
		attachToScene(window, (UIWindowScene *)scene);
	[pendingWindows() removeAllObjects];
}

static void fitWindowsToScene(UIWindowScene * scene)
{
	const CGRect bounds = scene.coordinateSpace.bounds;
	for(UIWindow * window in scene.windows)
		if(!CGRectEqualToRect(window.frame, bounds))
			window.frame = bounds;
}

/// Resizes scene windows when the scene moves between panels or rotates; Qt 5 and SDL windows do not follow the scene on their own
@interface VCMISceneDelegate : UIResponder <UIWindowSceneDelegate>
@end

@implementation VCMISceneDelegate

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context
{
	UIWindowScene * windowScene = object;
	fitWindowsToScene(windowScene);
}

- (void)sceneDidBecomeActive:(UIScene *)scene
{
	UIWindowScene * windowScene = (UIWindowScene *)scene;
	static BOOL observing = NO;
	if(@available(iOS 16.0, *))
		if(!observing)
		{
			observing = YES;
			[windowScene addObserver:self forKeyPath:@"effectiveGeometry" options:0 context:nil];
		}
	fitWindowsToScene(windowScene);
}

- (void)windowScene:(UIWindowScene *)windowScene didUpdateCoordinateSpace:(id<UICoordinateSpace>)previousCoordinateSpace interfaceOrientation:(UIInterfaceOrientation)previousInterfaceOrientation traitCollection:(UITraitCollection *)previousTraitCollection
{
	fitWindowsToScene(windowScene);
}

@end

/// Qt 5 creates its UIWindow with -initWithFrame:, which leaves the window without a scene and invisible under the UIScene life cycle
@implementation UIWindow (VCMISceneAttach)

+ (void)load
{
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		method_exchangeImplementations(class_getInstanceMethod(self, @selector(initWithFrame:)), class_getInstanceMethod(self, @selector(vcmi_initWithFrame:)));
		method_exchangeImplementations(class_getInstanceMethod(self, @selector(makeKeyAndVisible)), class_getInstanceMethod(self, @selector(vcmi_makeKeyAndVisible)));

		// UIStatusBarHidden from Info.plist is ignored under the UIScene life cycle; the launcher used to run without a status bar
		Class qtViewController = NSClassFromString(@"QIOSViewController");
		if(qtViewController)
			class_replaceMethod(qtViewController, @selector(prefersStatusBarHidden), imp_implementationWithBlock(^BOOL(id controller) { return YES; }), "B@:");

		// Qt windows can exist before the scene connects; attach them once it does
		for(NSNotificationName name in @[UISceneWillConnectNotification, UISceneDidActivateNotification])
			[NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification * note) {
				static VCMISceneDelegate * sceneDelegate;
				if(isApplicationScene(note.object) && !((UIScene *)note.object).delegate)
				{
					sceneDelegate = [VCMISceneDelegate new];
					((UIScene *)note.object).delegate = sceneDelegate;
				}
				attachAllWindows(note.object);
				if(isApplicationScene(note.object))
					fitWindowsToScene(note.object);
			}];
	});
}

- (instancetype)vcmi_initWithFrame:(CGRect)frame
{
	UIWindow * window = [self vcmi_initWithFrame:frame];
	UIWindowScene * scene = activeWindowScene();
	if(scene)
		attachToScene(window, scene);
	else if(window)
		[pendingWindows() addObject:window];
	return window;
}

- (void)vcmi_makeKeyAndVisible
{
	attachToScene(self, activeWindowScene());
	[self vcmi_makeKeyAndVisible];
}

@end

/// Qt 5 takes the screen geometry from +[UIScreen mainScreen], which on a foldable device does not follow the panel that hosts the scene
@implementation UIScreen (VCMISceneGeometry)

static BOOL inSceneGeometryQuery = NO;

+ (void)load
{
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		method_exchangeImplementations(class_getClassMethod(self, @selector(mainScreen)), class_getClassMethod(self, @selector(vcmi_mainScreen)));
		method_exchangeImplementations(class_getInstanceMethod(self, @selector(bounds)), class_getInstanceMethod(self, @selector(vcmi_bounds)));
		method_exchangeImplementations(class_getInstanceMethod(self, @selector(applicationFrame)), class_getInstanceMethod(self, @selector(vcmi_applicationFrame)));
	});
}

+ (UIScreen *)vcmi_mainScreen
{
	if(inSceneGeometryQuery)
		return [self vcmi_mainScreen];
	inSceneGeometryQuery = YES;
	UIScreen * screen = activeWindowScene().screen;
	inSceneGeometryQuery = NO;
	return screen ?: [self vcmi_mainScreen];
}

- (CGRect)vcmi_bounds
{
	if(inSceneGeometryQuery)
		return [self vcmi_bounds];
	inSceneGeometryQuery = YES;
	UIWindowScene * scene = activeWindowScene();
	// Qt keeps the UIScreen it saw at startup; on a foldable device that is the other panel after a fold
	const BOOL hostsScene = scene && (scene.screen == self || [UIScreen vcmi_mainScreen] == self);
	const CGRect bounds = hostsScene ? scene.coordinateSpace.bounds : [self vcmi_bounds];
	inSceneGeometryQuery = NO;
	return bounds;
}

- (CGRect)vcmi_applicationFrame
{
	return self.bounds;
}

@end
