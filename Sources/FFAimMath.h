#pragma once
#include <stdint.h>

// ============================================================
// FFAimMath — pure-C aim solver (host-testable, no Foundation)
// ============================================================
// Quaternion layout is Unity's: q[0]=x, q[1]=y, q[2]=z, q[3]=w.
// Conventions (Unity, left-handed, +Z forward, +Y up, +X right):
//   yaw   about +Y : positive turns forward from +Z toward +X (right)
//   pitch about +X : positive turns forward from +Z toward -Y (down)
//   forward(q)     = (sin(yaw)cos(pitch), -sin(pitch), cos(yaw)cos(pitch))
//
// The old aimbot computed the FULL absolute quaternion from a world
// direction. That is exact only when (a) the pivot the game rotates
// around is exactly the point we call "eye", (b) the pitch sign is
// right, and (c) the target point is exactly the bone the game uses
// for hit registration. Any of those being off by a little produces a
// *constant angular* error that grows with the elevation difference —
// the "enemy above → aim lands below, enemy below → aim lands above"
// symptom.
//
// The solver below is CLOSED-LOOP in screen space: it measures where
// the target is on screen right now (the VP matrix already accounts
// for the camera, the scope and the FOV) and rotates the CURRENT aim
// quaternion by exactly the angle that would move that pixel onto the
// centre. Errors in the pivot, the FOV, the scope offset or the pitch
// convention stop mattering: each tick the residual is re-measured and
// driven to zero.

#ifdef __cplusplus
extern "C" {
#endif

void  FFQuatNormalize(float q[4]);
void  FFQuatMul(const float a[4], const float b[4], float out[4]);
void  FFQuatForward(const float q[4], float out[3]);
// Rotate by `ang` radians about the WORLD +Y axis (pre-multiply).
void  FFQuatRotY(const float q[4], float ang, float out[4]);
// Rotate by `ang` radians about the LOCAL +X axis (post-multiply).
void  FFQuatRotX(const float q[4], float ang, float out[4]);
// Absolute quaternion from a world direction (legacy path, still used
// for the first lock / when no VP matrix is available).
void  FFQuatFromDir(const float d[3], int pitchSign, float out[4]);
// Angle between two quaternions (radians), sign-insensitive.
float FFQuatAngle(const float a[4], const float b[4]);
// Shortest-arc slerp step capped at maxStep radians; snaps when the
// remaining angle is <= maxStep.
void  FFQuatSlerpStep(const float cur[4], float tgt[4], float maxStep, float out[4]);

// One closed-loop steering step.
//   cur        : the aim quaternion the GAME currently holds
//   tx,ty      : target pixel (already projected through the live VP)
//   cx,cy      : view centre pixel (crosshair)
//   fx,fy      : focal length in pixels (fx = 0.5*W*|m0|, fy = 0.5*H*|m5|)
//   gain       : 0..1 fraction of the residual angle closed this tick
//   maxStep    : hard cap on the applied angle, radians
//   signYaw, signPitch : ±1 conventions, corrected at runtime by the
//                closed loop (flip when the error grows instead of
//                shrinking). Pass +1/+1 for the Unity convention.
void  FFAimStepScreen(const float cur[4],
                      float tx, float ty, float cx, float cy,
                      float fx, float fy,
                      float gain, float maxStep,
                      int signYaw, int signPitch,
                      float out[4]);

// Residual angle (radians) between the current aim direction and the
// target pixel offset — used by the self-correcting sign logic and by
// the telemetry line.
float FFAimResidualAngle(float tx, float ty, float cx, float cy,
                         float fx, float fy);

#ifdef __cplusplus
}
#endif
