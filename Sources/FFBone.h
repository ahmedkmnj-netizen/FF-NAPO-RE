#pragma once
#include <stdint.h>

// ============================================================
// FFBone — bone-name matching + stance geometry
// ============================================================
// Pure C (no Foundation) so it can be unit-tested on the host with a
// plain compiler: tools/test_bone_names.c builds this file directly.
//
// Why this exists: Free Fire's rig names are the Unity standard
// ("Bip001 Head", "Bip001-Head", "mixamorig:Head", ...) and the scene
// occasionally uses prefab nodes that CONTAIN the word head without
// being the head bone (BigHead scoops, MVP head signs, name plates).
// Every consumer (ESP box top, aim target, camera eye) must agree on
// exactly one node, so the matching rule lives in one place.

#ifdef __cplusplus
extern "C" {
#endif

// Lowercase, strip everything that is not [a-z0-9], write into out
// (always NUL-terminated, at most outSz-1 chars). Returns length.
int FFBoneNorm(const char *in, char *out, int outSz);

// 1 = this name is the head bone.
int FFBoneNameIsHead(const char *name);
// 1 = neck bone, 1 = chest/spine bone.
int FFBoneNameIsNeck(const char *name);
int FFBoneNameIsChest(const char *name);
// 0 = not a chest bone, higher = better chest candidate.
int FFBoneChestScore(const char *name);

// Stance → head/chest height (metres above the entity's feet). Used ONLY
// when the skeleton cannot be read; the live bone always wins.
// pose is the JKLBHBEFFAI physx pose (EPHYSXPOSE_*).
float FFBoneHeadHeightForPose(int pose);
// #201 — per-stance height learned from the live pose walk (0 = not yet).
void  FFBoneLearnHeadHeight(int pose, float h);
float FFBoneLearnedHeadHeight(int pose);
float FFBoneChestHeightForPose(int pose);
// 1 = the pose puts the head far below standing height (crouch/creep/
// sit/knockdown) — drives the "prone" box colour and the aim fallback.
int FFBonePoseIsDown(int pose);
// 1 = pose value is inside the enum range (guards a wrong offset read).
int FFBonePoseValid(int pose);

#ifdef __cplusplus
}
#endif
