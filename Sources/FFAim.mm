#import "FFAim.h"
#include <math.h>

#define DEG2RAD(d) ((d) * 3.14159265358979f / 180.0f)
#define RAD2DEG(r) ((r) * 180.0f / 3.14159265358979f)

static const float FFAIM_PI_F = 3.14159265358979f;

@implementation FFAim

+ (instancetype)shared {
    static FFAim *inst;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ inst = [self new]; });
    return inst;
}

// ============================================================
// ANGLE CALCULATIONS (dựa trên aim @0x100024280)
// ============================================================

+ (float)calcYaw:(FFAimVec3)src to:(FFAimVec3)dst {
    float dx = dst.x - src.x;
    float dz = dst.z - src.z;
    return RAD2DEG(atan2f(dx, dz));
}

+ (float)calcPitch:(FFAimVec3)src to:(FFAimVec3)dst {
    float dx = dst.x - src.x;
    float dy = dst.y - src.y;
    float dz = dst.z - src.z;
    float dist = sqrtf(dx * dx + dz * dz);
    return RAD2DEG(atan2f(dy, dist));
}

// ============================================================
// SMOOTHING (exponential smoothing)
// ============================================================

+ (float)smoothAngle:(float)current target:(float)target factor:(float)factor {
    if (factor <= 1.0f) return target;

    float diff = target - current;
    // Normalize angle difference to [-180, 180]
    while (diff > 180.0f) diff -= 360.0f;
    while (diff < -180.0f) diff += 360.0f;

    return current + diff / factor;
}

// ============================================================
// FOV CHECK
// ============================================================

+ (BOOL)inFov:(FFAimVec3)src target:(FFAimVec3)dst fovDegrees:(float)fov {
    float yaw = [self calcYaw:src to:dst];
    float pitch = [self calcPitch:src to:dst];

    // Giả sử local player đang nhìn về yaw=0, pitch=0
    // (cần adjust theo camera rotation thực tế)
    float halfFov = fov / 2.0f;
    return (fabsf(yaw) <= halfFov && fabsf(pitch) <= halfFov);
}

// ============================================================
// WORLD → SCREEN (view-projection matrix)
// ============================================================

+ (BOOL)worldToScreen:(FFAimVec3)world
               matrix:(FFAimMatrix *)matrix
                screenW:(float)sw
                screenH:(float)sh
                  outX:(float *)outX
                  outY:(float *)outY
                  outZ:(float *)outZ {
    if (!matrix) return NO;

    float *m = matrix->m;

    // Clip space
    float cx = world.x * m[0] + world.y * m[4] + world.z * m[8]  + m[12];
    float cy = world.x * m[1] + world.y * m[5] + world.z * m[9]  + m[13];
    float cz = world.x * m[2] + world.y * m[6] + world.z * m[10] + m[14];
    float cw = world.x * m[3] + world.y * m[7] + world.z * m[11] + m[15];

    if (cw < 0.001f) return NO; // behind camera

    // NDC
    float nx = cx / cw;
    float ny = cy / cw;

    // Screen coords
    *outX = (nx + 1.0f) * 0.5f * sw;
    *outY = (1.0f - ny) * 0.5f * sh;
    *outZ = cw;

    return YES;
}

// ============================================================
// AIM AT BONE — kết hợp đọc vị trí + tính góc
// ============================================================

+ (void)aimAtBone:(uint64_t)boneAddr
      localPlayer:(uint64_t)localAddr
          matrix:(FFAimMatrix *)matrix
          screenW:(float)sw
          screenH:(float)sh
        outYaw:(float *)outYaw
       outPitch:(float *)outPitch {

    // Đọc vị trí bone (world position)
    FFAimVec3 bonePos = {0};
    // Giả sử boneAddr đã trỏ tới world position (x, y, z floats)
    // Cần đọc từ memory — caller responsibility

    // Đọc vị trí local player
    FFAimVec3 localPos = {0};
    // Tương tự

    // Tính góc
    if (outYaw) *outYaw = [self calcYaw:localPos to:bonePos];
    if (outPitch) *outPitch = [self calcPitch:localPos to:bonePos];
}

// ============================================================
// QUATERNION HELPERS
// ============================================================

+ (float)angleBetween:(const float *)a target:(const float *)b {
    float d = fabsf(a[0] * b[0] + a[1] * b[1] + a[2] * b[2] + a[3] * b[3]);
    if (d > 1.f) d = 1.f;
    if (d < 0.f) d = 0.f;
    return 2.f * acosf(d);
}

+ (void)quatFromDir:(FFAimVec3)dir out:(float *)out {
    [self quatFromDir:dir pitchSign:1 out:out];
}

+ (void)quatFromDir:(FFAimVec3)dir pitchSign:(int)pitchSign out:(float *)out {
    float len = sqrtf(dir.x * dir.x + dir.y * dir.y + dir.z * dir.z);
    if (len < 1e-6f) {
        out[0] = 0.f; out[1] = 0.f; out[2] = 0.f; out[3] = 1.f;
        return;
    }
    float x = dir.x / len;
    float y = dir.y / len;
    float z = dir.z / len;
    float yaw = atan2f(x, z);
    float syArg = (y > 1.f) ? 1.f : ((y < -1.f) ? -1.f : y);
    float pitch = asinf(syArg) * (float)pitchSign;
    float cy = cosf(yaw * 0.5f), sy = sinf(yaw * 0.5f);
    float cp = cosf(pitch * 0.5f), sp = sinf(pitch * 0.5f);
    // q = qY(yaw) * qX(pitch) — khớp với công thức cũ trong aimTickWork
    out[0] = cy * sp;
    out[1] = sy * cp;
    out[2] = -sy * sp;
    out[3] = cy * cp;
}

+ (FFAimVec3)forwardFromQuat:(const float *)q {
    float x = q[0], y = q[1], z = q[2], w = q[3];
    FFAimVec3 f;
    f.x = 2.f * (w * y + x * z);
    f.y = 2.f * (y * z - w * x);
    f.z = 1.f - 2.f * (x * x + y * y);
    return f;
}

+ (void)slerpStep:(const float *)cur
           target:(float *)tgt
           maxStep:(float)maxStep
               out:(float *)out {
    float dot = cur[0] * tgt[0] + cur[1] * tgt[1] + cur[2] * tgt[2] + cur[3] * tgt[3];
    if (dot < 0.f) {
        tgt[0] = -tgt[0]; tgt[1] = -tgt[1]; tgt[2] = -tgt[2]; tgt[3] = -tgt[3];
        dot = -dot;
    }
    if (dot > 1.f) dot = 1.f;

    // omega là NỬA góc quay (góc giữa hai quaternion trong không gian
    // 4 chiều); góc quay thật = 2*omega. Dùng trực tiếp omega làm bước
    // quay sẽ gấp đôi tốc độ (đã từng là lỗi: step 0.05 rad đo được
    // 0.10 rad).
    float omega = acosf(dot);
    float theta = 2.f * omega;
    if (maxStep <= 0.f || theta <= maxStep || omega < 1e-5f) {
        // Snap: copy thẳng target (đã chuẩn hoá) — cần thiết để aim
        // "khóa" thay vì quay vòng quanh đích khi sai số rất nhỏ.
        out[0] = tgt[0]; out[1] = tgt[1]; out[2] = tgt[2]; out[3] = tgt[3];
        float l = sqrtf(out[0] * out[0] + out[1] * out[1] + out[2] * out[2] + out[3] * out[3]);
        if (l > 1e-6f) { out[0] /= l; out[1] /= l; out[2] /= l; out[3] /= l; }
        return;
    }

    float t = maxStep / theta;
    float s = sinf((1.f - t) * omega) / sinf(omega);
    float sp = sinf(t * omega) / sinf(omega);
    for (int i = 0; i < 4; i++) out[i] = cur[i] * s + tgt[i] * sp;
    float l = sqrtf(out[0] * out[0] + out[1] * out[1] + out[2] * out[2] + out[3] * out[3]);
    if (l > 1e-6f) { out[0] /= l; out[1] /= l; out[2] /= l; out[3] /= l; }
}

@end
