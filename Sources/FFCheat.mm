#import "FFCheat.h"
#import "FFCore.h"
#import "FFGame.h"
#import "FFGameReader.h"
#import "FFMemory.h"
#import "FFConfig.h"
#import "FFOffsets.h"
#import <AVFoundation/AVFoundation.h>
#include <math.h>
#include <unistd.h>
#include <stdatomic.h>
// #129 shared serial ESP/aim queue (defined in FFOverlay.mm)
dispatch_queue_t FFESPQueue(void);
dispatch_queue_t FFESPBoneQueue(void);

// Forward
@interface FFOverlay : NSObject
+ (instancetype)shared;
- (void)show;
- (void)hide;
- (void)drawPlayers:(NSArray *)players;
@end

@interface FFTouch : NSObject
+ (instancetype)shared;
- (void)tapAt:(CGPoint)pt;
- (void)moveTo:(CGPoint)pt;
@end

@implementation FFCheat {
    NSTimer *_tickTimer;
    NSTimer *_aimTimer;
    AVAudioPlayer *_keepAudio;   // silent loop = background keep-alive (no dialog)
}

// ============================================================
// Silent-audio keep-alive: iOS suspends us the moment the app
// backgrounds UNLESS a background mode is active — location is
// aimbot-only by design (#61, no dialog for ESP-only users), so a
// silent looping WAV with the `audio` background mode keeps the
// process (and the SBS-hosted overlay) committing frames over Free
// Fire. MixWithOthers → game audio untouched.
// ============================================================
static NSData *FFSilentWAVData(void) {
    uint32_t sr = 44100, dataLen = 44100, v;
    uint16_t u;
    NSMutableData *d = [NSMutableData dataWithCapacity:44 + dataLen];
    [d appendBytes:"RIFF" length:4];
    v = 36 + dataLen; [d appendBytes:&v length:4];
    [d appendBytes:"WAVEfmt " length:8];
    v = 16;  [d appendBytes:&v length:4];
    u = 1;   [d appendBytes:&u length:2];     // PCM
    u = 1;   [d appendBytes:&u length:2];     // mono
    v = sr;  [d appendBytes:&v length:4];     // 44100 Hz
    v = sr * 2; [d appendBytes:&v length:4];  // byte rate
    u = 2;   [d appendBytes:&u length:2];     // block align
    u = 16;  [d appendBytes:&u length:2];     // bits/sample
    [d appendBytes:"data" length:4];
    v = dataLen; [d appendBytes:&v length:4];
    [d increaseLengthBy:dataLen];             // 0.5 s of silence (zeros)
    return d;
}

- (void)startKeepAlive {
    NSError *err = nil;
    AVAudioSession *sess = [AVAudioSession sharedInstance];
    [sess setCategory:AVAudioSessionCategoryPlayback
          withOptions:AVAudioSessionCategoryOptionMixWithOthers error:&err];
    [sess setActive:YES error:&err];
    if (!_keepAudio) {
        _keepAudio = [[AVAudioPlayer alloc] initWithData:FFSilentWAVData() error:&err];
        _keepAudio.numberOfLoops = -1;
    }
    [_keepAudio play];
    void (^h)(NSString *) = [FFGameReader shared].logHandler;
    if (h) h(@"Silent audio keep-alive ON — overlay stays alive over Free Fire");
}

- (void)stopKeepAlive {
    [_keepAudio stop];
    _keepAudio = nil;
}

+ (instancetype)shared {
    static FFCheat *inst;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ inst = [self new]; });
    return inst;
}

- (instancetype)init {
    if (self = [super init]) {
        _espEnabled = YES;
        _aimEnabled = NO;
        _aimFov = 15.0;
        _aimSmooth = 3.0;
        _aimTeamCheck = YES;
    }
    return self;
}

- (void)start {
    if (_running) return;

    NSLog(@"[FFCheat] Starting...");

    // In-process IL2CPP resolve only works INSIDE the game process.
    // External mode (this app): FFGameReader resolves via metadata scan —
    // do NOT abort here or overlay/aim never start (6r root cause).
    if (![[FFGame shared] resolve]) {
        NSLog(@"[FFCheat] external mode: reader-driven (no in-process IL2CPP)");
    }

    _running = YES;

    // Background keep-alive FIRST — without it iOS suspends the app the
    // moment it backgrounds and the overlay freezes invisible over FF.
    [self startKeepAlive];

    // Show overlay
    [[FFOverlay shared] show];
    
    // Start tick timers
    _tickTimer = [NSTimer scheduledTimerWithTimeInterval:0.033
        target:self selector:@selector(tick) userInfo:nil repeats:YES];
    _aimTimer = [NSTimer scheduledTimerWithTimeInterval:0.033
        target:self selector:@selector(aimTick) userInfo:nil repeats:YES];

    // NOTE: parent-death monitor REMOVED — standalone iOS apps always have
    // ppid == 1 (launchd), so the old `cur == 1 → exit(0)` self-killed the
    // app ~2s after pressing Start (6s-r crash report).
    NSLog(@"[FFCheat] Started OK");
}

- (void)stop {
    _running = NO;
    [_tickTimer invalidate];
    [_aimTimer invalidate];
    [self stopKeepAlive];
    [[FFOverlay shared] hide];
    NSLog(@"[FFCheat] Stopped");
}

// ============================================================
// TICK: đọc game state + draw ESP
// ============================================================
- (void)tick {
    if (!_running) return;

    @autoreleasepool {
        // Legacy in-process update (no-op when not running inside the game)
        if ([FFGame shared].matchInstance) {
            [[FFGame shared] update];
        }

        // ESP draw — players array is refreshed by FFEntry.tick (reader path)
        FFConfig *cfg = [FFConfig shared];
        if (cfg.espEnabled) {
            [[FFOverlay shared] drawPlayers:[FFGame shared].players];
        }
    }
}

// ============================================================
// AIM TICK (6r): pick target on screen, then MEMORY-WRITE the
// local player's aim quaternion (Player.m_CurrentAimRotation @0x1A8C).
// Touch injection from an external app never reaches another app
// on iOS — writing the game's own aim state is the working path.
// ============================================================
- (void)aimTick {
    if (!_running) return;
    FFConfig *cfg = [FFConfig shared];
    if (!cfg.aimEnabled) return;
    // #130 FIXED deadlock: #129 put atomic_store AFTER the body inside
    // the block, but any early `return` in the body exits the BLOCK and
    // skips it — the first pre-match tick (players.count==0) latched
    // sAimBusy=1 forever → ZERO aimTrig/Aim scan/Aim lock lines for
    // the whole 11:34 session. The body now lives in its own method:
    // returns only leave that method, and the store always runs.
    static atomic_int sAimBusy;
    if (atomic_exchange(&sAimBusy, 1)) return;
    dispatch_async(FFESPQueue(), ^{
        [self aimTickWork];
        atomic_store(&sAimBusy, 0);
    });
}

- (void)aimTickWork {
    FFConfig *cfg = [FFConfig shared];
    @autoreleasepool {
        FFGameReader *reader = [FFGameReader shared];
        NSArray<FFPlayer *> *players = [FFGame shared].players;
        if (players.count == 0) return;

        FFPlayer *lp = [reader localPlayer];
        if (!lp || !lp.alive) return;

        // #128: lock ONLY while the trigger is live — fire button held
        // or HUD aim/ads state ("khoá tâm vào bộ phận cơ thể địch khi
        // tôi bắn hoặc nhắm"). Idle keeps a 1 Hz aimTrig diag so the
        // next test log shows exactly what the game reports.
        int trigAim = 0;
        BOOL trigFire = [reader readFireState:&trigAim];
        if (!trigFire && trigAim <= 0) {
            static CFAbsoluteTime sAimTrgAt = 0;
            CFAbsoluteTime tG = CFAbsoluteTimeGetCurrent();
            if (tG - sAimTrgAt > 1.0) {
                sAimTrgAt = tG;
                void (^hg)(NSString *) = reader.logHandler;
                if (hg) hg([NSString stringWithFormat:
                    @"aimTrig: fire=%d ads=%d (idle — lock gated)", trigFire, trigAim]);
            }
            return;
        }

        // #99: the app UI is portrait → UIScreen bounds = {414,736} →
        // center was (207,368) while the ESP view is landscape (368,207)
        // → every target sat OUTSIDE the FOV radius → aimbot never fired
        // ("aimbot không có tác dụng lúc bật"). Landscape-locked app:
        // cx = MAX/2, cy = MIN/2 — correct in either bound order.
        CGRect sb = [UIScreen mainScreen].bounds;
        CGFloat W = MAX(sb.size.width, sb.size.height);
        CGFloat H = MIN(sb.size.width, sb.size.height);
        CGPoint screenCenter = CGPointMake(W / 2, H / 2);
        [reader setScreenW:(float)W h:(float)H];
        [reader beginFrameVP];   // #100 matrix refresh even if ESP draw off

        FFPlayer *best = nil;
        float bestDist = 1e9f;
        float bestWorld = 1e9f;
        // #132 sticky near-first lock (applied after the loop)
        static uint64_t sAimLockAd = 0;
        FFPlayer *lockP = nil;
        float lockDist = 1e9f, lockWorld = 1e9f;
        // #100 SAME formula as the on-screen FOV circle ((aimFov/90)*short
        // side): the old H/2-based radius was HALF the drawn circle → the
        // user aimed inside the circle and still got no lock ("aimbot
        // không hoạt động").
        float fovPx = MAX(cfg.aimFov, 1.f) * (float)MIN(W, H) / 90.0f;

        // #104: same all-mate guard as ESP — wrong YES flags must not
        // blind the aimbot (FFA/training: everyone shares TeamColorStr).
        BOOL allMateAim = (players.count > 1);
        if (allMateAim) {
            for (FFPlayer *ap in players) if (!ap.isTeammate) { allMateAim = NO; break; }
        }
        for (FFPlayer *p in players) {
            if (!p.alive) continue;
            if (p.address == lp.address) continue;   // #106 never lock SELF
            if (cfg.aimTeamCheck && p.isTeammate && !allMateAim) continue;
            if (cfg.espMaxDistance > 0 && p.distance > cfg.espMaxDistance) continue;
            // Project the head directly at aim rate — stored headScreen
            // coords were scan-rate (0.5 s) and absent with ESP off.
            CGPoint hs = [reader w2sX:p.headPos.x y:p.headPos.y z:p.headPos.z];
            if (!isfinite(hs.x) || !isfinite(hs.y) || hs.x < -9990.f) continue;
            float dx = (float)hs.x - (float)screenCenter.x;
            float dy = (float)hs.y - (float)screenCenter.y;
            float dist = sqrtf(dx * dx + dy * dy);
            if (dist > fovPx) continue;
            // #132 NEAR-FIRST (user: "ưu tiên aim enemy ở gần trước
            // xa sau"): WORLD distance decides, screen distance only
            // breaks ties. Old screen-nearest flickered between close
            // enemies under recoil → aim fought itself ("lúc bắn súng
            // aim ko hoạt động" — punch = manual aim = stable lock).
            if (!best || p.distance < bestWorld ||
                (p.distance == bestWorld && dist < bestDist)) {
                best = p; bestWorld = p.distance; bestDist = dist;
            }
            if (p.address == sAimLockAd) {
                lockP = p; lockDist = dist; lockWorld = p.distance;
            }
        }
        // #132 sticky: keep the previous target while it stays within
        // 15% of the nearest candidate (anti-flicker); a clearly
        // closer enemy takes over.
        if (lockP && best && lockP != best &&
            lockWorld <= bestWorld * 1.15f) {
            best = lockP; bestDist = lockDist; bestWorld = lockWorld;
        }
        sAimLockAd = best ? best.address : 0;
        if (!best) {
            // #100 visible diagnosis: why nothing locked (rate-limited)
            static CFAbsoluteTime sAimScanAt = 0;
            CFAbsoluteTime tS = CFAbsoluteTimeGetCurrent();
            if (tS - sAimScanAt > 5.0) {
                sAimScanAt = tS;
                void (^h0)(NSString *) = [FFGameReader shared].logHandler;
                if (h0) h0([NSString stringWithFormat:
                    @"Aim scan: n=%lu inFov=0 fov=%.0fpx center=(%.0f,%.0f)",
                    (unsigned long)players.count, fovPx,
                    screenCenter.x, screenCenter.y]);
            }
            return;
        }

        // #129 bone mapping probe (rate-limited inside) — verifies the
        // 0x6D0/0x6E0/0x6D8 head/chest/neck heights on the live body.
        [reader boneMapDiag:best];

        // #129 REAL BONES: refresh the target's bone cache at 5 Hz
        // (aimTick 30 Hz / 6) and re-base by the live worldPos delta
        // every tick — anatomically exact head/neck/chest with no extra
        // reads per frame. Fallback = the old approx offsets.
        static uint64_t sBoneAddr = 0;
        static int sBonePhase = 0;
        if (best.address != sBoneAddr || (sBonePhase++ % 6) == 0) {
            // #131 bones OFF the esp queue — inline refreshBones
            // (3 posExt walks ≈6-15 ms) + boneMap (10 walks ≈10-20 ms)
            // were hitching ESP frames on the shared serial queue.
            // Parallel serial queue; struct re-read next tick (worst
            // case one stale frame — delta rebase fixes translation).
            FFPlayer *bp = best;
            dispatch_async(FFESPBoneQueue(), ^{
                [reader refreshBones:bp];
            });
            sBoneAddr = best.address;
        }
        FFVector3 tgt = best.headPos;
        int ab = cfg.aimBone;   // 0 head, 1 chest, 2 body, 3 neck
        if (ab == 2) {
            tgt = best.worldPos;
            tgt.y += 0.9f;   // #131 body = torso height, not the feet
        } else {
            int bi = (ab == 1) ? 1 : (ab == 3) ? 2 : 0;
            if (best.bones.ok[bi]) {
                tgt.x = best.bones.pos[bi].x +
                        (best.worldPos.x - best.bones.ref.x);
                tgt.y = best.bones.pos[bi].y +
                        (best.worldPos.y - best.bones.ref.y);
                tgt.z = best.bones.pos[bi].z +
                        (best.worldPos.z - best.bones.ref.z);
            } else if (bi == 2) {
                tgt = best.worldPos; tgt.y += 1.42f;   // neck approx
            } else if (bi == 1) {
                tgt = best.chestPos;                   // chest approx
            }
        }

        FFVector3 src = lp.headPos;   // eye level ≈ head
        float f[3] = {tgt.x - src.x, tgt.y - src.y, tgt.z - src.z};
        float fl = sqrtf(f[0]*f[0] + f[1]*f[1] + f[2]*f[2]);
        if (fl < 0.5f) return;
        f[0] /= fl; f[1] /= fl; f[2] /= fl;

        // Unity world direction → quaternion (qY(yaw) ⊗ qX(pitch))
        float yaw = atan2f(f[0], f[2]);
        float pitch = asinf(f[1] > 1.f ? 1.f : (f[1] < -1.f ? -1.f : f[1]));
        float cy = cosf(yaw * 0.5f), sy = sinf(yaw * 0.5f);
        float cp = cosf(pitch * 0.5f), sp = sinf(pitch * 0.5f);
        float tq[4] = { cy * sp, sy * cp, -sy * sp, cy * cp };

        // Smooth: nlerp toward target from current aim rotation
        float cur[4] = {0, 0, 0, 1};
        FFMemory *mem = [FFMemory shared];
        uint64_t aimAddr = lp.address + OFF_PLAYER_AIM_QUAT;
        [mem read:aimAddr to:cur size:16];
        float dot = cur[0]*tq[0] + cur[1]*tq[1] + cur[2]*tq[2] + cur[3]*tq[3];
        if (dot < 0) { for (int i = 0; i < 4; i++) tq[i] = -tq[i]; }
        float t = 1.0f / MAX(cfg.aimSmooth, 1.0f);
        // #132 final-approach snap — under ~24 px stop easing and
        // close hard ("aim vẫn chưa đủ chặt").
        if (bestDist < 24.f) t = MAX(t, 0.55f);
        float q[4];
        for (int i = 0; i < 4; i++) q[i] = cur[i] + (tq[i] - cur[i]) * t;
        float ql = sqrtf(q[0]*q[0] + q[1]*q[1] + q[2]*q[2] + q[3]*q[3]);
        if (ql < 1e-6f) return;
        for (int i = 0; i < 4; i++) q[i] /= ql;

        void (^h)(NSString *) = [FFGameReader shared].logHandler;
        if ([mem write:aimAddr from:q size:16]) {
            // #99: visible, rate-limited lock log — NSLog never reaches
            // the panel, so aim activity was invisible during testing.
            static CFAbsoluteTime sAimLogAt = 0;
            CFAbsoluteTime tA = CFAbsoluteTimeGetCurrent();
            if (tA - sAimLogAt > 2.0) {
                sAimLogAt = tA;
                if (h) h([NSString stringWithFormat:
                    @"Aim lock: %dm off-center %.0fpx fov=%.0fpx yaw=%.0f f=%d a=%d",
                    (int)fl, bestDist, fovPx, yaw * 180.f / 3.1415926f,
                    trigFire, trigAim]);
            }
        } else {
            static CFAbsoluteTime sAimFailAt = 0;
            CFAbsoluteTime tB = CFAbsoluteTimeGetCurrent();
            if (tB - sAimFailAt > 5.0) {
                sAimFailAt = tB;
                if (h) h([NSString stringWithFormat:
                    @"Aim write FAILED @0x%llX", aimAddr]);
            }
            NSLog(@"[Aim] write FAILED to 0x%llX", aimAddr);
        }
    }
}

@end
