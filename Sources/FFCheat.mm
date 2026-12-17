#import "FFCheat.h"
#import "FFCore.h"
#import "FFGame.h"
#import "FFGameReader.h"
#import "FFMemory.h"
#import "FFConfig.h"
#import "FFOffsets.h"
#import "FFAim.h"
#import <AVFoundation/AVFoundation.h>
#include <math.h>
#include <unistd.h>
#include <stdatomic.h>
#ifndef MIN
#define MIN(a,b) ((a)<(b)?(a):(b))
#endif
#ifndef MAX
#define MAX(a,b) ((a)>(b)?(a):(b))
#endif
// #129 shared serial ESP/aim queue (defined in FFOverlay.mm)
dispatch_queue_t FFESPQueue(void);
dispatch_queue_t FFESPBoneQueue(void);
dispatch_queue_t FFAimQueue(void);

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
    // #136: aim at 60 Hz (was 30 Hz) — a 33 ms write interval is
    // half the frame budget and reads as "aim giật"; the tick is cheap
    // (1-3 reads + 1 write) and runs on its own queue.
    _aimTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 / 60.0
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
// AIM TICK — chọn mục tiêu trên màn hình rồi GHI bộ nhớ trạng thái
// aim của local player. Touch injection từ app ngoài không tới được
// process khác trên iOS, nên đường ghi state của chính game là đường
// duy nhất (đây là lý do aim "không ăn" với kiểu inject cấy).
//
// #136 — 5 thay đổi cốt lõi:
//  1) tick 60 Hz trên queue RIÊNG (trước đây 30 Hz và xếp sau frame
//     ESP trên cùng queue → write tới trễ, aim giật/lệch)
//  2) mặc định aim luôn chạy khi bật, không phụ thuộc hoàn toàn vào
//     probe fire/ADS (probe dựa vào classScan, hay hỏng → aim câm)
//  3) slerp có giới hạn tốc độ + deadband snap: không quay vòng quanh
//     đích, không overshoot khi đến gần
//  4) ghi 3 kênh: quaternion (chính), rotate-direction (dự phòng khi
//     game ghi đè), counter (bắt engine nhận rotation mới)
//  5) đọc ngược ngay sau khi ghi để biết giá trị có "dính" không
// ============================================================
- (void)aimTick {
    if (!_running) return;
    FFConfig *cfg = [FFConfig shared];
    if (!cfg.aimEnabled) return;
    // #130: single-flight guard — drop the tick if the previous one is
    // still running instead of queueing a backlog.
    static atomic_int sAimBusy;
    if (atomic_exchange(&sAimBusy, 1)) return;
    dispatch_async(FFAimQueue(), ^{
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

        CFAbsoluteTime nowT = CFAbsoluteTimeGetCurrent();

        // ---- engagement ------------------------------------------------
        // #143: aimbot engages ONLY while SHOOTING — the fire signal
        // (m_FireController.IsButtonDown + m_CrossHairCtrl.m_IsFiring),
        // never the ADS/scope flag (scoping alone must not aim), never
        // always-on. A short firing-hold window rides through a single
        // recoil/telemetry flap so a burst is never cut off mid-way —
        // #152 shortens it to 0.30 s so the bot steers right up to the
        // release and stops at the window boundary, never after. The old
        // 1.25 s window was the reported "stuck after firing" cause.
        // The old always-on default is gone (#143).
        int trigAim = 0;
        BOOL trigFire = NO;
        // #152: aim must STOP the moment the shot ends. Sample the fire
        // signal EVERY tick while engaged (or within 1 s of the last
        // live trigger) so the release is seen on the very next tick —
        // the old 3-tick sample left 2-3 unseen ticks of always-on aiming.
        // Only in a fully-idle streak (no live trigger in >1 s) do we
        // slow the probe to 1-in-4 (the classScan-resolved klass is
        // cheap to re-check but the read should not run every tick for
        // no benefit).
        static BOOL sTrigFire = NO;
        static int sTrigAim = 0;
        static CFAbsoluteTime sLastTrigger = 0;
        static CFAbsoluteTime sAimStart = 0;
        static BOOL  sSawTrigger = NO;
        static CFAbsoluteTime sAimIdleLog = 0;
        static CFAbsoluteTime sFallbackLog = 0;
        static int sIdleTick = 0;
        BOOL engagedOrRecent = (nowT - sLastTrigger) < 1.0f;
        if (engagedOrRecent || (sIdleTick++ % 4) == 0) {
            trigFire = [reader readFireState:&trigAim];
            sTrigFire = trigFire;
            sTrigAim = trigAim;
        } else {
            trigFire = sTrigFire;
            trigAim = sTrigAim;
        }
        if (sAimStart == 0) { sAimStart = nowT; }
        BOOL liveTrigger = (trigFire);   // firing only — no always-on, no scope-open gate
        if (liveTrigger) {
            sLastTrigger = nowT;
            sSawTrigger = YES;
        }
        // #144: 1.25 s → 0.30 s. The old window kept the bot steering
        // for a full 1.25 s after the trigger dropped, which the user
        // read as "aim stuck after firing". 0.3 s rides through a
        // single recoil/telemetry flap without exceeding the shot-end.
        BOOL firingWindow = (nowT - sLastTrigger) < 0.30f;
        if (firingWindow) {
            // #143: aim is gated STRICTLY on the firing window — no
            // always-on mode. Inside the window the aimbot steers.
        } else {
            // Idle: aim is GATED — it engages only while shooting. If the
            // trigger probe is completely dead (no fire/ADS state ever
            // observed, e.g. classScan never resolved), log loudly once so
            // the user knows to check the scan — aim stays OFF rather
            // than silently never-gated. This is the fix for "aim aimlock
            // luôn bật".
            if (!sSawTrigger && nowT - sAimStart > 3.0) {
                if (nowT - sFallbackLog > 5.0) {
                    sFallbackLog = nowT;
                    void (^h)(NSString *) = reader.logHandler;
                    if (h) h(@"aim: trigger probe never fired — staying gated (check classScan / install)");
                }
            } else {
                if (nowT - sAimIdleLog > 1.0) {
                    sAimIdleLog = nowT;
                    void (^h)(NSString *) = reader.logHandler;
                    if (h) h([NSString stringWithFormat:
                        @"aim idle: fire=%d ads=%d (gated)", trigFire, trigAim]);
                }
            }
            return;
        }

        // ---- screen geometry ------------------------------------------
        // #99: landscape-locked app → centre is (MAX/2, MIN/2). The old
        // portrait centre (207,368) put every target outside the cone.
        CGRect sb = [UIScreen mainScreen].bounds;
        CGFloat W = MAX(sb.size.width, sb.size.height);
        CGFloat H = MIN(sb.size.width, sb.size.height);
        CGPoint screenCenter = CGPointMake(W / 2, H / 2);
        [reader setScreenW:(float)W h:(float)H];
        // beginFrameVP re-reads the whole 16-float VP matrix; the ESP
        // pump already refreshes it at 60 Hz, so sample it at 30 Hz here
        // (the scoped zoom is eased, 30 Hz is imperceptible).
        static int sVpTick = 0;
        if ((sVpTick++ & 1) == 0) [reader beginFrameVP];

        // ---- #136 quaternion convention calibration -------------------
        // Unity stores pitch positive = looking DOWN, so a target above
        // the crosshair needs a NEGATIVE pitch. Some builds (or a
        // re-purposed field) use the opposite sign. Rather than guess,
        // compare the quaternion the game currently holds with the look
        // direction taken from the validated VP matrix (fallback:
        // m_CurrentRotateDirection) and pick the sign that reproduces it.
        // Runs once per session.
        static int sPitchSign = 0;
        static BOOL sPitchCalibTried = NO;
        // Chỉ dò khi không ngắm: khi scope mở, quaternion aim có thể
        // lệch khỏi hướng nhìn (ADS offset) → so sánh sẽ sai dấu.
        if (sPitchSign == 0 && !sPitchCalibTried && cfg.aimPitchSign == 0 &&
            ![reader adsActive]) {
            sPitchCalibTried = YES;
            float vf[3] = {0.f, 0.f, 0.f};
            BOOL haveV = [reader viewForward:vf];
            if (!haveV) {
                FFMemory *cm = [FFMemory shared];
                float rd[3] = {0.f, 0.f, 0.f};
                if ([cm read:lp.address + OFF_PLAYER_ROTATE_DIR to:rd size:12] &&
                    isfinite(rd[0]) && isfinite(rd[1]) && isfinite(rd[2])) {
                    float rl = sqrtf(rd[0]*rd[0] + rd[1]*rd[1] + rd[2]*rd[2]);
                    if (rl > 1e-3f) {
                        vf[0] = rd[0]/rl; vf[1] = rd[1]/rl; vf[2] = rd[2]/rl;
                        haveV = YES;
                    }
                }
            }
            if (haveV) {
                float qc[4] = {0.f, 0.f, 0.f, 1.f};
                if ([[FFMemory shared] read:lp.address + OFF_PLAYER_AIM_QUAT
                                        to:qc size:16]) {
                    float ql = sqrtf(qc[0]*qc[0] + qc[1]*qc[1] + qc[2]*qc[2] + qc[3]*qc[3]);
                    if (ql > 0.5f && ql < 2.f) {
                        for (int i = 0; i < 4; i++) qc[i] /= ql;
                        FFAimVec3 u = [FFAim forwardFromQuat:qc];
                        // forwardFromQuat là nghịch đảo của
                        // quatFromDir(..., -1). Nếu nó trả về đúng hướng
                        // nhìn hiện tại (u.y cùng dấu vf.y) thì quaternion
                        // của game dùng convention Unity (pitch dương =
                        // nhìn xuống) → pitchSign = -1. Ngược dấu → đảo.
                        if (fabsf(vf[1]) > 0.05f)
                            sPitchSign = (u.y * vf[1] > 0.f) ? -1 : 1;
                    }
                }
            }
            if (sPitchSign == 0) sPitchSign = -1;
            void (^hCal)(NSString *) = reader.logHandler;
            if (hCal)
                hCal([NSString stringWithFormat:@"aim: quaternion pitchSign=%d (auto)", sPitchSign]);
        }
        int pitchSign = (cfg.aimPitchSign != 0) ? cfg.aimPitchSign : sPitchSign;
        // #135: while scoped the same ANGLE covers zs× more pixels, so the
        // lock radius and the circle drawn by FFOverlay must both scale.
        float fovPx = [reader aimRadiusPxForFov:cfg.aimFov
                                         width:(float)W
                                        height:(float)H];

        // #104: all-mate guard (FFA/training share TeamColorStr).
        BOOL allMateAim = (players.count > 1);
        if (allMateAim) {
            for (FFPlayer *ap in players) if (!ap.isTeammate) { allMateAim = NO; break; }
        }

        FFPlayer *best = nil;
        float bestDist = 1e9f;
        float bestWorld = 1e9f;
        // #132 sticky near-first lock (applied after the loop)
        static uint64_t sAimLockAd = 0;
        FFPlayer *lockP = nil;
        float lockDist = 1e9f, lockWorld = 1e9f;

        // #150: per-gate rejection counters — the aimbot's "where is the
        // aim steered" answer lives in these. Logged ~1 Hz.
        int rAlive = 0, rSelf = 0, rMate = 0, rFar = 0, rOff = 0, rCone = 0, rOK = 0;

        for (FFPlayer *p in players) {
            if (!p.alive) { rAlive++; continue; }
            if (p.address == lp.address) { rSelf++; continue; }   // never lock SELF
            if (cfg.aimTeamCheck && p.isTeammate && !allMateAim) { rMate++; continue; }
            // Eye→target distance recomputed from live positions (the
            // cached p.distance is only refreshed by the 2 Hz scan; a
            // stale value could pick the wrong of two close enemies).
            float wdx = p.worldPos.x - lp.headPos.x;
            float wdy = p.worldPos.y - lp.headPos.y;
            float wdz = p.worldPos.z - lp.headPos.z;
            float pDist = sqrtf(wdx * wdx + wdy * wdy + wdz * wdz);
            if (cfg.espMaxDistance > 0 && pDist > cfg.espMaxDistance) { rFar++; continue; }
            // Project at aim rate — stored headScreen coords were scan-rate
            // (0.5 s) and absent with ESP off. #152: project the ESP-box
            // center (worldPos + 0.8 m), NOT the head (worldPos + 1.6 m).
            // Projecting the head degree-indexed a prone/crouched enemy
            // way above its true body and pushed it out of the cone —
            // exactly the reported "aim hits the head sometimes, elsewhere
            // other times, worst while lying down". The quat is still
            // aimed at the head; only the cone/screen-distance gate uses
            // the box center (same number the ESP box draws).
            CGPoint hs = [reader w2sX:p.worldPos.x y:p.worldPos.y + 0.8f z:p.worldPos.z];
            if (!isfinite(hs.x) || !isfinite(hs.y) || hs.x < -9990.f) { rOff++; continue; }
            float dx = (float)hs.x - (float)screenCenter.x;
            float dy = (float)hs.y - (float)screenCenter.y;
            float dist = sqrtf(dx * dx + dy * dy);
            if (dist > fovPx) { rCone++; continue; }
            rOK++;
            // #132 NEAR-FIRST (world distance decides; screen distance
            // only breaks ties) — screen-nearest flickered between close
            // enemies under recoil.
            // #141: compare LIVE eye→target distance, not the 0.5 s-stale
            // cached p.distance (that is what picked the wrong target and
            // dragged the aim off-center against a moving enemy).
            if (!best || pDist < bestWorld ||
                (pDist == bestWorld && dist < bestDist)) {
                best = p; bestWorld = pDist; bestDist = dist;
            }
            if (p.address == sAimLockAd) {
                lockP = p; lockDist = dist; lockWorld = pDist;
            }
        }
        // #132 sticky: keep the previous target while it stays within
        // 15% of the nearest candidate (anti-flicker); a clearly closer
        // enemy takes over.
        // #138: while scoped the same world distance fits into much
        // fewer pixels — tighten the anti-flicker allowance so the
        // lock does NOT drift to a second enemy under the zoom.
        BOOL scoped = [reader scopedViewActive]; // #144: YES while scoped
        float stickyPct = scoped ? 1.04f : 1.15f;
        if (lockP && best && lockP != best &&
            lockWorld <= bestWorld * stickyPct) {
            best = lockP; bestDist = lockDist; bestWorld = lockWorld;
        }
        sAimLockAd = best ? best.address : 0;
        // #137 recoil hold: a shot kicks the view down, which can push the
        // target just outside the aim cone for a frame or two. Returning
        // immediately then reads as "the aimbot stopped after the shot".
        // Keep steering at the last locked target while it is still alive
        // (short cap — #152: this must not defeat the stop-after-fire).
        static uint64_t sHoldAd = 0;
        static CFAbsoluteTime sHoldAt = 0;
        int heldTarget = 0;
        if (best) {
            sHoldAd = best.address;
            sHoldAt = nowT;
        } else if (sHoldAd && nowT - sHoldAt <= 0.40f) {
            for (FFPlayer *p in players) {
                if (p.address == sHoldAd && p.alive) { best = p; heldTarget = 1; break; }
            }
            if (best) {
                CGPoint hh = [reader w2sX:best.worldPos.x y:best.worldPos.y + 0.8f z:best.worldPos.z];
                if (isfinite(hh.x) && isfinite(hh.y) && hh.x > -9990.f)
                    bestDist = sqrtf((hh.x - screenCenter.x) * (hh.x - screenCenter.x) +
                                     (hh.y - screenCenter.y) * (hh.y - screenCenter.y));
            }
        }
        if (!best) {
            // #100 visible diagnosis: why nothing locked (rate-limited)
            static CFAbsoluteTime sAimScanAt = 0;
            CFAbsoluteTime tS = CFAbsoluteTimeGetCurrent();
            if (tS - sAimScanAt > 5.0) {
                sAimScanAt = tS;
                void (^h0)(NSString *) = [FFGameReader shared].logHandler;
                if (h0) h0([NSString stringWithFormat:
                    @"Aim scan: n=%lu inFov=0 fov=%.0fpx center=(%.0f,%.0f) z=%.2f gate=%d ads=%d",
                    (unsigned long)players.count, fovPx,
                    screenCenter.x, screenCenter.y, (double)[reader effectiveZoom],
                    1, trigAim]);
            }
            return;
        }

        // #144 bones UNSUPPORTED in v1.135.2 (semantics of the
        // 0x718-0x768 ITransformNode fields unknown) — boneMapDiag /
        // refreshBones are one-time stubs (they log once per session,
        // then no-op). The approx offsets (+1.6 head / +1.15 chest /
        // +1.42 neck) carry the aim.
        [reader boneMapDiag:best];
        // (refreshBones intentionally not dispatched — v1.135.2 bones are
        // unresolvable; see refreshBones in FFGameReader.mm)
        FFVector3 tgt = best.headPos;
        int ab = cfg.aimBone;   // 0 head, 1 chest, 2 body, 3 neck
        if (ab == 2) {
            tgt = best.worldPos;
            tgt.y += 0.9f;   // #131 body = torso height, not the feet
        } else {
            int bi = (ab == 1) ? 1 : (ab == 3) ? 2 : 0;
            if (best.bones.ok[bi]) {
                tgt.x = best.bones.pos[bi].x + (best.worldPos.x - best.bones.ref.x);
                tgt.y = best.bones.pos[bi].y + (best.worldPos.y - best.bones.ref.y);
                tgt.z = best.bones.pos[bi].z + (best.worldPos.z - best.bones.ref.z);
            } else if (bi == 2) {
                tgt = best.worldPos; tgt.y += 1.42f;   // neck approx
            } else if (bi == 1) {
                tgt = best.chestPos;                   // chest approx
            }
        }

        // ---- direction + quaternion ------------------------------------
        // #150: aim from the ACTUAL camera eye when the pose walk is valid
        // (lying down / crouch / scope all read the same source the game's
        // crosshair uses). worldPos+1.6 is kept only as the dead-pose fallback.
        FFVector3 src = lp.headPos;   // eye level ≈ head
        if ([reader camPoseValid]) {
            // camEye: writes a 3-float array (x,y,z).
            float camXYZ[3] = {0.f, 0.f, 0.f};
            [reader camEye:camXYZ];
            if (isfinite(camXYZ[0]) && isfinite(camXYZ[1]) && isfinite(camXYZ[2]) &&
                (fabsf(camXYZ[0]) > 0.01f || fabsf(camXYZ[1]) > 0.01f || fabsf(camXYZ[2]) > 0.01f)) {
                src.x = camXYZ[0]; src.y = camXYZ[1]; src.z = camXYZ[2];
            }
        }
        FFAimVec3 dir = {tgt.x - src.x, tgt.y - src.y, tgt.z - src.z};
        float fl = sqrtf(dir.x * dir.x + dir.y * dir.y + dir.z * dir.z);
        if (fl < 0.5f) return;
        dir.x /= fl; dir.y /= fl; dir.z /= fl;
        float tq[4];
        [FFAim quatFromDir:dir pitchSign:pitchSign out:tq];

        FFMemory *mem = [FFMemory shared];
        uint64_t aimAddr = lp.address + OFF_PLAYER_AIM_QUAT;
        float cur[4] = {0.f, 0.f, 0.f, 1.f};
        if (![mem read:aimAddr to:cur size:16]) {
            static CFAbsoluteTime sAimRdFail = 0;
            if (nowT - sAimRdFail > 5.0) {
                sAimRdFail = nowT;
                void (^h)(NSString *) = reader.logHandler;
                if (h) h([NSString stringWithFormat:
                    @"Aim read FAILED @0x%llX", aimAddr]);
            }
            return;
        }
        float cn = sqrtf(cur[0]*cur[0] + cur[1]*cur[1] + cur[2]*cur[2] + cur[3]*cur[3]);
        if (!(cn > 0.5f && cn < 2.f)) { cur[0] = 0.f; cur[1] = 0.f; cur[2] = 0.f; cur[3] = 1.f; }

        // ---- smoothing: slerp, capped turn rate, snap deadband --------
        static CFAbsoluteTime sAimLast = 0;
        float dt = nowT - sAimLast;
        sAimLast = nowT;
        if (dt < 1.f / 240.f) dt = 1.f / 240.f;
        if (dt > 1.f / 20.f) dt = 1.f / 20.f;

        float err = [FFAim angleBetween:cur target:tq];
        // "Smooth" = fraction of the remaining angle closed per tick
        // (1/3 with the default 3.0 — same as before the fix).
        float step = err / MAX(cfg.aimSmooth, 1.f);
        // Hard turn-rate ceiling: a single huge delta is what makes aim
        // visibly "teleport" and then snap back (game clamps it).
        float cap = cfg.aimMaxTurnRate * 3.14159265358979f / 180.f * dt;
        if (step > cap) step = cap;
        // Deadband: once inside the snap radius, write the target exactly
        // — this is what stops the aim from orbiting a head.
        if (err <= cfg.aimSnapDeg * 3.14159265358979f / 180.f)
            step = err + 0.0005f;
        float q[4];
        [FFAim slerpStep:cur target:tq maxStep:step out:q];

        // ---- write + verify -------------------------------------------
        static uint64_t sAimAddr = 0;
        static float sAimLastQ[4] = {0.f, 0.f, 0.f, 0.f};
        static BOOL sAimStuck = NO;
        BOOL sameAddr = (sAimAddr == aimAddr);
        if (!sameAddr) { sAimStuck = NO; sAimAddr = aimAddr; }
        BOOL identical = sameAddr &&
            fabsf(sAimLastQ[0] - q[0]) < 1e-5f &&
            fabsf(sAimLastQ[1] - q[1]) < 1e-5f &&
            fabsf(sAimLastQ[2] - q[2]) < 1e-5f &&
            fabsf(sAimLastQ[3] - q[3]) < 1e-5f;
        // Chỉ được bỏ qua lần ghi khi giá trị vừa ghi vẫn còn nằm
        // nguyên trong bộ nhớ (game không ghi đè) — nếu game ghi đè mỗi
        // frame thì phải ghi lại liên tục.
        BOOL canSkip = NO;
        int wroteThisTick = 0;
        if (identical && sAimStuck) {
            float rbSkip[4] = {0.f, 0.f, 0.f, 0.f};
            canSkip = [mem read:aimAddr to:rbSkip size:16] &&
                fabsf(rbSkip[0] - q[0]) < 5e-3f &&
                fabsf(rbSkip[1] - q[1]) < 5e-3f &&
                fabsf(rbSkip[2] - q[2]) < 5e-3f &&
                fabsf(rbSkip[3] - q[3]) < 5e-3f;
            if (!canSkip) sAimStuck = NO;
        }
        if (!canSkip) {
            if (![mem write:aimAddr from:q size:16]) {
                static CFAbsoluteTime sAimFailAt = 0;
                if (nowT - sAimFailAt > 5.0) {
                    sAimFailAt = nowT;
                    void (^h)(NSString *) = reader.logHandler;
                    if (h) h([NSString stringWithFormat:
                        @"Aim write FAILED @0x%llX", aimAddr]);
                }
                NSLog(@"[Aim] write FAILED to 0x%llX", aimAddr);
            } else {
            wroteThisTick = 1;
            sAimLastQ[0] = q[0]; sAimLastQ[1] = q[1];
            sAimLastQ[2] = q[2]; sAimLastQ[3] = q[3];
            sAimStuck = NO;
            // Read-back: does the game keep what we wrote, or overwrite
            // it next frame? Overwrite ⇒ fall back to the auxiliary
            // channels below.
            float rb[4] = {0.f, 0.f, 0.f, 0.f};
            BOOL stuck = [mem read:aimAddr to:rb size:16] &&
                fabsf(rb[0] - q[0]) < 5e-3f &&
                fabsf(rb[1] - q[1]) < 5e-3f &&
                fabsf(rb[2] - q[2]) < 5e-3f &&
                fabsf(rb[3] - q[3]) < 5e-3f;
            if (stuck) {
                sAimStuck = YES;
            } else {
                // rotate-direction: most turn controllers integrate this
                // vector every frame, so it keeps working even when the
                // quaternion slot is rewritten by the game.
                if (cfg.aimRotateDirFallback) {
                    uint64_t rdAddr = lp.address + OFF_PLAYER_ROTATE_DIR;
                    float rd[3] = {dir.x, dir.y, dir.z};
                    [mem write:rdAddr from:rd size:12];
                }
                // bump the "new aim rotation" counter so the engine
                // re-applies the quaternion instead of ignoring it.
                if (cfg.aimBumpCount) {
                    uint64_t cntAddr = lp.address + OFF_PLAYER_SETAIM_COUNT;
                    uint64_t c = 0;
                    if ([mem readU64:cntAddr to:&c])
                        [mem writeU64:cntAddr val:c + 1];
                }
                static CFAbsoluteTime sStickLog = 0;
                if (nowT - sStickLog > 3.0) {
                    sStickLog = nowT;
                    void (^h)(NSString *) = reader.logHandler;
                    if (h) h(@"aim: write overwritten by game → rotate-dir fallback");
                }
            }
        }
        }   // end if (!canSkip)

        // #139: self-recalibrating pitch sign. If our quaternion is accepted
        // by the game (sAimStuck) yet the aim error stays large for a long
        // run, the auto-detected sign is wrong for this build — re-derive it
        // from the validated VP look direction. We only calibrate from our own
        // persisted quaternion, so a game-overwrite cannot poison the compare.
        // #144: the old gate required sAimStuck — but DURING FIRING the
        // game keeps overwriting the quaternion with recoil, so the
        // sign self-correct never ran while the user is actually aiming
        // ("err=160/173" right after the shot). The compare here uses the
        // game's CURRENT VP forward (independent of our quat write), so
        // it is valid even with an overwritten quaternion. Keep only the
        // two safety properties: sustained large error (>25 deg) for
        // ~0.75 s, and a VP forward with a usable y component.
        static int sBadErrN = 0;
        if (err > 25.f * 3.14159265f / 180.f) {
            if (++sBadErrN > 45) {
                sBadErrN = 0;
                float vf2[3] = {0.f, 0.f, 0.f};
                BOOL have2 = [reader viewForward:vf2] && fabsf(vf2[1]) > 0.05f;
                // #144: VP fallback — rotate-direction vector (the game
                // direction always reflects the current aim view).
                if (!have2) {
                    FFMemory *mem2 = [FFMemory shared];
                    float rd2[3] = {0.f, 0.f, 0.f};
                    if ([mem2 read:lp.address + OFF_PLAYER_ROTATE_DIR to:rd2 size:12] &&
                        isfinite(rd2[0]) && isfinite(rd2[1]) && isfinite(rd2[2])) {
                        float rl = sqrtf(rd2[0]*rd2[0] + rd2[1]*rd2[1] + rd2[2]*rd2[2]);
                        if (rl > 1e-3f) {
                            vf2[0] = rd2[0] / rl; vf2[1] = rd2[1] / rl; vf2[2] = rd2[2] / rl;
                            have2 = (fabsf(vf2[1]) > 0.05f);
                        }
                    }
                }
                if (have2) {
                    float qc2[4];
                    if ([[FFMemory shared] read:aimAddr to:qc2 size:16]) {
                        float ql = sqrtf(qc2[0]*qc2[0] + qc2[1]*qc2[1] +
                                         qc2[2]*qc2[2] + qc2[3]*qc2[3]);
                        if (ql > 0.5f && ql < 2.f) {
                            for (int i = 0; i < 4; i++) qc2[i] /= ql;
                            FFAimVec3 u = [FFAim forwardFromQuat:qc2];
                            int ns = (u.y * vf2[1] > 0.f) ? -1 : 1;
                            if (ns != sPitchSign) {
                                sPitchSign = ns;
                                void (^hR)(NSString *) = reader.logHandler;
                                if (hR) hR([NSString stringWithFormat:
                                    @"aim: pitchSign self-corrected → %d", ns]);
                            }
                        }
                    }
                }
            }
        } else {
            sBadErrN = 0;
        }

        // ---- telemetry -------------------------------------------------
        // #150: detailed aim diagnostic — where is the aim steered to,
        // and is the write landing back in the game's black box. Logged
        // at ~1 Hz with the per-gate candidate rejection counts.
        void (^h)(NSString *) = [FFGameReader shared].logHandler;
        static CFAbsoluteTime sAimLogAt = 0;
        static CFAbsoluteTime sCandLogAt = 0;
        if (h && nowT - sAimLogAt > 1.0) {
            sAimLogAt = nowT;
            BOOL scopedNow = [reader scopedViewActive];
            NSString *targetName = (best && best.name.length) ? best.name : @"?";
            CGPoint hs2 = [reader w2sX:best ? best.worldPos.x : 0.f y:best ? best.worldPos.y + 0.8f : 0.f z:best ? best.worldPos.z : 0.f];
            BOOL st = sAimStuck;
            BOOL co = [reader camEyeBoneSource];
            h([NSString stringWithFormat:
                @"aim(150) lock: %@ addr=0x%llX tgt=[%.1f,%.1f,%.1f] eye=[%.1f,%.1f,%.1f] headBest=[%.1f,%.1f,%.1f] scr=(%.0f,%.0f) dist=%.0fm err=%.1fdeg q=(%.3f,%.3f,%.3f,%.3f) ps=%d f=%d a=%d wrote=%d stuck=%d offScr=%d scoped=%d zoom=%.2f vpOK=%d stale=%d alive=%d self=%d mate=%d far=%d off=%d cone=%d",
                targetName, best ? best.address : 0ULL,
                best ? best.worldPos.x : 0.f, best ? best.worldPos.y : 0.f, best ? best.worldPos.z : 0.f,
                lp.headPos.x, lp.headPos.y, lp.headPos.z,
                best ? best.headPos.x : 0.f, best ? best.headPos.y : 0.f, best ? best.headPos.z : 0.f,
                hs2.x, hs2.y, fl, err * 57.2958f,
                q[0], q[1], q[2], q[3], pitchSign, trigFire ? 1 : 0, trigAim ? 1 : 0,
                wroteThisTick, st ? 1 : 0, (hs2.x < -9000.f) ? 1 : 0,
                scopedNow ? 1 : 0, (double)[reader effectiveZoom],
                [reader vpOK] ? 1 : 0, [reader vpIsStale] ? 1 : 0,
                rAlive, rSelf, rMate, rFar, rOff, rCone]);
            // #150: candidate-gate summary, once per 6 log ticks — the
            // single number that answers "why is the aim not locking".
            if (nowT - sCandLogAt > 6.0) {
                sCandLogAt = nowT;
                h([NSString stringWithFormat:
                    @"aim(150) gates: players=%lu alive-rej=%d self-rej=%d mate-rej=%d far-rej=%d off-rej=%d cone-rej=%d candidates=%d fovPx=%.0f center=(%.0f,%.0f) eye=%.2f bone=%d adsEdges=%d trueSwaps=%d noSwaps=%d",
                    (unsigned long)players.count, rAlive, rSelf, rMate, rFar, rOff, rCone, rOK,
                    fovPx, screenCenter.x, screenCenter.y,
                    [reader camEyeY], co ? 1 : 0,
                    [reader adsEdgesThisSession], [reader scopeSwapsThisSession],
                    [reader scopeNoSwapsThisSession]]);
            }
        }
    }
}

@end
