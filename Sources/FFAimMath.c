#include "FFAimMath.h"
#include <math.h>

#ifdef __cplusplus
extern "C" {
#endif

static float ff_clampf(float v, float lo, float hi) {
    return v < lo ? lo : (v > hi ? hi : v);
}

void FFQuatNormalize(float q[4]) {
    float l = sqrtf(q[0]*q[0] + q[1]*q[1] + q[2]*q[2] + q[3]*q[3]);
    if (!(l > 1e-8f) || !isfinite(l)) { q[0] = 0.f; q[1] = 0.f; q[2] = 0.f; q[3] = 1.f; return; }
    q[0] /= l; q[1] /= l; q[2] /= l; q[3] /= l;
}

void FFQuatMul(const float a[4], const float b[4], float out[4]) {
    float x1 = a[0], y1 = a[1], z1 = a[2], w1 = a[3];
    float x2 = b[0], y2 = b[1], z2 = b[2], w2 = b[3];
    // Hamilton product, Unity order (x,y,z,w)
    out[0] = w1*x2 + x1*w2 + y1*z2 - z1*y2;
    out[1] = w1*y2 - x1*z2 + y1*w2 + z1*x2;
    out[2] = w1*z2 + x1*y2 - y1*x2 + z1*w2;
    out[3] = w1*w2 - x1*x2 - y1*y2 - z1*z2;
}

void FFQuatForward(const float q[4], float out[3]) {
    float x = q[0], y = q[1], z = q[2], w = q[3];
    out[0] = 2.f * (w * y + x * z);
    out[1] = 2.f * (y * z - w * x);
    out[2] = 1.f - 2.f * (x * x + y * y);
}

void FFQuatRotY(const float q[4], float ang, float out[4]) {
    float h = ang * 0.5f;
    float ry[4] = {0.f, sinf(h), 0.f, cosf(h)};
    FFQuatMul(ry, q, out);
}

void FFQuatRotX(const float q[4], float ang, float out[4]) {
    float h = ang * 0.5f;
    float rx[4] = {sinf(h), 0.f, 0.f, cosf(h)};
    FFQuatMul(q, rx, out);
}

void FFQuatFromDir(const float d[3], int pitchSign, float out[4]) {
    float len = sqrtf(d[0]*d[0] + d[1]*d[1] + d[2]*d[2]);
    if (!(len > 1e-6f) || !isfinite(len)) {
        out[0] = out[1] = out[2] = 0.f; out[3] = 1.f; return;
    }
    float x = d[0] / len, y = d[1] / len, z = d[2] / len;
    float yaw = atan2f(x, z);
    float pitch = asinf(ff_clampf(y, -1.f, 1.f)) * (float)pitchSign;
    float cy = cosf(yaw * 0.5f), sy = sinf(yaw * 0.5f);
    float cp = cosf(pitch * 0.5f), sp = sinf(pitch * 0.5f);
    out[0] = cy * sp;
    out[1] = sy * cp;
    out[2] = -sy * sp;
    out[3] = cy * cp;
    FFQuatNormalize(out);
}

float FFQuatAngle(const float a[4], const float b[4]) {
    float d = fabsf(a[0]*b[0] + a[1]*b[1] + a[2]*b[2] + a[3]*b[3]);
    if (d > 1.f) d = 1.f;
    if (d < 0.f) d = 0.f;
    return 2.f * acosf(d);
}

void FFQuatSlerpStep(const float cur[4], float tgt[4], float maxStep, float out[4]) {
    float dot = cur[0]*tgt[0] + cur[1]*tgt[1] + cur[2]*tgt[2] + cur[3]*tgt[3];
    if (dot < 0.f) {
        tgt[0] = -tgt[0]; tgt[1] = -tgt[1]; tgt[2] = -tgt[2]; tgt[3] = -tgt[3];
        dot = -dot;
    }
    if (dot > 1.f) dot = 1.f;
    float omega = acosf(dot);          // HALF the rotation angle
    float theta = 2.f * omega;         // the real rotation angle
    if (maxStep <= 0.f || theta <= maxStep || omega < 1e-5f) {
        out[0] = tgt[0]; out[1] = tgt[1]; out[2] = tgt[2]; out[3] = tgt[3];
        FFQuatNormalize(out);
        return;
    }
    float t = maxStep / theta;
    float s = sinf((1.f - t) * omega) / sinf(omega);
    float sp = sinf(t * omega) / sinf(omega);
    for (int i = 0; i < 4; i++) out[i] = cur[i] * s + tgt[i] * sp;
    FFQuatNormalize(out);
}

float FFAimResidualAngle(float tx, float ty, float cx, float cy,
                         float fx, float fy) {
    if (!(fx > 1.f) || !(fy > 1.f)) return 0.f;
    float ax = atanf((tx - cx) / fx);
    float ay = atanf((ty - cy) / fy);
    return sqrtf(ax * ax + ay * ay);
}

void FFAimStepScreen(const float cur[4],
                     float tx, float ty, float cx, float cy,
                     float fx, float fy,
                     float gain, float maxStep,
                     int signYaw, int signPitch,
                     float out[4]) {
    if (!(fx > 1.f)) fx = 1.f;
    if (!(fy > 1.f)) fy = 1.f;
    if (!(gain > 0.f)) gain = 1.f;
    // #209 — gain is allowed to EXCEED 1 now. The game's camera does not
    // apply our whole quaternion step: the 21:59/22:00 logs measure the
    // view turning 0.12–0.6 of the commanded step (`err=11.0deg` vs
    // `turn=1.20deg/tick`, `err=3.1` vs `turn=0.49`), so a "full step"
    // still needs 5–10 ticks to land — the user's "aim bắt chậm, cà giật".
    // FFCheat now estimates that ratio live and commands the reciprocal.
    // 4.0 is the ceiling: beyond it a single tick could overshoot by 4×
    // the residual and the crosshair would ring around the head.
    if (gain > 4.f) gain = 4.f;

    // Pixel offset → angle. tan(angle) = offset / focal.
    float angYaw   = atanf((tx - cx) / fx) * (float)signYaw;
    float angPitch = atanf((ty - cy) / fy) * (float)signPitch;

    angYaw   *= gain;
    angPitch *= gain;

    // Cap the COMBINED step (a huge delta is what the game clamps,
    // which reads as "aim teleports then snaps back").
    if (maxStep > 0.f) {
        float mag = sqrtf(angYaw * angYaw + angPitch * angPitch);
        if (mag > maxStep && mag > 1e-6f) {
            float k = maxStep / mag;
            angYaw *= k;
            angPitch *= k;
        }
    }

    float q1[4];
    FFQuatRotY(cur, angYaw, q1);      // world yaw: pre-multiply
    FFQuatRotX(q1, angPitch, out);    // local pitch: post-multiply
    FFQuatNormalize(out);
}

#ifdef __cplusplus
}
#endif
