#pragma once
#import <Foundation/Foundation.h>
#include <stdint.h>

// ============================================================
// FFBoneReal — REAL bones from the SYMBOL-VERIFIED Player fields
// (BoneOffsets.md 2026-12-22, dump.cs v1.135.2 Player :1336190)
// ============================================================
// WHY THIS EXISTS
// ---------------
// The aimbot's whole failure mode was "target point ≠ real head".
// Every earlier source was either a name-dict walk over caches that
// are NULL on remote avatars, a geometry sweep that could latch a
// shoulder/prop/root, or a stance-height TABLE. None of them knew
// WHICH Player field is the head — that map did not exist.
//
// It exists now (symbol-verified, "KHÔNG ĐOÁN"):
//
//   Player+0xA98  AEBHJNEMBIC  get_HeadBoneTransform() → rig "bone_Head"
//   Player+0x720  HMLALBOMDAL  GetHeadTF()             (alias, same head)
//   Player+0x730  KNJOKBDGPMN  GetChestPos(bool) reads this node
//   Player+0x25C0 KLKFBKEJOCK  get_NeckBone()          → "bone_Neck"
//   Player+0xAA0  DNHGJONNPIJ  get_HipsBoneTransform() → "bone_Hips"
//   Player+0x748  AAPGFKBKNCI  RootTF()                → "bone_Root"
//
// Node layout (TransformNode / ADMNGLOGIDL, dump-verified):
//   node+0x10 = managed UnityEngine.Transform*
//   tr  +0x10 = m_CachedPtr → native Transform
//
// The WORLD position is composed from the native transform hierarchy
// with the Fl0rk matrix-entry walk (the same walk that already
// resolves entity roots at 60 Hz in this build) — but for BONES the
// walk must use the BONE's own (matrix, index) pair. The old code
// only ever tried the offset latched from ENTITY ROOTS, which is
// exactly why #165/#166 saw "the avatar ROOT for every bone".
// This module sweeps the matrix offset × the bone's own index and
// LATCHES the layout only when BOTH a bone and an anchor (root /
// chest) resolve at the same offset — a wrong layout cannot pass.
//
// External-reader safe: memory reads only (the managed get_position
// fast-path is attempted first but is a no-op when NAPOESP runs via
// task_for_pid, which is the shipping configuration).

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    float    head[3];
    float    chest[3];
    float    neck[3];
    float    hips[3];
    float    root[3];
    uint64_t headNode, headTr;
    uint64_t chestNode, chestTr;
    int      hasHead, hasChest, hasNeck, hasHips;
    int      headField;     // Player offset the head came from (0xA98 / 0x720)
    int      mo;            // native matrix offset used for the compose
    uint32_t index;         // the bone's own index inside the transform list
} FFBoneRealHit;

// Resolve the real animated bones of one Player. `feet` is the entity's
// world position (used to validate that a composed point is a body bone
// and not a prop / the avatar root). Returns YES when at least the head
// resolved. Cheap enough for the 60 Hz aim tick: 2 pointer reads + one
// hierarchy compose per bone after the layout latches.
BOOL FFBoneRealSolve(uint64_t player, const float feet[3], FFBoneRealHit *out);

// Cheap variant: head only (the aim's hot path).
BOOL FFBoneRealHead(uint64_t player, const float feet[3], float headOut[3],
                    uint64_t *nodeOut, int *fieldOut);

// One-line diagnostics: "real: mo=0x38 idx=12 src=0xA98 latch=root+head".
NSString *FFBoneRealStatus(void);

#ifdef __cplusplus
}
#endif
