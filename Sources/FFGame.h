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

// #129 real bones for the aimbot — Player ITransformNode fields
// (head@0x6D0, chest@0x6E0, neck@0x6D8) → node+0x10 Transform →
// posExt world pos. STALE v1.135.2: fields moved to 0x718-0x768,
// semantics unknown → refreshBones always reports unresolved and the
// aimbot falls back to approx offsets. tr: 0=unresolved, 1=resolved-miss,
// else ptr.
// pos[] was captured with ref = worldPos at capture time; the aim
// tick re-bases pos[] by the live worldPos delta every frame (pure
// math, no reads) so a 5 Hz refresh still tracks strafing targets.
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
@property (nonatomic, assign) FFBoneCache bones;           // #129 aim bones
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
