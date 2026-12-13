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
    CAShapeLayer                *_fovLayer;    // #97 aim-FOV circle (center)
    dispatch_source_t            _pump;        // #97 single 60 Hz GCD timer
    NSArray<NSValue *>          *_boxesData;
    NSArray<FFPlayer *>         *_boxPlayers;  // parallel snapshot for HP/name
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

        // #97 FOV circle (replaces the magenta test rect): radius follows
        // the aimFov slider (5–60° → fraction of the short screen side).
        _fovLayer = [CAShapeLayer layer];
        _fovLayer.strokeColor = [UIColor colorWithRed:0 green:0.85 blue:1 alpha:0.75].CGColor;
        _fovLayer.fillColor = [UIColor clearColor].CGColor;
        _fovLayer.lineWidth = 1.5;
        [self.layer addSublayer:_fovLayer];

        // #97 single 60 Hz pump (CADisplayLink throttles when the app is
        // backgrounded → choppy ESP; GCD timers keep firing with audio bg).
        _pump = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
                                        dispatch_get_main_queue());
        dispatch_source_set_timer(_pump, dispatch_time(DISPATCH_TIME_NOW, 0),
                                  NSEC_PER_SEC / 60, NSEC_PER_SEC / 240);
        __weak FFESPView *wself = self;
        dispatch_source_set_event_handler(_pump, ^{
            FFESPView *s = wself;
            if (!s) return;
            if (!s.window) return;
            [s update_data];   // chains setBoxes → updateBoxes
        });
        dispatch_resume(_pump);
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    if (self.superview) self.frame = self.superview.bounds;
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

    // #97 FOV circle — center, radius = aimFov° as a fraction of the
    // short side (15° → ~70px, 60° → ~276px on a 414pt screen).
    CGFloat VW0 = self.bounds.size.width, VH0 = self.bounds.size.height;
    _fovLayer.hidden = !cfg.espEnabled;
    if (!_fovLayer.hidden && VW0 > 1 && VH0 > 1) {
        CGFloat r = (cfg.aimFov / 90.f) * MIN(VW0, VH0);
        if (r > MIN(VW0, VH0) * 0.48f) r = MIN(VW0, VH0) * 0.48f;
        CGRect fc = CGRectMake(VW0 * 0.5 - r, VH0 * 0.5 - r, r * 2, r * 2);
        if (!CGRectEqualToRect(_fovLayer.frame, fc)) {
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            _fovLayer.frame = fc;
            _fovLayer.path = [UIBezierPath bezierPathWithOvalInRect:
                              CGRectMake(0, 0, fc.size.width, fc.size.height)].CGPath;
            [CATransaction commit];
        }
    }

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
        CGRect nf = CGRectMake(b.x, b.y, b.width, b.height);
        if (!CGRectEqualToRect(bl.frame, nf)) bl.frame = nf;   // #97 change-only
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
            CGRect nh = CGRectMake(bx, b.y, bw, b.height);
            if (!CGRectEqualToRect(hbg.frame, nh)) hbg.frame = nh;
            CGFloat fh = b.height * b.hpPct;
            CGRect nf2 = CGRectMake(bx, b.y + b.height - fh, bw, fh);
            if (!CGRectEqualToRect(hfl.frame, nf2)) hfl.frame = nf2;
            hfl.backgroundColor = (b.hpPct > 0.5f ? [UIColor greenColor] :
                                   b.hpPct > 0.25f ? [UIColor yellowColor] :
                                   [UIColor redColor]).CGColor;
        }

        // name (above box)
        CATextLayer *nl = _nameLayers[i];
        BOOL nameOn = cfg.espName && p.name.length > 0;
        nl.hidden = !nameOn;
        if (nameOn) {
            // #97 change-only: re-assigning string every frame forces a
            // CATextLayer text re-render (the main ESP lag source).
            if (![nl.string isEqual:p.name]) nl.string = p.name;
            // #96 wider label: bw+60 clipped long names to ~1 char on
            // small boxes; give text room on both sides.
            CGRect nn = CGRectMake(b.x - 45, b.y - 16, b.width + 90, 14);
            if (!CGRectEqualToRect(nl.frame, nn)) nl.frame = nn;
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
    if (cfg.espEnabled && players.count) {
        [reader refreshFrame:players];   // #98 positions/HP/death @60Hz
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
    if (_pump) dispatch_source_cancel(_pump);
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
// #97: SpringBoard-side pass-through — a hosted window that participates
// in hit-testing eats the whole screen (TheBall/TrollSpeed lesson).
- (BOOL)_ignoresHitTest { return YES; }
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
// #96: LOCKED landscape — the window is always built landscape (user
// directive: ESP on → landscape immediately); mask matches.
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return UIInterfaceOrientationMaskLandscape; }
- (BOOL)shouldAutorotate { return YES; }
- (UIInterfaceOrientation)preferredInterfaceOrientationForPresentation { return UIInterfaceOrientationLandscapeRight; }
@end

@implementation FFOverlay {
    UIWindow *_window;
    FFESPView *_view;
}

+ (instancetype)shared {
    static FFOverlay *inst;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ inst = [self new]; });
    return inst;
}

- (void)show {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_window) {
            self->_window.hidden = NO;
            [self registerWithSBS:3];
            return;
        }

        // #96 LOCKED LANDSCAPE (user directive): ESP is landscape the
        // moment it's toggled on. Identity transform + _setInterfaceOrientation:
        // ONLY — the rotation dance transposed box coordinates ("lệch").
        UIInterfaceOrientation ori = UIInterfaceOrientationLandscapeRight;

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

        // geometry: landscape frame + _setInterfaceOrientation:, NO rotation
        CGRect sb = UIScreen.mainScreen.bounds;
        CGFloat W = MAX(sb.size.width, sb.size.height);
        CGFloat H = MIN(sb.size.width, sb.size.height);
        CGRect frame = CGRectMake(0, 0, W, H);
        [self->_window setFrame:frame];
        self->_window.center = CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame));

        SEL setOrientSel = NSSelectorFromString(@"_setInterfaceOrientation:");
        if ([self->_window respondsToSelector:setOrientSel]) {
            NSMethodSignature *sig = [self->_window methodSignatureForSelector:setOrientSel];
            if (sig) {
                NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
                [inv setSelector:setOrientSel];
                [inv setTarget:self->_window];
                NSInteger v = (NSInteger)ori;
                [inv setArgument:&v atIndex:2];
                [inv invoke];
            }
        }

        [container.view setNeedsLayout];
        [container.view layoutIfNeeded];
        self->_view.frame = container.view.bounds;

        [self->_window setHidden:NO];
        [self->_window makeKeyAndVisible];
        [self registerWithSBS:3];

        FFOLog([NSString stringWithFormat:@"Overlay shown (LOCKED landscape, level=10000010, ori=%ld)",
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
