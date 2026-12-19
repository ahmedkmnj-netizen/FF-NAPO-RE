#pragma once
#import <Foundation/Foundation.h>
#include <stdint.h>

// ============================================================
// FFBoneSolver — REAL head/neck/chest bone positions  (2026-12-19)
// ============================================================
// WHY THIS EXISTS
// ---------------
// Every previous attempt resolved bones by walking NATIVE memory
// (posExtFull matrix trees, matrix-header compose sweeps, native
// Transform wallet scans). All of them returned the avatar ROOT or
// zeros, so `headPos` silently degraded to `worldPos + 1.62 m` — the
// "aim luôn về một chỗ cố định / không lên đầu" report.
//
// The dump (v1.135.2, ships in dump.7z) says the game itself never
// reads bones that way:
//
//   Player.JOACEPLLDFP  EODMMLFFFEK            @ Player+0x16B8
//     └─ Dictionary<string, Player.ADMNGLOGIDL> OBLMHDPLIMA  @ +0x10
//          └─ ADMNGLOGIDL : ITransformNode
//               ├─ Transform <HPPOGHMAJMN>k__BackingField    @ +0x10
//               └─ List<Transform> IMHLELEJFHA               @ +0x18
//
// and the KEY NAMES are plain strings that exist in the binary
// (script.json StringLiteral table):  "bone_Head", "bone_Neck",
// "bone_Spine", "bone_Spine01", "bone_Pelvis", "bone_Hips" …
// (NOT "Bip001 Head" / "mixamorig:Head" — which is why the old
//  name matcher, written for Unity's default rig, could never match
//  Free Fire's UMA rig even when the dictionary WAS readable).
//
// The Transform inside is a MANAGED UnityEngine.Transform, so its
// world position comes from UnityEngine.Transform.get_position()
// through the in-process IL2CPP bridge (FFManaged) — exact, animated,
// stance-aware. No native offset guessing at all.
//
// Sources tried, in order:
//   1  Player+0x16B8 → +0x10 dict   (the game's own bone cache)
//   2  Entity+0x48   dict           (m_cachedTransformNodeDic)
//   3  Player+0xB8 → UMAData → skeleton → Dictionary<int,BoneData>
//      (name lives on BoneData+0x18 UMATransform+0x38 — the UMA rig)
//
// A hit from 1/2/3 is trusted by NAME + a loose body-envelope sanity
// check, so a crouching / prone / jumping enemy tracks correctly
// instead of being forced onto a fixed height.

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    float    head[3];
    float    chest[3];
    float    neck[3];
    uint64_t headNode;      // raw ITransformNode* (ADMNGLOGIDL*)
    uint64_t chestNode;
    uint64_t neckNode;
    uint64_t headTransform; // managed UnityEngine.Transform*
    int      source;        // 1/2/3 as above, 0 = nothing
    int      keys;          // entries reached in the winning dictionary
    int      hasHead, hasChest, hasNeck;
    int      chestScore;     // FFBoneChestScore of the accepted chest bone
    char     headKey[40];   // the name that matched ("bone_Head")
} FFBoneHit;

// Solve (or re-use the cached nodes for) one entity.
//   ent   = Player object address (Player : AttackableEntity : Entity)
//   feet  = the entity's world position (feet/base)
// Returns YES only when a REAL bone position came back.
BOOL FFBoneSolve(uint64_t ent, const float feet[3], FFBoneHit *out);

// Forget one entity / everything (match change, address reuse).
void FFBoneInvalidate(uint64_t ent);
void FFBoneInvalidateAll(void);

// Managed Transform → world position (get_position, native fallback).
BOOL FFBoneTransformPos(uint64_t transformObj, float out[3]);

// One-line diagnostics for the log panel (throttled by the caller).
NSString *FFBoneStatusString(void);
NSString *FFBoneKeysOfEntity(uint64_t ent);   // "bone_Head,bone_Neck,…"

// External-process path: compose a bone's world position from the native
// transform hierarchy (parent chain + local TRS), validated against the
// entity's own world position. Used when the managed bridge is not
// callable (i.e. when the build runs as an external reader).
BOOL FFBoneComposeWorld(uint64_t boneTr, uint64_t rootTr,
                        const float rootWorld[3], float out[3]);
NSString *FFBoneTRSStatus(void);
// #175: the auto-resolved bone-position layout ("src: LATCHED p2+0x58").
NSString *FFBoneSrcStatus(void);

#ifdef __cplusplus
}
#endif
