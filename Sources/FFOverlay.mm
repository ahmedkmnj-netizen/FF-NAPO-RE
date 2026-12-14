#import "FFOverlay.h"
#import <CoreText/CoreText.h>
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
#import "FFMemory.h"   // #126 perf readCount
#import "FFConfig.h"

// Route overlay diagnostics to the UI log (NSLog never reaches the panel)
static void FFOLog(NSString *msg) {
    void (^h)(NSString *) = [FFGameReader shared].logHandler;
    if (h) h(msg);
    else NSLog(@"%@", msg);
}

// #129 ONE serial thread: update_data (ALL memory reads + w2s math)
// and the aim tick share this queue; the main thread only paints the
// swapped snapshot. Timer-on-serial-queue coalesces missed ticks
// naturally — the pump can never pile up.
dispatch_queue_t FFESPQueue(void) {
    static dispatch_queue_t q;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        q = dispatch_queue_create("napo.esp.frame", DISPATCH_QUEUE_SERIAL);
    });
    return q;
}

// #131: bone resolution runs OFF the frame queue — refreshBones walks
// 3 bones (≈6-15 ms) inline and the boneMap diag (10 walks ≈10-20 ms)
// hitched ESP frames on the shared serial queue. Side queue; the aim
// tick re-reads the struct next cycle (worst case one stale frame).
dispatch_queue_t FFESPBoneQueue(void) {
    static dispatch_queue_t q;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        q = dispatch_queue_create("napo.esp.bone", DISPATCH_QUEUE_SERIAL);
    });
    return q;
}

// ============================================================
// Fl0rk ESP structure (esp/drawing_view/esp.mm):
//   ESPBox → NSValue array → CALayer pool, dual CADisplayLink
//   (update_data builds boxes @60fps, ONE drawRect applies — #99).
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
- (void)update_data;
@end

@implementation FFESPView {
    dispatch_source_t            _pump;        // #97 single 60 Hz GCD timer
    NSArray<NSValue *>          *_boxesData;
    NSArray<FFPlayer *>         *_boxPlayers;  // parallel snapshot for HP/name
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.opaque = NO;
        self.contentMode = UIViewContentModeRedraw;

        // #97 single 60 Hz pump (CADisplayLink throttles when the app is
        // backgrounded → choppy ESP; GCD timers keep firing with audio bg).
        _pump = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
                                        FFESPQueue());   // #129 off main
        dispatch_source_set_timer(_pump, dispatch_time(DISPATCH_TIME_NOW, 0),
                                  NSEC_PER_SEC / 60, NSEC_PER_SEC / 240);
        __weak FFESPView *wself = self;
        dispatch_source_set_event_handler(_pump, ^{
            FFESPView *s = wself;
            if (!s) return;
            if (!s.window) return;
            @autoreleasepool {   // #126 NSValue/NSString churn per frame
                [s update_data]; // builds boxes → setNeedsDisplay → drawRect
            }
        });
        dispatch_resume(_pump);
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    if (self.superview) self.frame = self.superview.bounds;
    [self setNeedsDisplay];
}

- (void)setBoxes:(NSArray<NSValue *> *)boxes {
    _boxesData = [boxes copy];
    [self setNeedsDisplay];   // #99 single drawRect pass (no layer pools)
}

// #129 called on MAIN from FFESPQueue: swap the built snapshot, then
// repaint. drawRect keeps reading main-thread-owned ivars only — the
// bg queue never touches UIKit beyond this handoff.
- (void)applyFramePlayers:(NSArray<FFPlayer *> *)players
                   boxes:(NSArray<NSValue *> *)boxes {
    _boxPlayers = players;
    _boxesData = [boxes copy];
    [self setNeedsDisplay];
}

// ---- #99 SINGLE-STREAM RENDER: box + snapline + HP + name + FOV in ONE
// drawRect pass. The old code kept 4 CALayer pools + CATextLayers and
// committed dozens of layer changes per frame (the ESP weight). Each
// frame repaints ONLY the current player list, so name/HP/box disappear
// the instant a target dies or vanishes — auto-clear by construction.
- (void)drawRect:(CGRect)rect {
    [super drawRect:rect];
    FFConfig *cfg = [FFConfig shared];
    if (!cfg.espEnabled) return;
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGFloat VW = self.bounds.size.width, VH = self.bounds.size.height;
    if (VW < 1 || VH < 1) return;

    // FOV circle (was _fovLayer) — radius = aimFov° fraction of short side
    CGFloat r = (cfg.aimFov / 90.f) * MIN(VW, VH);
    if (r > MIN(VW, VH) * 0.48f) r = MIN(VW, VH) * 0.48f;
    CGRect fc = CGRectMake(VW * 0.5 - r, VH * 0.5 - r, r * 2, r * 2);
    CGContextSetStrokeColorWithColor(ctx,
        [UIColor colorWithRed:0 green:0.85 blue:1 alpha:0.75].CGColor);
    CGContextSetLineWidth(ctx, 1.5);
    CGContextStrokeEllipseInRect(ctx, fc);

    NSUInteger count = _boxesData.count;
    if (count == 0) return;

    // Grouped paths by color — one stroke/fill commit per color
    UIBezierPath *red  = [UIBezierPath bezierPath];  // enemy boxes + snaplines
    UIBezierPath *blue = [UIBezierPath bezierPath];  // teammate boxes
    UIBezierPath *hpBg = [UIBezierPath bezierPath];
    UIBezierPath *hpG  = [UIBezierPath bezierPath];
    UIBezierPath *hpY  = [UIBezierPath bezierPath];
    UIBezierPath *hpR  = [UIBezierPath bezierPath];
    red.lineWidth = 2.0;
    blue.lineWidth = 2.0;

    for (NSUInteger i = 0; i < count; i++) {
        FFESPBox b;
        [_boxesData[i] getValue:&b];
        FFPlayer *p = (i < _boxPlayers.count) ? _boxPlayers[i] : nil;

        UIBezierPath *bp = b.mate ? blue : red;
        [bp appendPath:[UIBezierPath bezierPathWithRoundedRect:
            CGRectMake(b.x, b.y, b.width, b.height) cornerRadius:3]];

        // snapline: screen bottom-center → box bottom-center (same red pass)
        if (cfg.espSnapline) {
            [red moveToPoint:CGPointMake(VW / 2, VH)];
            [red addLineToPoint:CGPointMake(b.x + b.width / 2,
                                            b.y + b.height)];
        }

        // health bar (left of box): bg + ratio-colored fill
        FFPlayer *pp = p;
        if (cfg.espHealth && pp && b.hasHp) {
            CGFloat bx = b.x - 8, bw = 4;
            [hpBg appendPath:[UIBezierPath bezierPathWithRect:
                CGRectMake(bx, b.y, bw, b.height)]];
            CGFloat fh = b.height * b.hpPct;
            UIBezierPath *fill = [UIBezierPath bezierPathWithRect:
                CGRectMake(bx, b.y + b.height - fh, bw, fh)];
            if (b.hpPct > 0.5f)      [hpG appendPath:fill];
            else if (b.hpPct > 0.25f) [hpY appendPath:fill];
            else                     [hpR appendPath:fill];
        }

        // name above box — drawn straight into this pass (was CATextLayer)
        if (cfg.espName && pp.name.length > 0) {
            // #102: cache a shaped CTLine per name — laying out text with
            // NSString drawAtPoint every frame was the render hot path.
            static NSMutableDictionary *lc = nil;
            static dispatch_once_t once;
            dispatch_once(&once, ^{ lc = [NSMutableDictionary dictionary]; });
            CTLineRef line = (__bridge CTLineRef)lc[pp.name];
            if (!line) {
                if (lc.count > 64) [lc removeAllObjects];
                NSDictionary *attr = @{
                    (__bridge NSString *)kCTFontAttributeName:
                        [UIFont boldSystemFontOfSize:10],
                    (__bridge NSString *)kCTForegroundColorAttributeName:
                        [UIColor whiteColor],
                    (__bridge NSString *)kCTStrokeWidthAttributeName: @(-2.0),
                    (__bridge NSString *)kCTStrokeColorAttributeName:
                        [UIColor blackColor]
                };
                NSAttributedString *as = [[NSAttributedString alloc]
                    initWithString:pp.name attributes:attr];
                line = CTLineCreateWithAttributedString(
                    (__bridge CFAttributedStringRef)as);
                if (line) {
                    lc[pp.name] = (__bridge id)line;
                    CFRelease(line);
                }
            }
            if (line) {
                CGFloat ascent = 0, descent = 0, leading = 0;
                double tw = CTLineGetTypographicBounds(line, &ascent,
                                                        &descent, &leading);
                CGFloat nx = b.x + b.width / 2 - (CGFloat)tw / 2;
                if (nx < 2) nx = 2;
                if (nx + tw > VW - 2) nx = VW - 2 - tw;
                CGFloat ny = b.y - 15;
                if (ny < 0) ny = 0;
                // #125: UIKit's context has a y-flipped CTM — CTLineDraw
                // renders glyphs upside-down without a flipped text matrix.
                // scale(1,-1) turns glyphs y-down so the CTM flips them
                // upright; baseline stays at ny+ascent so the line occupies
                // [ny, ny+ascent] above the box.
                CGContextSetTextMatrix(ctx, CGAffineTransformMakeScale(1.0, -1.0));
                CGContextSetTextPosition(ctx, nx, ny + ascent);
                CTLineDraw(line, ctx);
            }
        }
    }

    // One stroke/fill per color — four commits total for the whole frame
    [[UIColor colorWithRed:1 green:0 blue:0 alpha:0.85] setStroke];
    [red stroke];
    [[UIColor colorWithRed:0 green:0.45 blue:1 alpha:0.85] setStroke];
    [blue stroke];
    [[UIColor colorWithWhite:0 alpha:0.5] setFill];
    [hpBg fill];
    [[UIColor greenColor] setFill];   [hpG fill];
    [[UIColor yellowColor] setFill];  [hpY fill];
    [[UIColor redColor] setFill];     [hpR fill];
}

// ---- Fl0rk update_data: build box array every frame ----
- (void)update_data {
    CFAbsoluteTime tUp0 = CFAbsoluteTimeGetCurrent();   // #126 perf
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
    // #104 draw-time all-mate guard: if EVERYONE is flagged mate the
    // flags are wrong (FFA/training share TeamColorStr) — draw them all.
    BOOL allMateFrame = (players.count > 1);
    if (allMateFrame) {
        for (FFPlayer *ap in players) if (!ap.isTeammate) { allMateFrame = NO; break; }
    }
    // #131: ESP OFF + aim ON → 10 Hz warm refresh (caches stay hot:
    // no cold-scan spike when ESP is re-enabled; aim-only also gets
    // fresh positions instead of the 0.5 s scan cadence).
    if (!cfg.espEnabled && players.count && cfg.aimEnabled) {
        static int sWarmTick = 0;
        if ((sWarmTick++ % 6) == 0) [reader refreshFrame:players];
    }
    if (cfg.espEnabled && players.count) {
        [reader refreshFrame:players];   // #98 positions/HP/death @60Hz
        for (FFPlayer *p in players) {
            if (!p.alive) continue;
            // #129 NO teammate ESP (user: "xoá esp đồng đội, ko esp
            // đồng đội"). Flags decode correctly (UTF-16 TeamColorStr)
            // so this hides exactly the squad; allMateFrame still shows
            // everyone when colors are indistinguishable (FFA/training).
            if (p.isTeammate && !allMateFrame) continue;
            // W2S: Fl0rk VP matrix when available, else our lookAt project:
            CGPoint h = [reader w2sX:p.headPos.x y:p.headPos.y z:p.headPos.z];
            CGPoint f = [reader w2sX:p.worldPos.x y:p.worldPos.y z:p.worldPos.z];
            if (!isfinite(h.x) || !isfinite(h.y) || !isfinite(f.x) || !isfinite(f.y)) continue;
            if (h.x < -100 || h.x > VW + 100 || h.y < -100 || h.y > VH + 100) continue;

            // Fl0rk has NO minimums: focal≈318px makes a1.6m player only
            // ~4px tall at140m / ~10px at50m — the old bh<10 gate culled
            // everyone beyond50m (#93). width = height/2 like Fl0rk.
            float bh = fabsf((float)(f.y - h.y));
            if (bh < 2) continue;   // #127 reverted — real cause was the
            float bw = bh * 0.5f;   // projection (see projWhy), not range
            if (bw > 300) bw = 300;

            // #99: refresh aim target screen coords at render rate — they
            // were only set by the 0.5s scan → aimbot chased stale pixels.
            p.headScreenX = (float)h.x;
            p.headScreenY = (float)h.y;

            FFESPBox b;
            b.x = (float)(h.x - bw / 2);
            b.y = (float)h.y;
            b.width = bw;
            b.height = bh;
            b.mate = (p.isTeammate && !allMateFrame) ? 1 : 0;
            b.hasHp = (p.maxHp > 0) ? 1 : 0;
            b.hpPct = p.maxHp > 0 ? MIN(1.f, (float)p.hp / (float)p.maxHp) : 0.f;

            [boxes addObject:[NSValue valueWithBytes:&b objCType:@encode(FFESPBox)]];
            [boxP addObject:p];
        }
    }
    // #99 log smoothing: boxes= change-only + ≥2s gap (the0/1 flapping
    // near screen edges spammed ~10 lines/s and lagged the log panel)
    static NSInteger sLastN = -1, sLastP = -1;
    static CFAbsoluteTime sBoxesLogAt = 0;
    CFAbsoluteTime tNow = CFAbsoluteTimeGetCurrent();
    if (((NSInteger)boxes.count != sLastN || (NSInteger)players.count != sLastP)
        && tNow - sBoxesLogAt > 2.0) {
        sBoxesLogAt = tNow;
        sLastN = (NSInteger)boxes.count;
        sLastP = (NSInteger)players.count;
        FFOLog([NSString stringWithFormat:@"ESP boxes=%lu players=%lu",
                (unsigned long)boxes.count, (unsigned long)players.count]);
    }

    // #103: WHY blank? one line per ≥5 s with per-gate counts — nails
    // any remaining lookAt-phase blanks in the next user log.
    BOOL computedBlank = (cfg.espEnabled && boxes.count == 0 && players.count > 2);
    // #126: gate counts computed on EVERY blank frame (the log stays
    // 5 s throttled) — the hold rule needs oN/wN live to kill ghosts.
    int dN = 0, mN = 0, wN = 0, oN = 0, bN = 0;
    if (computedBlank) {
        for (FFPlayer *p in players) {
            if (!p.alive) { dN++; continue; }
            if (p.isTeammate && !allMateFrame) { mN++; continue; }
            CGPoint hh = [reader w2sX:p.headPos.x y:p.headPos.y z:p.headPos.z];
            CGPoint ff = [reader w2sX:p.worldPos.x y:p.worldPos.y z:p.worldPos.z];
            if (!isfinite(hh.x) || !isfinite(hh.y) || hh.x < -9990) { wN++; continue; }
            if (hh.x < -100 || hh.x > VW + 100 || hh.y < -100 || hh.y > VH + 100) { oN++; continue; }
            if (fabsf((float)(ff.y - hh.y)) < 2) bN++;
        }
    }
    static CFAbsoluteTime sBlankLogAt = 0;
    if (computedBlank && tNow - sBlankLogAt > 5.0) {
        sBlankLogAt = tNow;
        float eye3[3] = {0, 0, 0};
        [reader camEye:eye3];
        FFOLog([NSString stringWithFormat:
            @"ESP blank: dead=%d mate=%d w2s=%d off=%d bh=%d vpStale=%d why=%d eye=(%.0f,%.0f,%.0f)",
            dN, mN, wN, oN, bN, [reader vpIsStale], [reader projWhy],
            eye3[0], eye3[1], eye3[2]]);
    }

    // #103 keep-last: a transient blank frame reuses the previous boxes
    // so the ESP NEVER visibly disappears. #126 anti-ghost: NO hold when
    // players merely left the screen (fast pan, oN>0) or the camera eye
    // jumped >3 m; window shortened 1.2 → 0.6 s.
    static NSArray<NSValue *>  *sHoldBoxes = nil;
    static NSArray<FFPlayer *> *sHoldPlayers = nil;
    static CFAbsoluteTime sHoldAt = 0;
    static float sHoldCam[3] = {0, 0, 0};
    NSArray<NSValue *>  *renderBoxes  = boxes;
    NSArray<FFPlayer *> *renderPlayers = boxP;
    float ce[3] = {0, 0, 0};
    [reader camEye:ce];
    BOOL camJump = (fabsf(ce[0] - sHoldCam[0]) + fabsf(ce[1] - sHoldCam[1]) +
                    fabsf(ce[2] - sHoldCam[2])) > 3.0f;
    if (computedBlank && sHoldBoxes.count > 0 && tNow - sHoldAt < 0.6 &&
        oN == 0 && dN < (int)players.count && !camJump) {
        renderBoxes = sHoldBoxes;
        renderPlayers = sHoldPlayers;
        static CFAbsoluteTime sHoldLogAt = 0;
        if (tNow - sHoldLogAt > 5.0) {
            sHoldLogAt = tNow;
            FFOLog([NSString stringWithFormat:@"ESP held last %lu boxes (blank frame)",
                    (unsigned long)sHoldBoxes.count]);
        }
    } else if (boxes.count > 0) {
        sHoldBoxes = boxes;
        sHoldPlayers = boxP;
        sHoldAt = tNow;
        sHoldCam[0] = ce[0]; sHoldCam[1] = ce[1]; sHoldCam[2] = ce[2];
    }

    // #100 VP self-heal: a bad probed matrix blanks EVERY box while
    // players exist (log saw: VP accepted → boxes=0 players=7). If that
    // persists >2 s, drop the matrix → lookAt fallback + reprobe.
    static CFAbsoluteTime sAllBlanked = 0;
    if (cfg.espEnabled && computedBlank) {
        if (sAllBlanked == 0) sAllBlanked = tNow;
        else if (tNow - sAllBlanked > 2.0 && oN == 0) {
            // #130 drop ONLY on true projection failure (nobody merely
            // off-screen): the 11:34 log dropped good matrices right
            // after off=1..4 blanks (fast pan) → reprobe gap →
            // cascading "VP dropped / held last N boxes" bursts.
            sAllBlanked = 0;
            [reader dropVP];   // logs itself only when a VP was active
        }
    } else {
        sAllBlanked = 0;
    }

    // #94 box coordinate diagnostic (1 per 15 s while boxes exist)
    if (boxes.count > 0) {
        static CFAbsoluteTime sBox0At = 0;
        if (tNow - sBox0At > 15.0) {
            sBox0At = tNow;
            FFESPBox b0;
            [boxes[0] getValue:&b0];
            FFOLog([NSString stringWithFormat:
                @"box0=(%.0f,%.0f,%.0f,%.0f) view=%.0fx%.0f n=%lu",
                b0.x, b0.y, b0.width, b0.height,
                self.bounds.size.width, self.bounds.size.height,
                (unsigned long)boxes.count]);
        }
    }

    // #126 perf: update_data duration + vm_read rate (1 line / 10 s)
    static CFAbsoluteTime sPerfAt = 0;
    static uint64_t sPerfRc = 0;
    if (tNow - sPerfAt > 10.0) {
        uint64_t rc = [[FFMemory shared] readCount];
        FFOLog([NSString stringWithFormat:
            @"perf: up=%.2fms reads=%llu/s boxes=%lu",
            (tNow - tUp0) * 1000.0,
            (unsigned long long)((rc - sPerfRc) / 10),
            (unsigned long)boxes.count]);
        sPerfAt = tNow;
        sPerfRc = rc;
    }

    // #129 hand the snapshot to the MAIN thread for painting only —
    // this whole method now runs on FFESPQueue (reads never touch main).
    NSArray<FFPlayer *> *rp = renderPlayers;
    NSArray<NSValue *>  *rb = renderBoxes;
    __weak FFESPView *ws = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        [ws applyFramePlayers:rp boxes:rb];
    });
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
