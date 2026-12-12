#import "FFOverlay.h"
#ifndef MIN
#define MIN(a,b) ((a)<(b)?(a):(b))
#endif
#ifndef MAX
#define MAX(a,b) ((a)>(b)?(a):(b))
#endif
#import <objc/message.h>
#import <dlfcn.h>
#import <QuartzCore/QuartzCore.h>
#import "FFGame.h"
#import "FFGameReader.h"
#import "FFConfig.h"

// Route overlay diagnostics to the UI log (NSLog never reaches the panel)
static void FFOLog(NSString *msg) {
    void (^h)(NSString *) = [FFGameReader shared].logHandler;
    if (h) h(msg);
    else NSLog(@"%@", msg);
}

// ============================================================
// Fl0rk ESP structure (esp/drawing_view/esp.mm):
//   ESPBox → NSValue array → CALayer pool, dual CADisplayLink
//   (update_data builds boxes @60fps, updateBoxes applies).
// Data pipeline stays ours (resolve/scan/projection fallback).
// ============================================================
typedef struct {
    float x, y, width, height;
    uint8_t mate;      // 1 = teammate (blue), 0 = enemy (red)
    uint8_t hasHp;
    float hpPct;
} FFESPBox;

@interface FFESPView : UIView
- (void)setBoxes:(NSArray<NSValue *> *)boxes;
- (void)updateBoxes;
- (void)update_data;
@end

@implementation FFESPView {
    NSMutableArray<CALayer *>   *_boxLayers;   // Fl0rk pool: red border 2pt r3
    NSMutableArray<CALayer *>   *_hpBgLayers;
    NSMutableArray<CALayer *>   *_hpLayers;
    NSMutableArray<CATextLayer *> *_nameLayers;
    CAShapeLayer                *_snapLayer;   // single layer, path rebuilt
    CADisplayLink               *_linkBoxes;   // Fl0rk: displayLink → updateBoxes
    CADisplayLink               *_linkData;    // Fl0rk: displayLinkDATA → update_data
    NSArray<NSValue *>          *_boxesData;
    NSArray<FFPlayer *>         *_boxPlayers;  // parallel snapshot for HP/name
    CALayer                     *_dot;         // diagnostic: proves window visible
    CALayer                     *_testRect;    // #94 magenta center rect
    CALayer                     *_testCorner;  // #94 green corner square
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _boxLayers   = [NSMutableArray array];
        _hpBgLayers  = [NSMutableArray array];
        _hpLayers    = [NSMutableArray array];
        _nameLayers  = [NSMutableArray array];
        self.backgroundColor = [UIColor clearColor];
        self.opaque = NO;

        // Diagnostic center dot (always drawn when ESP on): if this is
        // visible over Free Fire the window/hosting works and any missing
        // boxes are a data problem, not a rendering one.
        _dot = [CALayer layer];
        _dot.backgroundColor = [UIColor redColor].CGColor;
        _dot.cornerRadius = 3.0;
        _dot.frame = CGRectMake(CGRectGetMidX(self.bounds) - 3,
                                CGRectGetMidY(self.bounds) - 3, 6, 6);
        [self.layer addSublayer:_dot];

        // #94 UNMISTAKABLE test pattern (visible = window compositing works):
        // magenta hollow rect at center + green square top-left.
        _testRect = [CALayer layer];
        _testRect.borderColor = [UIColor magentaColor].CGColor;
        _testRect.borderWidth = 4.0;
        _testRect.cornerRadius = 6.0;
        [self.layer addSublayer:_testRect];
        _testCorner = [CALayer layer];
        _testCorner.backgroundColor = [UIColor greenColor].CGColor;
        [self.layer addSublayer:_testCorner];

        _linkBoxes = [CADisplayLink displayLinkWithTarget:self selector:@selector(updateBoxes)];
        [_linkBoxes addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
        _linkData = [CADisplayLink displayLinkWithTarget:self selector:@selector(update_data)];
        [_linkData addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    if (self.superview) self.frame = self.superview.bounds;
    _dot.frame = CGRectMake(CGRectGetMidX(self.bounds) - 3,
                            CGRectGetMidY(self.bounds) - 3, 6, 6);
    _testRect.frame = CGRectMake(CGRectGetMidX(self.bounds) - 150,
                                 CGRectGetMidY(self.bounds) - 100, 300, 200);
    _testCorner.frame = CGRectMake(20, 20, 70, 70);
    [self updateBoxes];
}

- (void)setBoxes:(NSArray<NSValue *> *)boxes {
    _boxesData = [boxes copy];
    [self updateBoxes];
}

// ---- Fl0rk updateBoxes: apply CALayer pool (CATransaction no-animate) ----
- (void)updateBoxes {
    if (!self.window) return;
    NSUInteger count = _boxesData.count;
    FFConfig *cfg = [FFConfig shared];
    _dot.hidden = !cfg.espEnabled;
    _testRect.hidden = !cfg.espEnabled;
    _testCorner.hidden = !cfg.espEnabled;

    // #94 box coordinate diagnostic (1 per 15 s while boxes exist)
    if (count > 0) {
        static CFAbsoluteTime sBoxLogAt = 0;
        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        if (now - sBoxLogAt > 15.0) {
            sBoxLogAt = now;
            FFESPBox b0;
            [_boxesData[0] getValue:&b0];
            FFOLog([NSString stringWithFormat:
                @"box0=(%.0f,%.0f,%.0f,%.0f) view=%.0fx%.0f n=%lu",
                b0.x, b0.y, b0.width, b0.height,
                self.bounds.size.width, self.bounds.size.height,
                (unsigned long)count]);
        }
    }

    if (count == 0) {
        for (CALayer *l in _boxLayers)   [l removeFromSuperlayer];
        for (CALayer *l in _hpBgLayers)  [l removeFromSuperlayer];
        for (CALayer *l in _hpLayers)    [l removeFromSuperlayer];
        for (CATextLayer *l in _nameLayers) [l removeFromSuperlayer];
        [_boxLayers removeAllObjects];
        [_hpBgLayers removeAllObjects];
        [_hpLayers removeAllObjects];
        [_nameLayers removeAllObjects];
        _snapLayer.hidden = YES;
        return;
    }

    // --- box borders (Fl0rk: border 2pt, radius 3) ---
    while (_boxLayers.count < count) {
        CALayer *l = [CALayer layer];
        l.borderWidth = 2.0;
        l.cornerRadius = 3.0;
        [self.layer addSublayer:l];
        [_boxLayers addObject:l];
    }
    // --- health bars ---
    while (_hpBgLayers.count < count) {
        CALayer *bg = [CALayer layer];
        bg.backgroundColor = [UIColor colorWithWhite:0 alpha:0.5].CGColor;
        [self.layer addSublayer:bg];
        [_hpBgLayers addObject:bg];
        CALayer *fill = [CALayer layer];
        [self.layer addSublayer:fill];
        [_hpLayers addObject:fill];
    }
    // --- names ---
    while (_nameLayers.count < count) {
        CATextLayer *t = [CATextLayer layer];
        t.fontSize = 10;
        t.font = (__bridge CFTypeRef)[UIFont boldSystemFontOfSize:10];
        t.foregroundColor = [UIColor whiteColor].CGColor;
        t.alignmentMode = kCAAlignmentCenter;
        t.contentsScale = [UIScreen mainScreen].scale;
        [self.layer addSublayer:t];
        [_nameLayers addObject:t];
    }
    // --- snapline (single layer) ---
    if (!_snapLayer) {
        _snapLayer = [CAShapeLayer layer];
        _snapLayer.strokeColor = [UIColor colorWithRed:1 green:0.2 blue:0.2 alpha:0.7].CGColor;
        _snapLayer.lineWidth = 1.5;
        _snapLayer.fillColor = [UIColor clearColor].CGColor;
        [self.layer addSublayer:_snapLayer];
    }

    CGFloat VW = self.bounds.size.width, VH = self.bounds.size.height;
    UIBezierPath *snapPath = cfg.espSnapline ? [UIBezierPath bezierPath] : nil;

    for (NSUInteger i = 0; i < _boxLayers.count; i++) {
        CALayer *bl = _boxLayers[i];
        if (i >= count) { bl.hidden = YES; continue; }

        FFESPBox b;
        [_boxesData[i] getValue:&b];
        FFPlayer *p = (i < _boxPlayers.count) ? _boxPlayers[i] : nil;

        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        bl.hidden = NO;
        bl.frame = CGRectMake(b.x, b.y, b.width, b.height);
        bl.borderColor = b.mate
            ? [UIColor colorWithRed:0 green:0.45 blue:1 alpha:0.85].CGColor
            : [UIColor colorWithRed:1 green:0 blue:0 alpha:0.85].CGColor;

        // health bar (left of box)
        CALayer *hbg = _hpBgLayers[i], *hfl = _hpLayers[i];
        BOOL hpOn = cfg.espHealth && p && b.hasHp;
        hbg.hidden = !hpOn;
        hfl.hidden = !hpOn;
        if (hpOn) {
            CGFloat bx = b.x - 8, bw = 4;
            hbg.frame = CGRectMake(bx, b.y, bw, b.height);
            CGFloat fh = b.height * b.hpPct;
            hfl.frame = CGRectMake(bx, b.y + b.height - fh, bw, fh);
            hfl.backgroundColor = (b.hpPct > 0.5f ? [UIColor greenColor] :
                                   b.hpPct > 0.25f ? [UIColor yellowColor] :
                                   [UIColor redColor]).CGColor;
        }

        // name (above box)
        CATextLayer *nl = _nameLayers[i];
        BOOL nameOn = cfg.espName && p.name.length > 0;
        nl.hidden = !nameOn;
        if (nameOn) {
            nl.string = p.name;
            nl.frame = CGRectMake(b.x - 30, b.y - 14, b.width + 60, 13);
        }

        // snapline: screen bottom-center → box bottom-center
        if (snapPath) {
            [snapPath moveToPoint:CGPointMake(VW / 2, VH)];
            [snapPath addLineToPoint:CGPointMake(b.x + b.width / 2, b.y + b.height)];
        }
        [CATransaction commit];
    }

    if (cfg.espSnapline && snapPath) {
        _snapLayer.hidden = NO;
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        _snapLayer.path = snapPath.CGPath;
        [CATransaction commit];
    } else {
        _snapLayer.hidden = YES;
    }
}

// ---- Fl0rk update_data: build box array every frame ----
- (void)update_data {
    FFConfig *cfg = [FFConfig shared];
    NSArray<FFPlayer *> *players = [FFGame shared].players;
    FFGameReader *reader = [FFGameReader shared];
    [reader beginFrameVP];                       // refresh VP matrix (if probed)

    NSMutableArray<NSValue *> *boxes = [NSMutableArray arrayWithCapacity:16];
    NSMutableArray<FFPlayer *> *boxP  = [NSMutableArray arrayWithCapacity:16];

    CGFloat VW = self.bounds.size.width, VH = self.bounds.size.height;
    // #95: W2S target = LIVE view bounds (portrait over our app,
    // landscape over FF) — init-time max/min was always-landscape.
    if (VW > 1 && VH > 1) [reader setScreenW:(float)VW h:(float)VH];
    static int sOriTick = 0;
    if ((++sOriTick % 60) == 0) [[FFOverlay shared] syncOrientationIfForeground];
    if (cfg.espEnabled && players.count) {
        for (FFPlayer *p in players) {
            if (!p.alive) continue;
            // W2S: Fl0rk VP matrix when available, else our lookAt project:
            CGPoint h = [reader w2sX:p.headPos.x y:p.headPos.y z:p.headPos.z];
            CGPoint f = [reader w2sX:p.worldPos.x y:p.worldPos.y z:p.worldPos.z];
            if (!isfinite(h.x) || !isfinite(h.y) || !isfinite(f.x) || !isfinite(f.y)) continue;
            if (h.x < -100 || h.x > VW + 100 || h.y < -100 || h.y > VH + 100) continue;

            // Fl0rk has NO minimums: focal≈318px makes a1.6m player only
            // ~4px tall at140m / ~10px at50m — the old bh<10 gate culled
            // everyone beyond50m (#93). width = height/2 like Fl0rk.
            float bh = fabsf((float)(f.y - h.y));
            if (bh < 2) continue;
            float bw = bh * 0.5f;
            if (bw > 300) bw = 300;

            FFESPBox b;
            b.x = (float)(h.x - bw / 2);
            b.y = (float)h.y;
            b.width = bw;
            b.height = bh;
            b.mate = p.isTeammate ? 1 : 0;
            b.hasHp = (p.maxHp > 0) ? 1 : 0;
            b.hpPct = p.maxHp > 0 ? MIN(1.f, (float)p.hp / (float)p.maxHp) : 0.f;

            [boxes addObject:[NSValue valueWithBytes:&b objCType:@encode(FFESPBox)]];
            [boxP addObject:p];
        }
    }
    // Diagnostic: log ONLY on change (was3s repeat → spam)
    static NSInteger sLastN = -1, sLastP = -1;
    if ((NSInteger)boxes.count != sLastN || (NSInteger)players.count != sLastP) {
        sLastN = (NSInteger)boxes.count;
        sLastP = (NSInteger)players.count;
        FFOLog([NSString stringWithFormat:@"ESP boxes=%lu players=%lu",
                (unsigned long)boxes.count, (unsigned long)players.count]);
    }

    _boxPlayers = boxP;
    [self setBoxes:boxes];
}

- (void)dealloc {
    [_linkBoxes invalidate];
    [_linkData invalidate];
}

@end

// ============================================================
// FFSystemWindow — TrollSpeed/Fl0rk system-window trick
// ============================================================
@interface FFSystemWindow : UIWindow
@end
@implementation FFSystemWindow
+ (BOOL)_isSystemWindow { return YES; }
- (BOOL)_isWindowServerHostingManaged { return NO; }
- (BOOL)_isSecure { return YES; }
- (BOOL)_shouldCreateContextAsSecure { return YES; }
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event { return nil; }
@end

// ============================================================
// FFOverlay — singleton window manager (Fl0rk HUDMainApplication
// delegate structure: landscape window + SBS registration)
// ============================================================

// Fl0rk HUDLandscapeContainerViewController — the window's rootViewController
// MUST declare landscape: _setInterfaceOrientation: consults it, otherwise
// the window adopts our portrait app orientation and content lands off-screen.
@interface FFHUDContainerVC : UIViewController @end
@implementation FFHUDContainerVC
- (void)viewDidLoad { [super viewDidLoad]; self.view.backgroundColor = [UIColor clearColor]; }
// #95: All — the window is rebuilt portrait while our own app is front
// and landscape over Free Fire; a landscape-only mask fights portrait.
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return UIInterfaceOrientationMaskAll; }
- (BOOL)shouldAutorotate { return YES; }
- (UIInterfaceOrientation)preferredInterfaceOrientationForPresentation { return UIInterfaceOrientationLandscapeRight; }
@end

// internal selectors used by shared-init observers + FFESPView poll
@interface FFOverlay ()
- (UIInterfaceOrientation)currentOri;
- (void)rebuildToOrientation:(UIInterfaceOrientation)ori;
@end

@implementation FFOverlay {
    UIWindow *_window;
    FFESPView *_view;
    UIInterfaceOrientation _builtOri;   // orientation the geometry was built for
}

+ (instancetype)shared {
    static FFOverlay *inst;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        inst = [self new];
        // #95 lifecycle: entering background → build for the GAME
        // (Free Fire is landscape-only); returning to our own app →
        // rebuild for the actual interface orientation (portrait).
        NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
        [nc addObserverForName:UIApplicationDidEnterBackgroundNotification
                        object:nil queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *n) {
            [inst rebuildToOrientation:UIInterfaceOrientationLandscapeRight];
        }];
        [nc addObserverForName:UIApplicationWillEnterForegroundNotification
                        object:nil queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *n) {
            [inst rebuildToOrientation:[inst currentOri]];
        }];
    });
    return inst;
}

// Actual interface orientation (Fl0rk currentInterfaceOrientation, no force)
- (UIInterfaceOrientation)currentOri {
    UIInterfaceOrientation ori = UIInterfaceOrientationUnknown;
    if (@available(iOS 13.0, *)) {
        for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
            if ([s isKindOfClass:UIWindowScene.class]) {
                UIWindowScene *ws = (UIWindowScene *)s;
                if (ws.activationState == UISceneActivationStateForegroundActive ||
                    ws.activationState == UISceneActivationStateForegroundInactive) {
                    ori = ws.interfaceOrientation;
                    break;
                }
            }
        }
    }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    if (ori == UIInterfaceOrientationUnknown)
        ori = UIApplication.sharedApplication.statusBarOrientation;
#pragma clang diagnostic pop
    if (ori == UIInterfaceOrientationUnknown)
        ori = UIInterfaceOrientationLandscapeRight;
    return ori;
}

// Fl0rk geometry dance on the EXISTING window (frame → center →
// _setInterfaceOrientation: → transform → frame → layout pass) + re-register.
- (void)rebuildToOrientation:(UIInterfaceOrientation)ori {
    if (!self->_window) return;
    if (self->_builtOri == ori) return;
    self->_builtOri = ori;

    BOOL wantLandscape = UIInterfaceOrientationIsLandscape(ori);
    CGRect sb = UIScreen.mainScreen.bounds;
    CGFloat W = MAX(sb.size.width, sb.size.height);
    CGFloat H = MIN(sb.size.width, sb.size.height);
    CGRect frame = wantLandscape ? CGRectMake(0, 0, W, H) : CGRectMake(0, 0, H, W);

    UIWindow *win = self->_window;
    win.transform = CGAffineTransformIdentity;
    [win setFrame:frame];
    win.center = CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame));

    SEL setOrientSel = NSSelectorFromString(@"_setInterfaceOrientation:");
    if ([win respondsToSelector:setOrientSel]) {
        NSMethodSignature *sig = [win methodSignatureForSelector:setOrientSel];
        if (sig) {
            NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
            [inv setSelector:setOrientSel];
            [inv setTarget:win];
            NSInteger v = (NSInteger)ori;
            [inv setArgument:&v atIndex:2];
            [inv invoke];
        }
    }
    if (wantLandscape) {
        CGAffineTransform rot = (ori == UIInterfaceOrientationLandscapeLeft)
            ? CGAffineTransformMakeRotation(-M_PI_2)
            : CGAffineTransformMakeRotation(M_PI_2);
        win.transform = rot;
        win.frame = frame;
    }

    UIView *cv = win.rootViewController.view;
    [cv setNeedsLayout];
    [cv layoutIfNeeded];
    self->_view.frame = cv.bounds;

    [self registerWithSBS:3];
    FFOLog([NSString stringWithFormat:
        @"ORIENT rebuilt landscape=%d ori=%ld winF=%@ view=%@",
        wantLandscape, (long)ori, NSStringFromCGRect(win.frame),
        NSStringFromCGRect(self->_view.bounds)]);
}

// Foreground poll: our own app can rotate (portrait ⇄ landscape);
// queries are only reliable while foreground — background transitions
// are handled by the lifecycle observers above.
- (void)syncOrientationIfForeground {
    if (!self->_window) return;
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive)
        return;
    UIInterfaceOrientation cur = [self currentOri];
    if (cur != self->_builtOri) [self rebuildToOrientation:cur];
}

- (void)show {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_window) {
            self->_window.hidden = NO;
            [self registerWithSBS:3];
            return;
        }

        // #95: build for the ACTUAL orientation (portrait in our own app);
        // lifecycle observers + foreground poll keep it in sync afterwards.
        UIInterfaceOrientation ori = [self currentOri];

        FFHUDContainerVC *container = [[FFHUDContainerVC alloc] init];

        self->_view = [[FFESPView alloc] initWithFrame:CGRectZero];
        self->_view.translatesAutoresizingMaskIntoConstraints = NO;
        self->_view.backgroundColor = [UIColor clearColor];
        self->_view.opaque = NO;
        self->_view.userInteractionEnabled = NO;
        [container.view addSubview:self->_view];
        [NSLayoutConstraint activateConstraints:@[
            [self->_view.leadingAnchor constraintEqualToAnchor:container.view.leadingAnchor],
            [self->_view.trailingAnchor constraintEqualToAnchor:container.view.trailingAnchor],
            [self->_view.topAnchor constraintEqualToAnchor:container.view.topAnchor],
            [self->_view.bottomAnchor constraintEqualToAnchor:container.view.bottomAnchor]]];

        self->_window = [[FFSystemWindow alloc] initWithFrame:CGRectZero];
        [self->_window setRootViewController:container];
        self->_window.windowLevel = 10000010.0;
        self->_window.backgroundColor = [UIColor clearColor];
        self->_window.userInteractionEnabled = NO;
        self->_window.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;

        [self rebuildToOrientation:ori];   // geometry + SBS register + ORIENT log

        [self->_window setHidden:NO];
        [self->_window makeKeyAndVisible];

        FFOLog([NSString stringWithFormat:@"Overlay shown (Fl0rk structure, level=10000010, ori=%ld)",
                (long)ori]);

        // #94 one-shot structural dump → next log pinpoints display issues
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            unsigned int ctx = 0;
            SEL selCtx = NSSelectorFromString(@"_contextId");
            if (self->_window && [self->_window respondsToSelector:selCtx])
                ctx = ((unsigned int (*)(id, SEL))objc_msgSend)(self->_window, selCtx);
            FFOLog([NSString stringWithFormat:
                @"VIS hid=%d lev=%.0f winF=%@ winB=%@ tf=(%.2f,%.2f) rvc=%d "
                @"viewF=%@ sup=%p dotSup=%d ctx=%u",
                self->_window.hidden, self->_window.windowLevel,
                NSStringFromCGRect(self->_window.frame),
                NSStringFromCGRect(self->_window.bounds),
                self->_window.transform.a, self->_window.transform.b,
                self->_window.rootViewController ? 1 : 0,
                self->_view ? NSStringFromCGRect(self->_view.frame) : @"nil",
                self->_view.superview,
                self->_view ? (self->_view.layer.sublayers.count > 0 ? 1 : 0) : 0,
                ctx]);
        });
    });
}

// SBSAccessibilityWindowHostingController — Fl0rk registerWindowWithContextID:
- (void)registerWithSBS:(int)attemptsLeft {
    dispatch_async(dispatch_get_main_queue(), ^{
        Class cls = objc_getClass("SBSAccessibilityWindowHostingController");
        if (!cls) {
            dlopen("/System/Library/PrivateFrameworks/SpringBoardServices.framework/SpringBoardServices",
                   RTLD_LAZY);
            cls = objc_getClass("SBSAccessibilityWindowHostingController");
        }
        if (!cls) {
            FFOLog(@"SBS host class missing (window only visible in-app)");
            return;
        }

        id host = [[cls alloc] init];
        unsigned int ctx = 0;
        SEL selCtx = NSSelectorFromString(@"_contextId");
        if (self->_window && [self->_window respondsToSelector:selCtx]) {
            ctx = ((unsigned int (*)(id, SEL))objc_msgSend)(self->_window, selCtx);
        }
        double lvl = self->_window ? self->_window.windowLevel : 10000010.0;
        SEL selReg = NSSelectorFromString(@"registerWindowWithContextID:atLevel:");

        if (ctx != 0 && [host respondsToSelector:selReg]) {
            ((void (*)(id, SEL, unsigned int, double))objc_msgSend)(host, selReg, ctx, lvl);
            FFOLog([NSString stringWithFormat:@"SBS registered ctx=%u lvl=%.0f", ctx, lvl]);
            return;
        }
        if (attemptsLeft > 0 && ctx == 0) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                [self registerWithSBS:attemptsLeft - 1];
            });
            return;
        }
        FFOLog([NSString stringWithFormat:@"SBS register FAILED ctx=%u", ctx]);
    });
}

- (void)hide {
    dispatch_async(dispatch_get_main_queue(), ^{
        self->_window.hidden = YES;
        FFOLog(@"Overlay hidden");
    });
}

- (void)drawPlayers:(NSArray *)players {
    // Fl0rk structure: update_data (@60fps) pulls [FFGame shared].players
    // itself; this method stays for API compat only. Clearing when ESP is
    // OFF is handled by the cfg.espEnabled gate inside update_data.
    (void)players;
}

@end
