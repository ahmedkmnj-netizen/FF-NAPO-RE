#import "FFAimCore.h"
#import "FFManaged.h"
#import "FFMemory.h"
#import "FFOffsets.h"
#include <math.h>

// ============================================================
// FFAimCore — implementation
// ============================================================

#define FF_R2D 57.29577951308232f
#define FF_D2R 0.017453292519943295f

static char  sStatus[192] = "aimCore: idle";
static float sLastQ[4] = { 0.f, 0.f, 0.f, 1.f };   // #178 last rotation written
static CFAbsoluteTime sAssistAt = 0;
static uint64_t sAssistMatch = 0, sAssistPlayer = 0;
static int   sAssistOn = 0;

// silent-aim state: the rotation that was live before we injected ours
static int   sSilentSaved = 0;
static float sSilentQ[4] = { 0, 0, 0, 1 };
static uint64_t sSilentPlayer = 0;
static CFAbsoluteTime sSilentAt = 0;

void FFAimCoreBeginMatch(void) {
    sAssistMatch = 0;
    sAssistPlayer = 0;
    sAssistOn = 0;
    sAssistAt = 0;
    sSilentSaved = 0;
    sSilentPlayer = 0;
    snprintf(sStatus, sizeof(sStatus), "aimCore: match reset");
}

void FFAimCoreYawPitch(const float eye[3], const float tgt[3],
                       float *yawDeg, float *pitchDeg) {
    float dx = tgt[0] - eye[0];
    float dy = tgt[1] - eye[1];
    float dz = tgt[2] - eye[2];
    float flat = sqrtf(dx * dx + dz * dz);
    float yaw = atan2f(dx, dz) * FF_R2D;
    // Unity: pitch is positive when the camera looks DOWN, so a target
    // above the eye gives a negative pitch.
    float pitch = -atan2f(dy, flat) * FF_R2D;
    if (yawDeg)   *yawDeg = yaw;
    if (pitchDeg) *pitchDeg = pitch;
}

// Unity Quaternion.Euler(pitch, yaw, 0) — YXZ, left-handed.
static void ffac_quatFromYawPitch(float yawDeg, float pitchDeg, float q[4]) {
    float hy = yawDeg * FF_D2R * 0.5f;
    float hp = pitchDeg * FF_D2R * 0.5f;
    float sy = sinf(hy), cy = cosf(hy);
    float sp = sinf(hp), cp = cosf(hp);
    q[0] = cy * sp;
    q[1] = sy * cp;
    q[2] = -sy * sp;
    q[3] = cy * cp;
}

// #220 — public twin of the static above (see FFAimCore.h): the aim's
// screen step needs to rebuild the CURRENT view quaternion every tick.
void FFAimCoreQuatFromYawPitch(float yawDeg, float pitchDeg, float q[4]) {
    if (!q) return;
    ffac_quatFromYawPitch(yawDeg, pitchDeg, q);
}

// Shared rate-limited write of BanAimAssist + EAimAssist mode.
// state: 0 = cleared, 1 = assist KILLED (BanAimAssist=1, AllOff),
//        2 = assist RESTORED (BanAimAssist=0, AllOn),
//        3 = assist YIELDED for the steer (BanAimAssist=1, AllOff,
//            temporary — the caller's watchdog restores 2).
// Returns the state written, or -1 when rate-limited (same state within
// the 2 s re-assert window).
static int ffac_assistWrite(uint64_t matchGame, uint64_t localPlayer,
                            int state, int banVal, int modeVal) {
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    // Re-assert every 2 s: GameModeSetting is replaced on match start and
    // some modes reload it mid-round; SetEAimAssitMode can be re-applied
    // by the game's own setting UI (and by a previous session's kill).
    if (sAssistOn == state && sAssistPlayer == localPlayer &&
        sAssistMatch == matchGame && now - sAssistAt < 2.0) return -1;
    sAssistAt = now;
    sAssistPlayer = localPlayer;
    sAssistMatch = matchGame;

    int wrote = 0;
    // 1) the mode flag the game consults before running aim assist
    uint64_t modeSetting = 0;
    if (matchGame)
        [[FFMemory shared] read:matchGame + OFF_MATCH_GAMEMODESETTING
                             to:&modeSetting size:8];
    if (!modeSetting) modeSetting = FFMgrCurrentGameModeSetting();
    if (modeSetting > 0x100000000ULL && modeSetting < 0x800000000ULL) {
        uint8_t v = (uint8_t)banVal;
        if ([[FFMemory shared] write:modeSetting + OFF_GMSET_BAN_AIMASSIST
                                from:&v size:1]) wrote |= 1;
    }
    // 2) the player's own assist mode — EAimAssist (dump: 0 AllOn /
    //    1 OffOnSighting / 2 AllOff), both through the game's own setter
    //    (in-process bridge) and the raw field (external reader).
    if (localPlayer) {
        if (FFMgrCallSetAimAssistMode(localPlayer, modeVal)) wrote |= 2;
        int32_t mv = modeVal;
        if ([[FFMemory shared] write:localPlayer + OFF_PLAYER_AIMASSIST_MODE
                                from:&mv size:4]) wrote |= 4;
    }
    sAssistOn = state;
    snprintf(sStatus, sizeof(sStatus),
             "aimCore: assist state=%d (mode setting 0x%llX, wrote=0x%X)",
             state, (unsigned long long)modeSetting, wrote);
    return state;
}

void FFAimCoreAssistOff(uint64_t matchGame, uint64_t localPlayer, BOOL enable) {
    if (!enable) {
        if (sAssistOn) {
            sAssistOn = 0;
            snprintf(sStatus, sizeof(sStatus), "aimCore: game assist restored (not re-enabled)");
        }
        return;
    }
    // state 1 = KILL (BanAimAssist=1, EAimAssist.AllOff=2)
    ffac_assistWrite(matchGame, localPlayer, 1, 1, 2);
}

void FFAimCoreAssistOn(uint64_t matchGame, uint64_t localPlayer) {
    // #219 — state 2 = RESTORE (BanAimAssist=0, EAimAssist.AllOn=0).
    // The game's own catch stays available while the aimbot steers; the
    // closed screen loop compensates the assist's body pull every tick,
    // so the assist holds the target without pinning the aim.
    ffac_assistWrite(matchGame, localPlayer, 2, 0, 0);
}

// #220 — the aimbot is DRIVING now: the assist yields for the duration
// of the steer (state 3) so its per-frame body pull cannot pin the
// crosshair while the closed loop climbs onto the head. Same writes as
// the kill, but the watchdog in FFCheat puts AllOn back within ~0.4 s of
// the last steer tick — the game's own catch is only gone while the
// aimbot actually holds the lock.
int FFAimCoreAssistSteer(uint64_t matchGame, uint64_t localPlayer) {
    return ffac_assistWrite(matchGame, localPlayer, 3, 1, 2);
}

int FFAimCoreAssistState(void) {
    return sAssistOn;
}

BOOL FFAimCoreAimAt(uint64_t localPlayer, const float eye[3],
                    const float tgt[3], BOOL silent, BOOL firing) {
    if (!localPlayer || !eye || !tgt) return NO;
    if (silent && !firing) return NO;      // silent aim exists only on the shot

    float yaw = 0.f, pitch = 0.f;
    FFAimCoreYawPitch(eye, tgt, &yaw, &pitch);
    float q[4];
    ffac_quatFromYawPitch(yaw, pitch, q);
    memcpy(sLastQ, q, sizeof(q));      // #178 telemetry

    // remember what the game had, so silent aim can put it back
    if (!sSilentSaved) {
        float cur[4] = { 0, 0, 0, 1 };
        if ([[FFMemory shared] read:localPlayer + OFF_PLAYER_AIM_QUAT
                                to:cur size:16]) {
            memcpy(sSilentQ, cur, sizeof(cur));
            sSilentSaved = 1;
            sSilentPlayer = localPlayer;
            sSilentAt = CFAbsoluteTimeGetCurrent();
        }
    }

    // channel 1 — the game's own setter (preferred: it updates the aim
    // state the fire path reads, instead of fighting the camera).
    if (FFMgrCallSetAimRotation(localPlayer, q, YES)) {
        snprintf(sStatus, sizeof(sStatus),
                 "aimCore: managed yaw=%+.1f pitch=%+.1f%s",
                 yaw, pitch, silent ? " (silent)" : "");
        return YES;
    }

    // channel 2 — raw field write plus the counter the game itself bumps
    int wrote = 0;
    if ([[FFMemory shared] write:localPlayer + OFF_PLAYER_AIM_QUAT
                            from:q size:16]) wrote = 1;
    uint32_t cnt = 0;
    if ([[FFMemory shared] read:localPlayer + OFF_PLAYER_SETAIM_COUNT
                            to:&cnt size:4]) {
        cnt++;
        [[FFMemory shared] write:localPlayer + OFF_PLAYER_SETAIM_COUNT
                            from:&cnt size:4];
    }
    snprintf(sStatus, sizeof(sStatus),
             "aimCore: raw yaw=%+.1f pitch=%+.1f wrote=%d%s",
             yaw, pitch, wrote, silent ? " (silent)" : "");
    return wrote != 0;
}

void FFAimCoreLastQuat(float out[4]) {
    if (out) memcpy(out, sLastQ, sizeof(sLastQ));
}

// Inverse of ffac_quatFromYawPitch (q = Qy(yaw) * Qx(pitch)).
void FFAimCoreQuatYawPitch(const float q[4], float *yawDeg, float *pitchDeg) {
    if (!q) return;
    if (yawDeg)   *yawDeg   = 2.f * atan2f(q[1], q[3]) * 57.29578f;
    if (pitchDeg) *pitchDeg = 2.f * atan2f(q[0], q[3]) * 57.29578f;
}

void FFAimCoreEndTick(void) {
    // Silent aim: the rotation we replaced goes back as soon as the shot
    // frame has passed, so the view never visibly turns.
    if (!sSilentSaved) return;
    if (CFAbsoluteTimeGetCurrent() - sSilentAt < 0.05) return;
    if (sSilentPlayer) {
        [[FFMemory shared] write:sSilentPlayer + OFF_PLAYER_AIM_QUAT
                            from:sSilentQ size:16];
        if (FFMgrCallSetAimRotation(sSilentPlayer, sSilentQ, YES)) { /* ok */ }
    }
    sSilentSaved = 0;
    sSilentPlayer = 0;
}

NSString *FFAimCoreStatus(void) {
    return [NSString stringWithUTF8String:sStatus];
}
