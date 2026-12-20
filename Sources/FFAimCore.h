#pragma once
#import <Foundation/Foundation.h>
#include <stdint.h>

// ============================================================
// FFAimCore — the aim PIPELINE (2026-12-19)
// ============================================================
// This module replaces the two things that made the old aimbot wrong
// in a match:
//
// (A) "aim cứ về một chỗ khác hoàn toàn với vị trí đầu thật"
//     → the target point came from `worldPos + 1.62 m` because no bone
//       was ever readable. The aim MATH was fine; the INPUT was a
//       constant. FFBoneSolver feeds this module a real
//       bone_Head position every tick now, so the direction it aims
//       along is the true head, not a stand-in.
//
// (B) "tâm game bắt vào người rồi thì aimbot thôi lên đầu"
//     → Free Fire's own aim assist (PAANDJMBFPK / EAimAssist) locks
//       the crosshair to the enemy's *body* collider and keeps
//       re-deriving the view from it every frame. Any rotation written
//       from outside is then either overwritten or fought head-on, and
//       because the game's own target is the torso, the crosshair sits
//       on the torso and never climbs.
//       Fix: stop fighting it —
//         1. GameModeSetting.BanAimAssist @0xC8 = 1  (the mode flag the
//            game itself consults before running aim assist)
//         2. Player.SetEAimAssitMode(EAimAssist.AllOff = 2) through the
//            in-process IL2CPP bridge (the game's own setter)
//         3. aim through Player.SetAimRotation(q, true) — the same
//            entry point the game's input layer uses, so the shot
//            direction and the aim state agree instead of diverging.
//
// SILENT AIM: with SetAimRotation available the shot direction can be
// written for the 1–2 frames around the shot and restored right after,
// so the bullet leaves toward the head while the view never turns
// (the client-side "silent" behaviour).

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    BOOL managedAim;      // drive Player.SetAimRotation every engaged tick
    BOOL silentAim;       // write only around the shot, then restore
    BOOL killGameAssist;  // disable FF's own body-lock aim assist
    BOOL rawFallback;     // also poke m_CurrentAimRotation directly
} FFAimCoreCfg;

void FFAimCoreBeginMatch(void);   // clear latches (match change)

// Call once per aim tick; rate-limited internally (no per-tick writes
// when the state already matches).
void FFAimCoreAssistOff(uint64_t matchGame, uint64_t localPlayer, BOOL enable);

// #219 — THE OPPOSITE, and the default: KEEP the game's aim assist.
// The operator wants "game bắt tâm được khi bật aim bot" — Free Fire's
// own assist stays live so the game can still catch a target while the
// aimbot steers, and the aimbot must simply not be pinned by it (the
// screen-space closed loop re-measures the live view every tick, so the
// assist's body pull is compensated automatically and the residual is
// driven onto the head). This call UNDOES a previous kill: clears
// GameModeSetting.BanAimAssist and puts the player's mode back to
// EAimAssist.AllOn (0). Rate-limited internally (2 s), mirrors
// FFAimCoreAssistOff.
void FFAimCoreAssistOn(uint64_t matchGame, uint64_t localPlayer);

// Aim from `eye` toward `tgt`. Returns YES when a channel accepted the
// write. `silent` = only while firing. `firing` = trigger state.
// #178 — diagnostics: the exact rotation we last wrote, and the inverse of
// ffac_quatFromYawPitch, so the log can answer two questions in one line:
//   did the write stick?      readback == wrote ?
//   is the aim the VIEW?      camera yaw  == wrote yaw ?
void FFAimCoreLastQuat(float out[4]);
void FFAimCoreQuatYawPitch(const float q[4], float *yawDeg, float *pitchDeg);

BOOL FFAimCoreAimAt(uint64_t localPlayer, const float eye[3],
                    const float tgt[3], BOOL silent, BOOL firing);

// Restore the pre-shot rotation (silent aim). Safe to call any time.
void FFAimCoreEndTick(void);

// Telemetry: "aimCore: ch=managed yaw=… pitch=… assistOff=1".
NSString *FFAimCoreStatus(void);

// Yaw/pitch (degrees) of an eye→target direction, Unity convention
// (yaw about +Y from +Z, pitch negative when the target is above).
void FFAimCoreYawPitch(const float eye[3], const float tgt[3],
                       float *yawDeg, float *pitchDeg);

#ifdef __cplusplus
}
#endif
