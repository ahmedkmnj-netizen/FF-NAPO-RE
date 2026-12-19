#import "FFFeatures.h"
#import "FFMemory.h"
#import "FFManaged.h"
#import "FFOffsets.h"
#include <math.h>
#include <string.h>

// ============================================================
// FFFeatures — implementation
// ============================================================

typedef struct {
    BOOL     valid;
    uint64_t obj;
    float    runSpeedScale;
    float    reloadScale;
    float    playerSpeed;
    uint8_t  shootNoReload;
    uint8_t  reloadNoConsume;
    uint8_t  infiniteHealer;
    float    rescueRatio;
    int32_t  trapRescueMs;
} FFSnapshot;

static FFSnapshot sSnap;
static char sStatus[224] = "features: idle";
static uint64_t sLastPlayer = 0;
static CFAbsoluteTime sLastTick = 0;

static BOOL fff_ptr(uint64_t p) { return (p > 0x100000000ULL && p < 0x800000000ULL); }

static BOOL fff_rdF(uint64_t a, float *v) {
    return [[FFMemory shared] read:a to:v size:4];
}
static BOOL fff_wrF(uint64_t a, float v) {
    return [[FFMemory shared] write:a from:&v size:4];
}
static BOOL fff_rdB(uint64_t a, uint8_t *v) {
    return [[FFMemory shared] read:a to:v size:1];
}
static BOOL fff_wrB(uint64_t a, uint8_t v) {
    return [[FFMemory shared] write:a from:&v size:1];
}

static uint64_t fff_modeSetting(uint64_t matchGame) {
    uint64_t gms = 0;
    if (matchGame)
        [[FFMemory shared] read:matchGame + OFF_MATCH_GAMEMODESETTING to:&gms size:8];
    if (!fff_ptr(gms)) gms = FFMgrCurrentGameModeSetting();
    return fff_ptr(gms) ? gms : 0;
}

void FFFeaturesReset(void) {
    memset(&sSnap, 0, sizeof(sSnap));
    sLastPlayer = 0;
    snprintf(sStatus, sizeof(sStatus), "features: reset");
}

// Push the configured values into the live attribute block.
static void fff_apply(uint64_t player, uint64_t attr, uint64_t gms,
                      const FFFeaturesCfg *cfg) {
    int bits = 0;

    // ---- SPEED -------------------------------------------------------
    if (cfg->speedX2 && attr) {
        float mult = (cfg->speedMult > 0.5f && cfg->speedMult < 6.0f) ? cfg->speedMult : 2.0f;
        // RunSpeedUpScale is the game's own run-speed multiplier: writing
        // it (instead of the cached Player.Speed the movement code
        // recomputes) is what actually survives a mode switch.
        if (fff_wrF(attr + OFF_ATTR_RUNSPEED_SCALE, mult)) bits |= 1;
        if (player) {
            float base = 0.f;
            if (fff_rdF(player + OFF_PLAYER_SPEED, &base) && base > 0.5f && base < 40.f) {
                // keep it inside the accepted band so the anti-cheat's
                // server-side speed check is not handed an absurd value
                float want = base * mult;
                if (want > 30.f) want = 30.f;
                if (fff_wrF(player + OFF_PLAYER_SPEED, want)) bits |= 2;
            }
        }
    }

    // ---- FAST FIRE ---------------------------------------------------
    if (cfg->fastFire && attr) {
        if (fff_wrB(attr + OFF_ATTR_SHOOT_NORELOAD, 1))       bits |= 4;
        if (fff_wrB(attr + OFF_ATTR_RELOAD_NO_CONSUME, 1))    bits |= 8;
        if (fff_wrF(attr + OFF_ATTR_WEAPON_RELOAD_SCALE, 0.05f)) bits |= 16;
    }

    // ---- FAST MEDKIT -------------------------------------------------
    if (cfg->fastMedkit && attr) {
        if (fff_wrB(attr + OFF_ATTR_INFINITE_HEALER, 1)) bits |= 32;
    }

    // ---- FAST REVIVE -------------------------------------------------
    // RescueAssistTimeRatio multiplies the time a rescue assist needs;
    // TrapRescureTimeMS is the trap-rescue hold in ms. Both are
    // GameModeSetting tunables (the same object the match reads), so the
    // change applies to the next rescue without touching the player.
    if (cfg->fastRevive && gms) {
        if (fff_wrF(gms + OFF_GMSEC_RESCUE_RATIO, 1.0f)) bits |= 64;
        int32_t zero = 0;
        if ([[FFMemory shared] write:gms + OFF_GMSEC_TRAP_RESCUE_MS from:&zero size:4])
            bits |= 128;
    }

    snprintf(sStatus, sizeof(sStatus),
             "features: speed=%d ff=%d med=%d rev=%d bits=0x%X attr=0x%llX gms=0x%llX",
             cfg->speedX2 && (bits & 3) ? 1 : 0,
             cfg->fastFire && (bits & 28) ? 1 : 0,
             cfg->fastMedkit && (bits & 32) ? 1 : 0,
             cfg->fastRevive && (bits & 192) ? 1 : 0,
             bits, (unsigned long long)attr, (unsigned long long)gms);
}

// Put every snapshot value back (toggle off / match change).
static void fff_restore(uint64_t attr, uint64_t gms) {
    if (!sSnap.valid) return;
    if (fff_ptr(sSnap.obj) && attr) {
        if (sSnap.runSpeedScale > 0.f)
            fff_wrF(attr + OFF_ATTR_RUNSPEED_SCALE, sSnap.runSpeedScale);
        if (sSnap.reloadScale > 0.f)
            fff_wrF(attr + OFF_ATTR_WEAPON_RELOAD_SCALE, sSnap.reloadScale);
        fff_wrB(attr + OFF_ATTR_SHOOT_NORELOAD, sSnap.shootNoReload);
        fff_wrB(attr + OFF_ATTR_RELOAD_NO_CONSUME, sSnap.reloadNoConsume);
        fff_wrB(attr + OFF_ATTR_INFINITE_HEALER, sSnap.infiniteHealer);
    }
    if (fff_ptr(sLastPlayer) && sSnap.playerSpeed > 0.f)
        fff_wrF(sLastPlayer + OFF_PLAYER_SPEED, sSnap.playerSpeed);
    if (fff_ptr(gms)) {
        if (sSnap.rescueRatio > 0.f)
            fff_wrF(gms + OFF_GMSEC_RESCUE_RATIO, sSnap.rescueRatio);
        if (sSnap.trapRescueMs > 0)
            [[FFMemory shared] write:gms + OFF_GMSEC_TRAP_RESCUE_MS
                                from:&sSnap.trapRescueMs size:4];
    }
    sSnap.valid = NO;
}

void FFFeaturesTick(uint64_t localPlayer, uint64_t matchGame,
                    const FFFeaturesCfg *cfg) {
    if (!cfg) return;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    // 10 Hz is plenty: these are config values, not per-frame state.
    if (now - sLastTick < 0.10) return;
    sLastTick = now;

    uint64_t attr = 0;
    if (localPlayer)
        [[FFMemory shared] read:localPlayer + OFF_PLAYER_ATTR to:&attr size:8];
    if (!fff_ptr(attr)) attr = 0;
    uint64_t gms = fff_modeSetting(matchGame);

    BOOL any = cfg->speedX2 || cfg->fastFire || cfg->fastMedkit || cfg->fastRevive;

    // first enable (or the player object changed → new match/round):
    // snapshot the values we are about to overwrite.
    if (any && (!sSnap.valid || sSnap.obj != attr)) {
        // a previous object still carries our patch → restore it first
        if (sSnap.valid) fff_restore(attr, gms);
        memset(&sSnap, 0, sizeof(sSnap));
        sSnap.obj = attr;
        sSnap.valid = YES;
        if (attr) {
            fff_rdF(attr + OFF_ATTR_RUNSPEED_SCALE, &sSnap.runSpeedScale);
            fff_rdF(attr + OFF_ATTR_WEAPON_RELOAD_SCALE, &sSnap.reloadScale);
            fff_rdB(attr + OFF_ATTR_SHOOT_NORELOAD, &sSnap.shootNoReload);
            fff_rdB(attr + OFF_ATTR_RELOAD_NO_CONSUME, &sSnap.reloadNoConsume);
            fff_rdB(attr + OFF_ATTR_INFINITE_HEALER, &sSnap.infiniteHealer);
        }
        if (localPlayer) fff_rdF(localPlayer + OFF_PLAYER_SPEED, &sSnap.playerSpeed);
        if (gms) {
            fff_rdF(gms + OFF_GMSEC_RESCUE_RATIO, &sSnap.rescueRatio);
            [[FFMemory shared] read:gms + OFF_GMSEC_TRAP_RESCUE_MS
                                to:&sSnap.trapRescueMs size:4];
        }
        sLastPlayer = localPlayer;
    }

    if (!any) {
        fff_restore(attr, gms);
        snprintf(sStatus, sizeof(sStatus), "features: all off (restored)");
        return;
    }

    fff_apply(localPlayer, attr, gms, cfg);
}

NSString *FFFeaturesStatus(void) {
    return [NSString stringWithUTF8String:sStatus];
}
