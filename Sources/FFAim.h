#pragma once
#import <Foundation/Foundation.h>
#include <math.h>

// ============================================================
// AIMBOT — góc xoay, smoothing, FOV check, quaternion helpers
// Dựa trên aim @0x100024280 từ NAPO-ESP-FF binary
// ============================================================

typedef struct {
    float x, y, z;
} FFAimVec3;

typedef struct {
    float x, y, z, w;
} FFAimVec4;

typedef struct {
    float m[16];
} FFAimMatrix;

@interface FFAim : NSObject

+ (instancetype)shared;

// Tính góc quay từ source đến target (degrees)
+ (float)calcYaw:(FFAimVec3)src to:(FFAimVec3)dst;
+ (float)calcPitch:(FFAimVec3)src to:(FFAimVec3)dst;

// Smooth aim: trả về góc đã smooth
+ (float)smoothAngle:(float)current target:(float)target factor:(float)factor;

// FOV check: target có trong FOV không
+ (BOOL)inFov:(FFAimVec3)src target:(FFAimVec3)dst fovDegrees:(float)fov;

// World → Screen (dùng view-projection matrix)
+ (BOOL)worldToScreen:(FFAimVec3)world
               matrix:(FFAimMatrix *)matrix
                screenW:(float)sw
                screenH:(float)sh
                  outX:(float *)outX
                  outY:(float *)outY
                  outZ:(float *)outZ;

// Get aim angle từ local player đến target bone
+ (void)aimAtBone:(uint64_t)boneAddr
      localPlayer:(uint64_t)localAddr
          matrix:(FFAimMatrix *)matrix
          screenW:(float)sw
          screenH:(float)sh
        outYaw:(float *)outYaw
       outPitch:(float *)outPitch;

// ============================================================
// QUATERNION HELPERS — Unity order (x, y, z, w)
// Dùng để thay lerp tuyến tính bằng slerp có giới hạn tốc độ,
// tránh "quay vòng" quanh đích và tránh giật khi đến gần.
// ============================================================

// Góc giữa hai quaternion, radian (0 = trùng, pi = ngược)
+ (float)angleBetween:(const float *)a target:(const float *)b;

// Sinh quaternion từ vector hướng (chuẩn hoá trong hàm).
// pitchSign = -1 → Unity convention (pitch dương = nhìn xuống), nên
// vector có y dương (đích ở trên) cho quaternion quay lên.
+ (void)quatFromDir:(FFAimVec3)dir out:(float *)out;
+ (void)quatFromDir:(FFAimVec3)dir pitchSign:(int)pitchSign out:(float *)out;

// Vector forward (hướng nhìn) từ quaternion
+ (FFAimVec3)forwardFromQuat:(const float *)q;

// Slerp có giới hạn: chỉ quay tối đa maxStep radian trong một lần gọi.
// tgt được sign-align với cur; nếu góc <= maxStep thì copy thẳng (snap).
+ (void)slerpStep:(const float *)cur
           target:(float *)tgt
           maxStep:(float)maxStep
               out:(float *)out;

@end
