#pragma once
#import <Foundation/Foundation.h>
#include <stdint.h>

// ============================================================
// FFManaged — IL2CPP MANAGED BRIDGE  (2026-12-19)
// ============================================================
// The build is IN-PROCESS (dylib inside Free Fire), so the game's own
// managed entry points can be CALLED instead of guessed at by walking
// native memory. This module wraps the four calls the cheat needs and
// nothing else:
//
//   UnityEngine.Transform.get_position()      → EXACT bone world pos
//   COW.GamePlay.Player.SetAimRotation(q,b)   → aim through the game's
//                                               own pipeline (not a raw
//                                               field poke the game
//                                               overwrites next frame)
//   COW.GamePlay.Player.SetEAimAssitMode(m)   → turn the game's built-in
//                                               body-lock aim assist OFF
//   COW.GameFacade.CurrentGameModeSetting()   → live GameModeSetting*
//
// Method resolution uses il2cpp_class_get_method_from_name and the
// method body is reached through Il2CppMethodInfo.methodPointer, which
// is the FIRST member of the struct in every libil2cpp
// (il2cpp-class-internals.h), so no version-specific struct layout is
// assumed.
//
// Every entry point is optional: if an export/method is missing the
// wrapper returns NO and the caller falls back to the pure-memory path.
// Nothing here is on the critical path of ESP.

#ifdef __cplusplus
extern "C" {
#endif

typedef struct { float x, y, z; } FFMgrV3;
typedef struct { float x, y, z, w; } FFMgrQuat;

// Resolve exports + cache the classes/methods. Safe to call repeatedly.
// Returns YES when get_position is callable (the one the bone solver
// cannot live without).
BOOL FFMgrInit(void);
BOOL FFMgrReady(void);

// Diagnostics for the log panel.
NSString *FFMgrStatusString(void);

// ---- UnityEngine.Transform ------------------------------------------
// Exact world position of a MANAGED UnityEngine.Transform* object.
// The object must be a live Transform: the caller passes whatever the
// bone dictionary handed it, and the m_CachedPtr@0x10 liveness gate
// (a destroyed Unity object has m_CachedPtr == 0) runs before the call
// so a stale node can never make the managed call throw.
BOOL FFMgrGetTransformPos(uint64_t transformObj, float out[3]);
// #234: position via the game's OWN Transform::get_position_Injected —
// script.json RVA resolved against the loaded images (executable-segment
// validated), called guarded (SIGSEGV/SIGBUS/SIGILL trampoline, thread-
// checked), m_CachedPtr liveness first; managed-self, then native-self.
// NO: unresolvable RVA / trampoline fault / out-of-range result (the
// one-shot detail lands in FFMgrStatusString).
BOOL FFMgrScriptTransformPos(uint64_t transformObj, float out[3]);
// Same, reading the native wallet directly (fallback when the managed
// call is unavailable). Returns NO when the offset is unknown.
BOOL FFMgrGetTransformPosNative(uint64_t transformObj, float out[3]);

// ---- COW.GamePlay.Player --------------------------------------------
// Player.SetAimRotation(Quaternion, bool) — the game's own setter.
BOOL FFMgrCallSetAimRotation(uint64_t playerObj, const float q[4], BOOL apply);
// Player.SetEAimAssitMode(EAimAssist) — 0 AllOn / 1 OffOnSighting / 2 AllOff
BOOL FFMgrCallSetAimAssistMode(uint64_t playerObj, int mode);

// ---- COW.GameFacade --------------------------------------------------
uint64_t FFMgrCurrentGameModeSetting(void);

// ---- helpers ---------------------------------------------------------
// Is this pointer a plausible managed object (klass pointer inside the
// loaded images)? Used to reject garbage before any managed call.
BOOL FFMgrLooksLikeObject(uint64_t obj);

#ifdef __cplusplus
}
#endif
