#pragma once
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#include <stdint.h>

typedef struct { float x, y, z; } FFVector3;
typedef struct { float m[4][4]; } FFMatrix4x4;

// #126 pos-resolve cache — the full readWorldPos ends in window
// SCANS (84 + 248 vm_reads) that must never run at 60 Hz; they were
// the severe ESP lag. path: 0 unset, 1 ext-walk, 2 nat+off,
// 3 raw+off, -1 failed (keep last pos until the next0.5s scan).
typedef struct {
    uint64_t ent;
    int8_t   path;
    uint64_t nat;
    int      off;
} FFPosCache;

// 2026-12-18: bones are RESOLVED now — the old fixed "head@0x6D0"
// offsets were audited against dump.cs and are simply not bones
// (0x6D0 is a bool, 0x6D8 a HashSet, 0x6E0 an EAimAssist enum).
// The real source is Entity.m_cachedTransformNodeDic @0x48 —
// Dictionary<string, ITransformNode> — where the game itself looks up
// "Head"/"Neck"/"Spine" by name. FFBoneCache is kept only so older
// call sites still compile; pos[]/ok[] are filled from the dictionary
// lookup (index 0 = head, 1 = chest, 2 = neck).
typedef struct {
    uint64_t  tr[3];
    FFVector3 pos[3];
    FFVector3 ref;
    uint8_t   ok[3];
} FFBoneCache;

@interface FFPlayer : NSObject
@property (nonatomic, assign) uint64_t address;
@property (nonatomic, assign) int index;
@property (nonatomic, assign) int team;
@property (nonatomic, assign) int hp, maxHp;
@property (nonatomic, assign) BOOL alive, knocked, visible, isTeammate;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, assign) FFVector3 worldPos, headPos, chestPos;
@property (nonatomic, assign) CGPoint headScreen, feetScreen, center;
@property (nonatomic, assign) float headScreenX, headScreenY;
@property (nonatomic, assign) float feetScreenX, feetScreenY;
@property (nonatomic, assign) float chestScreenX, chestScreenY;
@property (nonatomic, assign) float distance, screenHeight;
@property (nonatomic, assign) int hpVarIdx;              // #100 PRI var idx of HP
@property (nonatomic, assign) uint64_t priPool, priItems; // #100 cached for refresh
@property (nonatomic, assign) FFPosCache posCache;         // #126
@property (nonatomic, assign) FFBoneCache bones;           // bone cache (head/chest/neck)

// --- 2026-12-18 bone / stance / death state -------------------------
@property (nonatomic, assign) uint64_t headNode;   // ITransformNode* "Head" (0 = unresolved)
@property (nonatomic, assign) uint64_t headTr;     // its managed Transform*
@property (nonatomic, assign) uint64_t chestNode;  // ITransformNode* chest/spine
@property (nonatomic, assign) BOOL     headBoneOK; // headPos came from the live bone
// #230 — when the head was last MEASURED (a true reading, not the
// stance table): pick/aim only use a head younger than this.0 = never.
@property (nonatomic, assign) CFAbsoluteTime headMeasAt;
@property (nonatomic, assign) int      pose;       // JKLBHBEFFAI physx pose (-1 unknown)
@property (nonatomic, assign) BOOL     stanceDown; // crouch / creep / sit / knockdown
@property (nonatomic, assign) BOOL     charDead;   // authoritative death (roster OR hp OR pose)
@property (nonatomic, assign) float    headHeight; // metres above feet this frame

- (void)updateFromAddress:(uint64_t)addr;
@end

@interface FFGame : NSObject

+ (instancetype)shared;

// Resolved pointers (từ IL2CPP runtime)
@property (nonatomic, assign) uint64_t matchInstance;
@property (nonatomic, assign) uint64_t localPlayer;
@property (nonatomic, assign) uint64_t entityDict;
@property (nonatomic, assign) uint64_t cameraTransform;

// State
@property (strong) NSArray<FFPlayer *> *players;   // #103 atomic: scan writes / main reads
@property (nonatomic, assign) FFVector3 localPos;
@property (nonatomic, assign) int localTeam;
@property (nonatomic, assign) FFMatrix4x4 viewMatrix;

// Resolve all IL2CPP pointers (gọi 1 lần khi start)
- (BOOL)resolve;

// Đọc players mỗi frame
- (void)update;

// World → Screen
- (CGPoint)worldToScreen:(FFVector3)pos;

@end
