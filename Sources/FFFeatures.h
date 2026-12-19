#pragma once
#import <Foundation/Foundation.h>
#include <stdint.h>

// ============================================================
// FFFeatures — MISC feature engine  (2026-12-19)
// ============================================================
// Ported from mkiw1464-debug/hshshhzhzhzbz (FFEX, dylib-injected) to
// this build's READ/WRITE-OFFSET model, with every offset re-derived
// from the v1.135.2 dump instead of FFEX's v1.132.1 values.
//
// What FFEX wrote (its Offsets.h, v1.132.1):
//     Speed      @ Player+0x560      ×2
//     fastFire   @ Attr+0x15C        = 3.0
//     medkit/rev @ Attr+0x17C        = 5.0
// Those three are float slots inside PlayerAttributes, and in THIS dump
// the same three names moved (+0x78 for Speed, and 0x15C/0x17C now sit
// on DamageAdditionScale / BuffWeaponReloadScale). Writing a damage
// scale for "fast fire" was wrong even in the old build, so the port
// targets the fields whose NAMES say what they do:
//
//   speed x2      PlayerAttributes.RunSpeedUpScale     @ Attr+0x2C8
//                 Player.Speed                          @ Player+0x5D8
//   fast fire     PlayerAttributes.ShootNoReload        @ Attr+0x111
//                 PlayerAttributes.ReloadNoConsumeAmmoclip @ Attr+0x110
//                 PlayerAttributes.BuffWeaponReloadScale   @ Attr+0x17C
//   fast medkit   PlayerAttributes.Eighth_GP_InfiniteHealer @ Attr+0x2B4
//   fast revive   GameModeSetting.RescueAssistTimeRatio  @ GMS+0x10EC
//                 GameModeSetting.TrapRescureTimeMS       @ GMS+0x680
//
// Attr = Player.PPDMHPONIEF (PlayerAttributes*) @ Player+0x7E8
// GMS  = MatchGame.m_GameModeSetting @ MatchGame+0x98
//        (fallback: GameFacade.CurrentGameModeSetting() via IL2CPP)
//
// Every write is snapshot-then-restore: turning a toggle off puts the
// original byte/float back, so a feature never leaks into the next
// round and nothing stays patched when the menu switch is OFF.

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    BOOL  speedX2;
    float speedMult;     // 2.0 default
    BOOL  fastFire;
    BOOL  fastMedkit;
    BOOL  fastRevive;
} FFFeaturesCfg;

void FFFeaturesTick(uint64_t localPlayer, uint64_t matchGame,
                    const FFFeaturesCfg *cfg);
void FFFeaturesReset(void);              // match change → drop snapshots
NSString *FFFeaturesStatus(void);

#ifdef __cplusplus
}
#endif
