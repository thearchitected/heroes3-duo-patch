// DuoShim: gives a pre-scene-era UIKit game (SDL 2.0.3) a UIScene lifecycle so it can
// run as an app "built with" the iOS 27 SDK and use the iPhone Duo's full inner display.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>

static NSHashTable<UIWindow *> *gPendingWindows;
static UIWindowScene *gScene;

static UIWindowScene *DuoCurrentScene(void) {
    if (gScene) return gScene;
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if ([s isKindOfClass:UIWindowScene.class]) { gScene = (UIWindowScene *)s; break; }
    }
    return gScene;
}

static void DuoAttach(UIWindow *w) {
    UIWindowScene *scene = DuoCurrentScene();
    if (!scene) { [gPendingWindows addObject:w]; return; }
    if (w.windowScene != scene) {
        w.windowScene = scene;
        NSLog(@"[DuoShim] attached window %@ frame=%@ scene=%@ screen=%@", w.class,
              NSStringFromCGRect(w.frame), NSStringFromCGRect(scene.coordinateSpace.bounds),
              NSStringFromCGRect(scene.screen.bounds));
    }
}

@interface UIWindow (DuoShim)
@end
@implementation UIWindow (DuoShim)
- (instancetype)duo_initWithFrame:(CGRect)frame {
    UIWindow *w = [self duo_initWithFrame:frame];
    if (w) DuoAttach(w);
    return w;
}
- (void)duo_makeKeyAndVisible {
    DuoAttach(self);
    [self duo_makeKeyAndVisible];
}
@end

// Old game code asks a view's superview for -rootViewController, assuming it is the window.
// With the scene-era view hierarchy there are wrapper views in between, so answer for any view.
@interface UIView (DuoShimRootVC)
@end
@implementation UIView (DuoShimRootVC)
- (UIViewController *)rootViewController { return self.window.rootViewController; }
- (void)setRootViewController:(UIViewController *)vc { self.window.rootViewController = vc; }
@end

// The game (SDL 2.0.3) sizes itself from +[UIScreen mainScreen], which on iPhone Duo can be the
// other display. Point it at the screen our scene is actually on.
@interface UIScreen (DuoShim)
@end
@implementation UIScreen (DuoShim)
+ (UIScreen *)duo_mainScreen {
    UIWindowScene *s = DuoCurrentScene();
    return s ? s.screen : [self duo_mainScreen];
}
+ (NSArray<UIScreen *> *)duo_screens {
    UIWindowScene *s = DuoCurrentScene();
    return s ? @[s.screen] : [self duo_screens];
}
@end

// SDL decides landscape/portrait from the status bar orientation; derive it from the scene's shape.
@interface UIApplication (DuoShim)
@end
@implementation UIApplication (DuoShim)
- (UIInterfaceOrientation)duo_statusBarOrientation {
    UIWindowScene *s = DuoCurrentScene();
    if (!s) return [self duo_statusBarOrientation];
    CGSize z = s.coordinateSpace.bounds.size;
    return z.width >= z.height ? UIInterfaceOrientationLandscapeRight : UIInterfaceOrientationPortrait;
}
@end

// ---- Fold / unfold handling -------------------------------------------------------------
// The game picks its resolution once at startup and cannot re-layout. So its view keeps the
// size it started with ("design size") and is scaled, aspect-fit and centred, into whatever
// space the window has now. UIKit converts touches through the transform automatically.
static BOOL gFitting;
static const void *kDesignKey = &kDesignKey;

static void DuoFitView(UIView *v) {
    NSValue *d = objc_getAssociatedObject(v, kDesignKey);
    UIView *host = v.superview;
    if (!d || !host) return;
    CGSize design = d.CGSizeValue, room = host.bounds.size;
    if (design.width < 1 || design.height < 1 || room.width < 1 || room.height < 1) return;
    CGFloat k = MIN(room.width / design.width, room.height / design.height);
    gFitting = YES;
    v.transform = CGAffineTransformIdentity;
    v.bounds = (CGRect){CGPointZero, design};
    v.center = CGPointMake(room.width / 2, room.height / 2);
    v.transform = CGAffineTransformMakeScale(k, k);
    gFitting = NO;
}

static void duo_pinned_setFrame(UIView *self, SEL _cmd, CGRect f) {
    if (gFitting) { struct objc_super sup = {self, class_getSuperclass(object_getClass(self))};
        ((void (*)(struct objc_super *, SEL, CGRect))objc_msgSendSuper)(&sup, _cmd, f); return; }
    DuoFitView(self);
}
static void duo_pinned_setBounds(UIView *self, SEL _cmd, CGRect f) {
    if (gFitting) { struct objc_super sup = {self, class_getSuperclass(object_getClass(self))};
        ((void (*)(struct objc_super *, SEL, CGRect))objc_msgSendSuper)(&sup, _cmd, f); return; }
    DuoFitView(self);
}
static void duo_pinned_setCenter(UIView *self, SEL _cmd, CGPoint c) {
    if (gFitting) { struct objc_super sup = {self, class_getSuperclass(object_getClass(self))};
        ((void (*)(struct objc_super *, SEL, CGPoint))objc_msgSendSuper)(&sup, _cmd, c); return; }
    DuoFitView(self);
}

static void DuoPinIfNeeded(UIView *v) {
    if (!v || objc_getAssociatedObject(v, kDesignKey)) return;
    if (![NSStringFromClass(v.class) hasPrefix:@"SDL_"]) return;
    CGSize z = v.bounds.size;
    if (z.width < 1 || z.height < 1) return;
    objc_setAssociatedObject(v, kDesignKey, [NSValue valueWithCGSize:z], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    Class base = object_getClass(v);
    NSString *name = [@"DuoPinned_" stringByAppendingString:NSStringFromClass(base)];
    Class sub = NSClassFromString(name);
    if (!sub) {
        sub = objc_allocateClassPair(base, name.UTF8String, 0);
        class_addMethod(sub, @selector(setFrame:), (IMP)duo_pinned_setFrame, "v@:{CGRect={CGPoint=dd}{CGSize=dd}}");
        class_addMethod(sub, @selector(setBounds:), (IMP)duo_pinned_setBounds, "v@:{CGRect={CGPoint=dd}{CGSize=dd}}");
        class_addMethod(sub, @selector(setCenter:), (IMP)duo_pinned_setCenter, "v@:{CGPoint=dd}");
        objc_registerClassPair(sub);
    }
    object_setClass(v, sub);
    v.superview.backgroundColor = UIColor.blackColor;
    NSLog(@"[DuoShim] pinned %@ at design size %@", NSStringFromClass(base), NSStringFromCGSize(z));
}

static void DuoFitWindow(UIWindow *w) {
    UIView *v = w.rootViewController.viewIfLoaded;
    if (!v || v.window != w) return;
    DuoPinIfNeeded(v);
    DuoFitView(v);
}

@interface UIWindow (DuoShimLayout)
@end
@implementation UIWindow (DuoShimLayout)
- (void)duo_layoutSubviews {
    [self duo_layoutSubviews];
    DuoFitWindow(self);
}
@end

@interface DuoSceneDelegate : UIResponder <UIWindowSceneDelegate>
@end
@implementation DuoSceneDelegate
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)opts {
    if (![scene isKindOfClass:UIWindowScene.class]) return;
    gScene = (UIWindowScene *)scene;
    NSLog(@"[DuoShim] scene connected bounds=%@ screen=%@ scale=%.1f", NSStringFromCGRect(gScene.coordinateSpace.bounds),
          NSStringFromCGRect(gScene.screen.bounds), gScene.screen.scale);
    for (UIWindow *w in gPendingWindows.allObjects) {
        BOOL wasHidden = w.hidden;
        DuoAttach(w);
        if (!wasHidden) [w duo_makeKeyAndVisible];
    }
    [gPendingWindows removeAllObjects];
}
// Forward scene lifecycle to the old app-delegate callbacks SDL relies on.
- (void)forward:(SEL)sel {
    UIApplication *app = UIApplication.sharedApplication;
    id d = app.delegate;
    if ([d respondsToSelector:sel]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
        [d performSelector:sel withObject:app];
#pragma clang diagnostic pop
    }
}
- (void)sceneDidBecomeActive:(UIScene *)s { [self forward:@selector(applicationDidBecomeActive:)]; }
- (void)sceneWillResignActive:(UIScene *)s { [self forward:@selector(applicationWillResignActive:)]; }
- (void)sceneDidEnterBackground:(UIScene *)s { [self forward:@selector(applicationDidEnterBackground:)]; }
- (void)sceneWillEnterForeground:(UIScene *)s { [self forward:@selector(applicationWillEnterForeground:)]; }
- (void)windowScene:(UIWindowScene *)ws didUpdateCoordinateSpace:(id<UICoordinateSpace>)prev
        interfaceOrientation:(UIInterfaceOrientation)o traitCollection:(UITraitCollection *)t {
    for (UIWindow *w in ws.windows) {
        if (!CGRectEqualToRect(w.frame, ws.coordinateSpace.bounds)) w.frame = ws.coordinateSpace.bounds;
        [w setNeedsLayout]; [w layoutIfNeeded];
        DuoFitWindow(w);
    }
    static CGSize last; CGSize z = ws.coordinateSpace.bounds.size;
    if (!CGSizeEqualToSize(z, last)) { last = z; NSLog(@"[DuoShim] scene size %@", NSStringFromCGSize(z)); }
}
@end

static void DuoSwizzle(Class c, SEL a, SEL b) {
    method_exchangeImplementations(class_getInstanceMethod(c, a), class_getInstanceMethod(c, b));
}

__attribute__((constructor)) static void DuoShimInit(void) {
    gPendingWindows = [NSHashTable weakObjectsHashTable];
    DuoSwizzle(UIWindow.class, @selector(initWithFrame:), @selector(duo_initWithFrame:));
    DuoSwizzle(UIWindow.class, @selector(makeKeyAndVisible), @selector(duo_makeKeyAndVisible));
    DuoSwizzle(UIWindow.class, @selector(layoutSubviews), @selector(duo_layoutSubviews));
    DuoSwizzle(object_getClass(UIScreen.class), @selector(mainScreen), @selector(duo_mainScreen));
    DuoSwizzle(object_getClass(UIScreen.class), @selector(screens), @selector(duo_screens));
    DuoSwizzle(UIApplication.class, @selector(statusBarOrientation), @selector(duo_statusBarOrientation));
    NSLog(@"[DuoShim] loaded");
}
