// DouyinGlass.m
// Douyin Native Glass Injector — runtime Liquid Glass enhancement for the
// original Douyin app, injected as a dylib and re-signed (e.g. via 全能签).
//
// Uses Apple's official Liquid Glass API only:
//   UIKit: UIGlassEffect inside UIVisualEffectView (iOS 26+).
// If UIGlassEffect is unavailable at runtime, this library does nothing.
// It never falls back to plain blur / translucent fake glass.
//
// Strategy (no private class names required):
//   - Swizzle UIViewController -viewDidAppear: and re-scan on a light timer.
//   - Scan the key window's view hierarchy and classify candidate bars by
//     geometry + structure (bottom tab bar, top navigation bar, comment
//     panel, right-side action buttons).
//   - Insert a UIGlassEffect view behind the bar's own content and clear the
//     bar's opaque background so the real glass material shows through.
//   - Original layout, buttons, gestures and business logic are untouched.
//
// Toggle: NSUserDefaults key "DouyinGlassEnabled" (default YES).

#import <UIKit/UIKit.h>
#import <objc/runtime.h>

static const NSInteger kDGGlassTag = 0xD61A55;
static char kDGAppliedKey;
static char kDGOriginalColorsKey;

#pragma mark - Logging

static void DGLog(NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *msg = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    NSLog(@"[DouyinGlass] %@", msg);
    @try {
        NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        NSString *path = [docs stringByAppendingPathComponent:@"DouyinGlass.log"];
        NSString *line = [NSString stringWithFormat:@"%@ %@\n", [NSDate date], msg];
        NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
        if (!fh) {
            [line writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
        } else {
            unsigned long long size = [fh seekToEndOfFile];
            if (size < 512 * 1024) {
                [fh writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
            }
            [fh closeFile];
        }
    } @catch (__unused NSException *e) {}
}

#pragma mark - Availability

static BOOL DGLiquidGlassAvailable(void) {
    static BOOL available = NO;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Class cls = NSClassFromString(@"UIGlassEffect");
        available = (cls != Nil);
        DGLog(@"UIGlassEffect available: %@", available ? @"YES" : @"NO (doing nothing, no fake glass)");
    });
    return available;
}

static BOOL DGEnabled(void) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if ([defaults objectForKey:@"DouyinGlassEnabled"] == nil) return YES;
    return [defaults boolForKey:@"DouyinGlassEnabled"];
}

#pragma mark - Glass application

// Creates the official Liquid Glass effect view. Returns nil if unavailable.
static UIVisualEffectView *DGMakeGlassView(BOOL interactive) {
    Class glassClass = NSClassFromString(@"UIGlassEffect");
    if (!glassClass) return nil;
    UIVisualEffect *effect = [[glassClass alloc] init];
    if (interactive && [effect respondsToSelector:@selector(setInteractive:)]) {
        [(id)effect setInteractive:YES];
    }
    UIVisualEffectView *view = [[UIVisualEffectView alloc] initWithEffect:effect];
    view.tag = kDGGlassTag;
    view.userInteractionEnabled = NO;
    view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    return view;
}

static void DGRememberColor(UIView *view) {
    NSMutableDictionary *map = objc_getAssociatedObject(view, &kDGOriginalColorsKey);
    if (!map) {
        map = [NSMutableDictionary dictionary];
        objc_setAssociatedObject(view, &kDGOriginalColorsKey, map, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    NSString *key = [NSString stringWithFormat:@"%p", view];
    if (!map[key] && view.backgroundColor) {
        map[key] = view.backgroundColor;
    }
}

// Applies glass behind `host`'s content. `inset` shrinks the glass inside the
// host (floating bar look); `radius` is the glass corner radius.
static void DGApplyGlass(UIView *host, UIEdgeInsets inset, CGFloat radius, BOOL interactive) {
    if (!host || host.tag == kDGGlassTag) return;

    UIVisualEffectView *existing = nil;
    for (UIView *sub in host.subviews) {
        if (sub.tag == kDGGlassTag) { existing = (UIVisualEffectView *)sub; break; }
    }

    CGRect target = UIEdgeInsetsInsetRect(host.bounds, inset);
    if (CGRectIsEmpty(target)) return;

    if (existing) {
        existing.frame = target;
        existing.layer.cornerRadius = radius;
        return;
    }

    UIVisualEffectView *glass = DGMakeGlassView(interactive);
    if (!glass) return;
    glass.frame = target;
    glass.layer.cornerRadius = radius;
    glass.clipsToBounds = YES;
    [host insertSubview:glass atIndex:0];
    objc_setAssociatedObject(host, &kDGAppliedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    // Clear opaque backgrounds so the glass material is visible.
    DGRememberColor(host);
    host.backgroundColor = [UIColor clearColor];
    for (UIView *sub in host.subviews) {
        if (sub.tag == kDGGlassTag) continue;
        CGRect f = sub.frame;
        BOOL coversHost = f.size.width >= host.bounds.size.width * 0.95 &&
                          f.size.height >= host.bounds.size.height * 0.9;
        if (coversHost && sub.backgroundColor &&
            ![sub.backgroundColor isEqual:[UIColor clearColor]] &&
            [sub isMemberOfClass:[UIView class]]) {
            DGRememberColor(sub);
            sub.backgroundColor = [UIColor clearColor];
        }
    }
    DGLog(@"glass applied to %@ frame=%@", NSStringFromClass([host class]),
          NSStringFromCGRect(host.frame));
}

static void DGRemoveGlass(UIView *host) {
    for (UIView *sub in [host.subviews copy]) {
        if (sub.tag == kDGGlassTag) [sub removeFromSuperview];
    }
    NSDictionary *map = objc_getAssociatedObject(host, &kDGOriginalColorsKey);
    if (map) {
        NSString *key = [NSString stringWithFormat:@"%p", host];
        if (map[key]) host.backgroundColor = map[key];
        for (UIView *sub in host.subviews) {
            NSString *k = [NSString stringWithFormat:@"%p", sub];
            if (map[k]) sub.backgroundColor = map[k];
        }
    }
    objc_setAssociatedObject(host, &kDGAppliedKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

#pragma mark - Hierarchy scanning

static BOOL DGHasDescendantOfClass(UIView *view, Class cls, NSInteger depth) {
    if (depth < 0) return NO;
    for (UIView *sub in view.subviews) {
        if ([sub isKindOfClass:cls]) return YES;
        if (DGHasDescendantOfClass(sub, cls, depth - 1)) return YES;
    }
    return NO;
}

static NSInteger DGCountControls(UIView *view, NSInteger depth) {
    if (depth < 0) return 0;
    NSInteger count = 0;
    for (UIView *sub in view.subviews) {
        if ([sub isKindOfClass:[UIControl class]]) count++;
        count += DGCountControls(sub, depth - 1);
    }
    return count;
}

static void DGScanView(UIView *view, CGSize screen, CGFloat safeTop, NSInteger depth) {
    if (!view || depth < 0 || view.hidden || view.alpha < 0.05) return;
    if (view.tag == kDGGlassTag) return;

    CGRect wf = [view convertRect:view.bounds toView:nil]; // window coords
    CGFloat w = wf.size.width, h = wf.size.height;
    NSString *cls = NSStringFromClass([view class]);
    NSString *lower = [cls lowercaseString];
    BOOL fullWidth = w >= screen.width * 0.92;

    BOOL isBottomBar = NO, isTopBar = NO, isCommentPanel = NO;

    if (fullWidth && h >= 40 && h <= 120 &&
        CGRectGetMaxY(wf) >= screen.height - 45 &&
        CGRectGetMinY(wf) > screen.height * 0.7) {
        // Bottom tab bar: class hint or at least 3 controls inside.
        if ([lower containsString:@"tabbar"] || DGCountControls(view, 3) >= 3) {
            isBottomBar = YES;
        }
    }
    if (!isBottomBar && fullWidth && h >= 36 && h <= 130 &&
        CGRectGetMinY(wf) <= safeTop + 70) {
        if ([lower containsString:@"navigationbar"] ||
            [lower containsString:@"navbar"] ||
            [lower containsString:@"topbar"] ||
            (h <= 70 && DGCountControls(view, 3) >= 2)) {
            isTopBar = YES;
        }
    }
    if (!isBottomBar && !isTopBar && fullWidth &&
        h >= 200 && h <= screen.height * 0.8 &&
        CGRectGetMaxY(wf) >= screen.height - 45 &&
        (DGHasDescendantOfClass(view, [UITextView class], 6) ||
         DGHasDescendantOfClass(view, [UITextField class], 6))) {
        isCommentPanel = YES;
    }

    if (isBottomBar) {
        DGApplyGlass(view, UIEdgeInsetsMake(4, 12, 6, 12), 26, YES);
        return; // don't recurse into the bar itself
    }
    if (isTopBar) {
        DGApplyGlass(view, UIEdgeInsetsMake(2, 10, 2, 10), 22, YES);
        return;
    }
    if (isCommentPanel) {
        DGApplyGlass(view, UIEdgeInsetsZero, 20, NO);
        // keep recursing: the input bar inside may also qualify
    }

    // Right-side action buttons (like / comment / favorite / share column).
    if ([view isKindOfClass:[UIControl class]] &&
        wf.origin.x >= screen.width - 95 &&
        w >= 36 && w <= 85 && h >= 36 && h <= 95 &&
        CGRectGetMinY(wf) > screen.height * 0.3 &&
        CGRectGetMaxY(wf) < screen.height - 110) {
        DGApplyGlass(view, UIEdgeInsetsZero, MIN(w, h) / 2.0, YES);
        return;
    }

    for (UIView *sub in [view.subviews copy]) {
        DGScanView(sub, screen, safeTop, depth - 1);
    }
}

static void DGRemoveAllGlass(UIView *view, NSInteger depth) {
    if (!view || depth < 0) return;
    if (objc_getAssociatedObject(view, &kDGAppliedKey)) {
        DGRemoveGlass(view);
    }
    for (UIView *sub in [view.subviews copy]) {
        DGRemoveAllGlass(sub, depth - 1);
    }
}

static void DGScan(void) {
    if (!DGLiquidGlassAvailable()) return;
    @try {
        UIWindow *window = nil;
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if ([scene isKindOfClass:[UIWindowScene class]]) {
                for (UIWindow *win in [(UIWindowScene *)scene windows]) {
                    if (win.isKeyWindow) { window = win; break; }
                }
            }
            if (window) break;
        }
        if (!window) return;
        if ([NSStringFromClass([window class]) containsString:@"TextEffects"]) return;

        if (!DGEnabled()) {
            DGRemoveAllGlass(window, 14);
            return;
        }
        DGScanView(window, window.bounds.size, window.safeAreaInsets.top, 14);
    } @catch (NSException *e) {
        DGLog(@"scan exception: %@", e);
    }
}

static void DGScheduleScan(void) {
    static dispatch_block_t pending;
    if (pending) dispatch_block_cancel(pending);
    pending = dispatch_block_create(0, ^{ DGScan(); });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), pending);
}

#pragma mark - Hooks

@implementation UIViewController (DouyinGlass)
- (void)dg_viewDidAppear:(BOOL)animated {
    [self dg_viewDidAppear:animated]; // original implementation
    DGScheduleScan();
}
@end

static void DGInstall(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Method original = class_getInstanceMethod([UIViewController class],
                                                  @selector(viewDidAppear:));
        Method swizzled = class_getInstanceMethod([UIViewController class],
                                                  @selector(dg_viewDidAppear:));
        if (original && swizzled) {
            method_exchangeImplementations(original, swizzled);
        }
        [[NSNotificationCenter defaultCenter]
            addObserverForName:UIWindowDidBecomeKeyNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(__unused NSNotification *note) { DGScheduleScan(); }];

        // Light periodic re-scan: catches tab switches and panels that do not
        // go through viewDidAppear. Scan early-exits on already-glassed views.
        [NSTimer scheduledTimerWithTimeInterval:3.0
                                        repeats:YES
                                          block:^(__unused NSTimer *timer) { DGScan(); }];
        DGLog(@"installed. enabled=%@", DGEnabled() ? @"YES" : @"NO");
        DGScheduleScan();
    });
}

__attribute__((constructor))
static void DGConstructor(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ DGInstall(); });
    });
}
