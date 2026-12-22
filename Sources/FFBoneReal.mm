#import "FFBoneReal.h"
#import "FFMemory.h"
#import "FFManaged.h"
#import "FFOffsets.h"
#include <string.h>
#include <math.h>
#include <stdio.h>

// ============================================================
// FFBoneReal — implementation  (v2, 2026-12-22 device-log verdict)
// ============================================================
// Build-log autopsy (20:29–20:30 session):
//
//   headReal: PTL=))) head=(29.51,9.40,62.48) dy=1.05 … idx=42
//   bone2: PTL=))) dictHead/m38:dy1.05/l1.05 dictChest/m38:dy1.08/l1.09
//          n718[8](LeftAnkle)/m38:dy0.89 n718[12](LeftToe)/m38:dy1.19
//
// The node→Transform chain is RIGHT (idx 42 = the head slot of the rig,
// identical across avatars), but the Fl0rk entry compose at every mo
// COLLAPSES every bone of a body onto one diagonal point (dy≈lat, ankle
// at 0.89 m, toe at 1.19 m — anatomically impossible). The old bands
// (head lat ≤ 1.25) could not tell that junk from a leaning head, so it
// latched and served. v2 therefore never trusts a single bone:
//
//   * an ANCHOR is mandatory — bone_Root must sit at the feet
//     (dy −0.40…0.60) or bone_Hips in its band, AND
//   * the DIFFERENTIALS must be anatomical:
//       head−root dy ∈ [0.35, 1.95],  head−hips dy ∈ [0.15, 1.30],
//       |head−chest| ∈ [0.08, 1.10], head ≥ chest − 0.15
//   * the head stays on the body column (lat ≤ 0.75; measured leans in
//     the device log top out at 0.46).
//
// The collapsed junk produces head≈chest≈hips≈root, so every differential
// fails and no layout can latch — the module simply stays silent and the
// pose-chain/tracker rungs (the only REAL heads in the log) carry the aim.
// If a layout DOES latch, the geometry proof says it is the real skeleton.

static char sStatus[192] = "real: not tried";

// global matrix-offset latch state (used by the compose helpers below)
static int sMoLatched_ = 0;
static int sMoValue = 0;
static int sFailRun = 0;

static BOOL ffbr_ptr(uint64_t p) {
    return (p > 0x100000000ULL && p < 0x800000000ULL);
}

static uint64_t ffbr_r64(uint64_t a) {
    uint64_t v = 0;
    if (![[FFMemory shared] read:a to:&v size:8]) return 0;
    return v;
}

static float ffbr_lat(const float a[3], const float feet[3]) {
    float dx = a[0] - feet[0], dz = a[2] - feet[2];
    return sqrtf(dx * dx + dz * dz);
}

// ---- role bands (metres above / lateral from the entity's feet) --------
// Latitudes tightened in v2: the only measured head lean in the device
// log is ≤ 0.46 m; the collapsed compose junk lives at lat ≈ 0.5–1.2.
#define FFBR_HEAD_DY_LO   0.28f
#define FFBR_HEAD_DY_HI   2.35f
#define FFBR_HEAD_LAT     0.75f
#define FFBR_CHEST_DY_LO  0.20f
#define FFBR_CHEST_DY_HI  1.95f
#define FFBR_CHEST_LAT    0.80f
#define FFBR_NECK_DY_LO   0.25f
#define FFBR_NECK_DY_HI   2.15f
#define FFBR_NECK_LAT     0.80f
#define FFBR_HIPS_DY_LO   0.15f
#define FFBR_HIPS_DY_HI   1.45f
#define FFBR_HIPS_LAT     0.80f
#define FFBR_ROOT_DY_LO  -0.40f
#define FFBR_ROOT_DY_HI   0.60f
#define FFBR_ROOT_LAT_MAX 0.60f

enum { FFBR_ROLE_HEAD = 0, FFBR_ROLE_CHEST, FFBR_ROLE_NECK,
       FFBR_ROLE_HIPS, FFBR_ROLE_ROOT };

static BOOL ffbr_band(float dy, float lat, int role) {
    switch (role) {
        case FFBR_ROLE_HEAD:
            return (dy >= FFBR_HEAD_DY_LO && dy <= FFBR_HEAD_DY_HI &&
                    lat <= FFBR_HEAD_LAT);
        case FFBR_ROLE_CHEST:
            return (dy >= FFBR_CHEST_DY_LO && dy <= FFBR_CHEST_DY_HI &&
                    lat <= FFBR_CHEST_LAT);
        case FFBR_ROLE_NECK:
            return (dy >= FFBR_NECK_DY_LO && dy <= FFBR_NECK_DY_HI &&
                    lat <= FFBR_NECK_LAT);
        case FFBR_ROLE_HIPS:
            return (dy >= FFBR_HIPS_DY_LO && dy <= FFBR_HIPS_DY_HI &&
                    lat <= FFBR_HIPS_LAT);
        case FFBR_ROLE_ROOT:
            return (dy >= FFBR_ROOT_DY_LO && dy <= FFBR_ROOT_DY_HI &&
                    lat <= FFBR_ROOT_LAT_MAX);
    }
    return NO;
}

// ---- the Fl0rk entry compose (identical math to posExtIdx / ----
// ffBone2Diag). Entry (48 B): pos@0x00, quat@0x10, scale@0x20.
static BOOL ffbr_composeAt(uint64_t nat, int mo, float out[3],
                           uint32_t *indexOut) {
    if (!ffbr_ptr(nat) || mo <= 0) return NO;
    FFMemory *mem = [FFMemory shared];
    uint64_t matrix = 0, list = 0, idxs = 0;
    uint32_t index = 0;
    if (![mem read:nat + (uint64_t)mo to:&matrix size:8]) return NO;
    if (![mem read:nat + (uint64_t)mo + 8 to:&index size:4]) return NO;
    if (!ffbr_ptr(matrix) || index > 4096) return NO;
    if (![mem read:matrix + 0x18 to:&list size:8]) return NO;
    if (![mem read:matrix + 0x20 to:&idxs size:8]) return NO;
    if (!ffbr_ptr(list) || !ffbr_ptr(idxs)) return NO;

    float e[12];
    if (![mem read:list + (uint64_t)48 * index to:e size:48]) return NO;
    float result[3] = { e[0], e[1], e[2] };
    int32_t ti = 0;
    if (![mem read:idxs + (uint64_t)4 * index to:&ti size:4]) return NO;

    BOOL ok = YES;
    int hops = 0;
    while (ti >= 0 && hops++ < 32) {
        if (ti > 100000) { ok = NO; break; }
        float m48[12];
        if (![mem read:list + (uint64_t)48 * (uint64_t)ti
                     to:m48 size:48]) { ok = NO; break; }
        float px = m48[0], py = m48[1], pz = m48[2];
        float rx = m48[4], ry = m48[5], rz = m48[6], rw = m48[7];
        float sx = m48[8], sy = m48[9], sz = m48[10];
        float qn = rx * rx + ry * ry + rz * rz + rw * rw;
        if (!(qn > 0.5f && qn < 1.5f)) { ok = NO; break; }

        float scaleX = result[0] * sx;
        float scaleY = result[1] * sy;
        float scaleZ = result[2] * sz;

        result[0] = px + scaleX +
            (scaleX * ((ry * ry * -2.0f) - (rz * rz * 2.0f))) +
            (scaleY * ((rw * rz * -2.0f) - (ry * rx * -2.0f))) +
            (scaleZ * ((rz * rx * 2.0f) - (rw * ry * -2.0f)));
        result[1] = py + scaleY +
            (scaleX * ((rx * ry * 2.0f) - (rw * rz * -2.0f))) +
            (scaleY * ((rz * rz * -2.0f) - (rx * rx * 2.0f))) +
            (scaleZ * ((rw * ry * -2.0f) - (rz * rx * -2.0f)));
        result[2] = pz + scaleZ +
            (scaleX * ((rw * rz * 2.0f) - (ry * rx * -2.0f))) +
            (scaleY * ((rw * ry * 2.0f) - (rx * rx * -2.0f))) +
            (scaleZ * ((rx * rx * -2.0f) - (ry * ry * 2.0f)));

        int32_t nti = 0;
        if (![mem read:idxs + (uint64_t)4 * (uint64_t)ti
                     to:&nti size:4]) { ok = NO; break; }
        ti = nti;
    }
    if (!ok) return NO;
    if (!isfinite(result[0]) || !isfinite(result[1]) || !isfinite(result[2]))
        return NO;
    if (fabsf(result[0]) > 2000.f || fabsf(result[2]) > 2000.f) return NO;
    if (result[1] < -100.f || result[1] > 2000.f) return NO;
    if (result[0] == 0.f && result[1] == 0.f && result[2] == 0.f) return NO;
    out[0] = result[0]; out[1] = result[1]; out[2] = result[2];
    if (indexOut) *indexOut = index;
    return YES;
}

// ---- per-Transform compose layout cache (latched mo only) --------------
typedef struct {
    uint64_t tr;
    uint64_t nat;
    uint32_t index;
    CFAbsoluteTime at;
} FFBRLayout;

#define FFBR_LAYOUT_N 128
static FFBRLayout sLayouts[FFBR_LAYOUT_N];
static int sLayoutNext = 0;

static FFBRLayout *ffbr_layoutFor(uint64_t tr) {
    for (int i = 0; i < FFBR_LAYOUT_N; i++)
        if (sLayouts[i].tr == tr) return &sLayouts[i];
    return NULL;
}

// Compose one managed Transform at the LATCHED mo (cached nat/index).
static BOOL ffbr_worldLatched(uint64_t tr, float out[3], uint32_t *indexOut) {
    if (!ffbr_ptr(tr) || !sMoLatched_) return NO;
    FFBRLayout *lc = ffbr_layoutFor(tr);
    CFAbsoluteTime t = CFAbsoluteTimeGetCurrent();
    if (lc && (t - lc->at) < 30.0) {
        if (ffbr_composeAt(lc->nat, sMoValue, out, NULL)) {
            lc->at = t;
            if (indexOut) *indexOut = lc->index;
            return YES;
        }
    }
    uint64_t nat = ffbr_r64(tr + OFF_MANAGED_CACHED_PTR);
    if (!ffbr_ptr(nat)) return NO;
    uint32_t ix = 0;
    if (!ffbr_composeAt(nat, sMoValue, out, &ix)) return NO;
    if (!lc) {
        lc = &sLayouts[sLayoutNext % FFBR_LAYOUT_N];
        sLayoutNext++;
    }
    lc->tr = tr; lc->nat = nat; lc->index = ix; lc->at = t;
    if (indexOut) *indexOut = ix;
    return YES;
}

// ---- the global matrix-offset latch (differential-validated) -----------
// One mo serves every Transform (same native class). The latch needs a
// HEAD plus an ANCHOR (root at the feet, or hips in band) whose composed
// DIFFERENTIALS are anatomical — the collapsed junk (all bones at one
// point) cannot satisfy head−root ≥ 0.35 / head−hips ≥ 0.15, so it can
// never latch.
static const int kMoCand[8] = { 0x28, 0x30, 0x38, 0x40, 0x48, 0x50, 0x58, 0x60 };

static uint64_t ffbr_nodeTr(uint64_t node) {
    if (!ffbr_ptr(node)) return 0;
    uint64_t tr = ffbr_r64(node + OFF_NODE_TRANSFORM);
    if (ffbr_ptr(tr)) return tr;
    uint64_t nat = ffbr_r64(node + OFF_MANAGED_CACHED_PTR);
    if (ffbr_ptr(nat)) return node;          // raw managed Transform
    return 0;
}

// Differential + anchor validation of one (head, chest, hips, root) set.
static BOOL ffbr_geomOK(const float head[3], const float chest[3], int hasChest,
                        const float hips[3], int hasHips,
                        const float root[3], int hasRoot,
                        const float feet[3]) {
    float hdy = head[1] - feet[1];
    if (!ffbr_band(hdy, ffbr_lat(head, feet), FFBR_ROLE_HEAD)) return NO;

    // collapse check: the junk compose puts every bone on one point
    if (hasChest) {
        float dx = head[0] - chest[0], dy = head[1] - chest[1],
              dz = head[2] - chest[2];
        float d = sqrtf(dx * dx + dy * dy + dz * dz);
        if (d < 0.08f || d > 1.10f) return NO;   // collapsed / absurd split
        if (dy < -0.15f) return NO;               // head under the chest
    }

    // anchor REQUIRED: root at the feet, or hips in its band
    int anchored = 0;
    if (hasRoot) {
        float rdy = root[1] - feet[1];
        if (ffbr_band(rdy, ffbr_lat(root, feet), FFBR_ROLE_ROOT) &&
            (hdy - rdy) >= 0.35f && (hdy - rdy) <= 1.95f)
            anchored = 1;
    }
    if (!anchored && hasHips) {
        float pdy = hips[1] - feet[1];
        float dx = head[0] - hips[0], dz = head[2] - hips[2];
        float hlat2 = sqrtf(dx * dx + dz * dz);
        if (ffbr_band(pdy, ffbr_lat(hips, feet), FFBR_ROLE_HIPS) &&
            (hdy - pdy) >= 0.15f && (hdy - pdy) <= 1.30f && hlat2 <= 0.90f)
            anchored = 1;
    }
    return anchored ? YES : NO;
}

// Try every mo: compose the head + anchors and require the geometry.
static int ffbr_latchMo(uint64_t headTr, uint64_t chestTr, uint64_t hipsTr,
                        uint64_t rootTr, const float feet[3]) {
    for (int i = 0; i < 8; i++) {
        int mo = kMoCand[i];
        sMoValue = mo;   // ffbr_worldLatched uses sMoValue
        float hp[3] = {0,0,0}, cp[3] = {0,0,0}, pp[3] = {0,0,0}, rp[3] = {0,0,0};
        int hasC = 0, hasH = 0, hasR = 0;
        uint64_t nat = ffbr_r64(headTr + OFF_MANAGED_CACHED_PTR);
        if (!ffbr_ptr(nat)) continue;
        if (!ffbr_composeAt(nat, mo, hp, NULL)) continue;
        if (ffbr_ptr(chestTr)) {
            uint64_t cn = ffbr_r64(chestTr + OFF_MANAGED_CACHED_PTR);
            hasC = ffbr_ptr(cn) && ffbr_composeAt(cn, mo, cp, NULL);
        }
        if (ffbr_ptr(hipsTr)) {
            uint64_t hn = ffbr_r64(hipsTr + OFF_MANAGED_CACHED_PTR);
            hasH = ffbr_ptr(hn) && ffbr_composeAt(hn, mo, pp, NULL);
        }
        if (ffbr_ptr(rootTr)) {
            uint64_t rn = ffbr_r64(rootTr + OFF_MANAGED_CACHED_PTR);
            hasR = ffbr_ptr(rn) && ffbr_composeAt(rn, mo, rp, NULL);
        }
        if (!ffbr_geomOK(hp, cp, hasC, pp, hasH, rp, hasR, feet)) continue;
        sMoLatched_ = 1;
        sFailRun = 0;
        snprintf(sStatus, sizeof(sStatus),
                 "real: mo=0x%X latch OK (root=%d hips=%d chest=%d) hdy=%.2f",
                 mo, hasR, hasH, hasC, (double)(hp[1] - feet[1]));
        return YES;
    }
    sMoValue = 0;
    return NO;
}

// ---- field table (BoneOffsets.md 2026-12-22, symbol-verified) ----------
BOOL FFBoneRealSolve(uint64_t player, const float feet[3],
                     FFBoneRealHit *out) {
    if (!out || !ffbr_ptr(player) || !feet) return NO;
    memset(out, 0, sizeof(*out));

    uint64_t headA  = ffbr_r64(player + OFF_PLAYER_HEADNODE_GETTER);
    uint64_t headB  = ffbr_r64(player + OFF_PLAYER_HEADNODE_GETHEADTF);
    uint64_t chestN = ffbr_r64(player + OFF_PLAYER_CHESTNODE_GETTER);
    uint64_t neckN  = ffbr_r64(player + OFF_PLAYER_NECKNODE_GETTER);
    uint64_t hipsN  = ffbr_r64(player + OFF_PLAYER_HIPSNODE_GETTER);
    uint64_t rootN  = ffbr_r64(player + OFF_PLAYER_ROOTNODE_ROOTTF);
    if (!ffbr_ptr(rootN))
        rootN = ffbr_r64(player + OFF_PLAYER_ROOTNODE_BONEROOT);

    uint64_t headTr = 0, chestTr = 0, neckTr = 0, hipsTr = 0, rootTr = 0;
    int headField = 0;
    if (ffbr_ptr(headA)) {
        headTr = ffbr_nodeTr(headA);
        if (ffbr_ptr(headTr)) headField = OFF_PLAYER_HEADNODE_GETTER;
    }
    if (!ffbr_ptr(headTr) && ffbr_ptr(headB)) {
        headTr = ffbr_nodeTr(headB);
        if (ffbr_ptr(headTr)) {
            headField = OFF_PLAYER_HEADNODE_GETHEADTF;
            headA = headB;
        }
    }
    chestTr = ffbr_nodeTr(chestN);
    neckTr  = ffbr_nodeTr(neckN);
    hipsTr  = ffbr_nodeTr(hipsN);
    rootTr  = ffbr_nodeTr(rootN);

    if (!ffbr_ptr(headTr)) {
        snprintf(sStatus, sizeof(sStatus), "real: no head node (0xA98/0x720 empty)");
        return NO;
    }

    // ---- latch the layout (rate-limited while unresolved) --------------
    if (!sMoLatched_) {
        static CFAbsoluteTime sLatchAt = 0;
        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        if (now - sLatchAt > 0.50) {
            sLatchAt = now;
            ffbr_latchMo(headTr, chestTr, hipsTr, rootTr, feet);
        }
        if (!sMoLatched_) {
            // No differentially-validated layout ⇒ stay silent. The pose
            // chain / tracker rungs carry the aim; junk can never leak.
            return NO;
        }
    }

    // ---- compose head + anchors at the latched mo ----------------------
    float hp[3] = {0,0,0}, cp[3] = {0,0,0}, pp[3] = {0,0,0}, rp[3] = {0,0,0};
    uint32_t hix = 0;
    if (!ffbr_worldLatched(headTr, hp, &hix)) goto miss;
    {
        int hasC = ffbr_ptr(chestTr) && ffbr_worldLatched(chestTr, cp, NULL);
        int hasH = ffbr_ptr(hipsTr) && ffbr_worldLatched(hipsTr, pp, NULL);
        int hasR = ffbr_ptr(rootTr) && ffbr_worldLatched(rootTr, rp, NULL);
        if (!ffbr_geomOK(hp, cp, hasC, pp, hasH, rp, hasR, feet)) goto miss;

        out->head[0] = hp[0]; out->head[1] = hp[1]; out->head[2] = hp[2];
        out->hasHead = 1;
        out->headNode = headA;
        out->headTr = headTr;
        out->headField = headField;
        out->mo = sMoValue;
        out->index = hix;
        if (hasC) {
            memcpy(out->chest, cp, sizeof(cp));
            out->hasChest = 1;
            out->chestNode = chestN;
            out->chestTr = chestTr;
        }
        if (hasH) {
            memcpy(out->hips, pp, sizeof(pp));
            out->hasHips = 1;
        }
        if (hasR) memcpy(out->root, rp, sizeof(rp));
        if (ffbr_ptr(neckTr)) {
            float np[3];
            if (ffbr_worldLatched(neckTr, np, NULL) &&
                ffbr_band(np[1] - feet[1], ffbr_lat(np, feet), FFBR_ROLE_NECK)) {
                memcpy(out->neck, np, sizeof(np));
                out->hasNeck = 1;
            }
        }
        sFailRun = 0;
        snprintf(sStatus, sizeof(sStatus),
                 "real: head src=0x%X mo=0x%X idx=%u dy=%.2f lat=%.2f",
                 (unsigned)headField, sMoValue, (unsigned)hix,
                 (double)(hp[1] - feet[1]), (double)ffbr_lat(hp, feet));
        return YES;
    }

miss:
    if (++sFailRun > 60) {
        sMoLatched_ = 0;
        sMoValue = 0;
        sFailRun = 0;
        memset(sLayouts, 0, sizeof(sLayouts));
        snprintf(sStatus, sizeof(sStatus), "real: layout reset (60 geometry fails)");
    }
    return NO;
}

BOOL FFBoneRealHead(uint64_t player, const float feet[3], float headOut[3],
                    uint64_t *nodeOut, int *fieldOut) {
    FFBoneRealHit h;
    if (!FFBoneRealSolve(player, feet, &h)) return NO;
    if (headOut) memcpy(headOut, h.head, sizeof(h.head));
    if (nodeOut) *nodeOut = h.headNode;
    if (fieldOut) *fieldOut = h.headField;
    return YES;
}

NSString *FFBoneRealStatus(void) {
    return [NSString stringWithUTF8String:sStatus];
}
