#import "FFBoneReal.h"
#import "FFMemory.h"
#import "FFManaged.h"
#import "FFOffsets.h"
#include <string.h>
#include <math.h>

// ============================================================
// FFBoneReal — implementation
// ============================================================

static char sStatus[192] = "real: not tried";

static BOOL ffbr_ptr(uint64_t p) {
    return (p > 0x100000000ULL && p < 0x800000000ULL);
}

static uint64_t ffbr_r64(uint64_t a) {
    uint64_t v = 0;
    if (![[FFMemory shared] read:a to:&v size:8]) return 0;
    return v;
}

// ---- role bands (metres above / lateral from the entity's feet) --------
// A composed point is only accepted as a bone when it lands in the
// body column. These bands are the oracle that keeps the avatar root
// (dy ≈ 0), props (dy > 2.6) and neighbouring bodies (lat > 1.25) out.
// The head floor is 0.28 m: the lowest real head in this build's device
// logs is a knocked-flat 0.32 m (FFBone.mm #201), while the "returns the
// avatar root for every bone" failure lands at dy 0.00–0.10.
#define FFBR_HEAD_DY_LO   0.28f
#define FFBR_HEAD_DY_HI   2.35f
#define FFBR_CHEST_DY_LO  0.20f
#define FFBR_CHEST_DY_HI  1.95f
#define FFBR_NECK_DY_LO   0.25f
#define FFBR_NECK_DY_HI   2.15f
#define FFBR_HIPS_DY_LO   0.15f
#define FFBR_HIPS_DY_HI   1.45f
#define FFBR_ROOT_DY_LO  -0.35f
#define FFBR_ROOT_DY_HI   0.55f
#define FFBR_LAT_MAX      1.25f
#define FFBR_ROOT_LAT_MAX 0.90f

enum { FFBR_ROLE_HEAD = 0, FFBR_ROLE_CHEST, FFBR_ROLE_NECK,
       FFBR_ROLE_HIPS, FFBR_ROLE_ROOT };

static BOOL ffbr_band(float dy, float lat, int role) {
    switch (role) {
        case FFBR_ROLE_HEAD:
            return (dy >= FFBR_HEAD_DY_LO && dy <= FFBR_HEAD_DY_HI &&
                    lat <= FFBR_LAT_MAX);
        case FFBR_ROLE_CHEST:
            return (dy >= FFBR_CHEST_DY_LO && dy <= FFBR_CHEST_DY_HI &&
                    lat <= FFBR_LAT_MAX);
        case FFBR_ROLE_NECK:
            return (dy >= FFBR_NECK_DY_LO && dy <= FFBR_NECK_DY_HI &&
                    lat <= FFBR_LAT_MAX);
        case FFBR_ROLE_HIPS:
            return (dy >= FFBR_HIPS_DY_LO && dy <= FFBR_HIPS_DY_HI &&
                    lat <= FFBR_LAT_MAX);
        case FFBR_ROLE_ROOT:
            return (dy >= FFBR_ROOT_DY_LO && dy <= FFBR_ROOT_DY_HI &&
                    lat <= FFBR_ROOT_LAT_MAX);
    }
    return NO;
}

// ---- the Fl0rk entry compose (identical math to posExtIdx / ----
// ffBone2Diag — the walk that resolves entity roots on this build).
// Entry layout (48 B): pos@0x00 (3f), quat@0x10 (4f), scale@0x20 (3f).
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

// ---- per-Transform compose layout cache --------------------------------
// Once a (managed Transform → mo) pair produced a validated bone, reuse
// it: one entry read + the parent walk instead of an 8-offset sweep.
typedef struct {
    uint64_t tr;            // managed Transform (key)
    uint64_t nat;
    int      mo;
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

static FFBRLayout *ffbr_layoutAdd(uint64_t tr, uint64_t nat, int mo,
                                  uint32_t index) {
    FFBRLayout *s = ffbr_layoutFor(tr);
    if (!s) {
        s = &sLayouts[sLayoutNext % FFBR_LAYOUT_N];
        sLayoutNext++;
    }
    s->tr = tr; s->nat = nat; s->mo = mo; s->index = index;
    s->at = CFAbsoluteTimeGetCurrent();
    return s;
}

// ---- the global matrix-offset latch ------------------------------------
// Same native class for every Transform ⇒ one mo serves all bones. The
// latch requires a BONE and an ANCHOR (root or chest) to validate at the
// same mo — a layout that only produces root-height points can never
// latch (that was the #165/#166 failure).
static int sMoLatched = 0;
static int sFailRun = 0;
static uint32_t sLastIndex = 0;
static int sLastField = 0;

static const int kMoCand[8] = { 0x28, 0x30, 0x38, 0x40, 0x48, 0x50, 0x58, 0x60 };

// Managed Transform of an ITransformNode (node+0x10) — or the raw
// Transform itself when the field holds one directly (e.g. the 0x780
// slot is `Transform`, not ITransformNode).
static uint64_t ffbr_nodeTr(uint64_t node) {
    if (!ffbr_ptr(node)) return 0;
    uint64_t tr = ffbr_r64(node + OFF_NODE_TRANSFORM);
    if (ffbr_ptr(tr)) return tr;
    // raw managed Transform passed in directly
    uint64_t nat = ffbr_r64(node + OFF_MANAGED_CACHED_PTR);
    if (ffbr_ptr(nat)) return node;
    return 0;
}

static uint64_t ffbr_trNat(uint64_t tr) {
    uint64_t nat = ffbr_r64(tr + OFF_MANAGED_CACHED_PTR);
    return ffbr_ptr(nat) ? nat : 0;
}

// Compose one managed Transform's world position with a SPECIFIC mo.
static BOOL ffbr_worldWithMo(uint64_t tr, int mo, float out[3],
                             uint32_t *indexOut) {
    uint64_t nat = ffbr_trNat(tr);
    if (!nat) return NO;
    return ffbr_composeAt(nat, mo, out, indexOut);
}

// Compose one managed Transform's world position: latched layout first,
// then the cached per-transform layout, then a bounded sweep.
static BOOL ffbr_world(uint64_t tr, int role, const float feet[3],
                       float out[3], int *moOut, uint32_t *indexOut) {
    if (!ffbr_ptr(tr)) return NO;
    FFMemory *mem = [FFMemory shared];

    // 0) in-process fast path (dylib build) — exact, animated.
    if (FFMgrGetTransformPos(tr, out)) {
        float dy = out[1] - feet[1];
        float dx = out[0] - feet[0], dz = out[2] - feet[2];
        float lat = sqrtf(dx * dx + dz * dz);
        if (ffbr_band(dy, lat, role)) {
            if (moOut) *moOut = -1;         // managed call, no native layout
            if (indexOut) *indexOut = 0;
            return YES;
        }
    }

    uint64_t nat = ffbr_trNat(tr);
    if (!nat) return NO;

    // 1) the per-transform cached layout (2 reads + compose).
    FFBRLayout *lc = ffbr_layoutFor(tr);
    if (lc && CFAbsoluteTimeGetCurrent() - lc->at < 120.0) {
        float v[3];
        uint32_t ix = 0;
        if (ffbr_composeAt(lc->nat, lc->mo, v, &ix)) {
            float dy = v[1] - feet[1];
            float dx = v[0] - feet[0], dz = v[2] - feet[2];
            if (ffbr_band(dy, sqrtf(dx * dx + dz * dz), role)) {
                lc->at = CFAbsoluteTimeGetCurrent();
                if (moOut) *moOut = lc->mo;
                if (indexOut) *indexOut = ix;
                memcpy(out, v, sizeof(v));
                return YES;
            }
        }
    }

    // 2) latched mo first, then the sweep (bounded: 8 offsets).
    int order[9];
    int n = 0;
    if (sMoLatched) order[n++] = sMoLatched;
    for (int i = 0; i < 8; i++)
        if (kMoCand[i] != sMoLatched) order[n++] = kMoCand[i];

    for (int i = 0; i < n; i++) {
        int mo = order[i];
        float v[3];
        uint32_t ix = 0;
        if (!ffbr_composeAt(nat, mo, v, &ix)) continue;
        float dy = v[1] - feet[1];
        float dx = v[0] - feet[0], dz = v[2] - feet[2];
        if (!ffbr_band(dy, sqrtf(dx * dx + dz * dz), role)) continue;
        ffbr_layoutAdd(tr, nat, mo, ix);
        if (moOut) *moOut = mo;
        if (indexOut) *indexOut = ix;
        memcpy(out, v, sizeof(v));
        return YES;
    }
    (void)mem;
    return NO;
}

// ---- the latch: one bone AND an anchor must agree at the same mo -------
static BOOL ffbr_latchMo(uint64_t headTr, uint64_t chestTr, uint64_t rootTr,
                         const float feet[3]) {
    for (int i = 0; i < 8; i++) {
        int mo = kMoCand[i];
        float hp[3];
        uint32_t hix = 0;
        if (!ffbr_worldWithMo(headTr, mo, hp, &hix)) continue;
        float hdy = hp[1] - feet[1];
        float hdx = hp[0] - feet[0], hdz = hp[2] - feet[2];
        if (!ffbr_band(hdy, sqrtf(hdx * hdx + hdz * hdz), FFBR_ROLE_HEAD))
            continue;
        // anchor: root (bone_Root ≈ feet) or chest (mid-body)
        int anchored = 0;
        if (ffbr_ptr(rootTr)) {
            float rp[3];
            if (ffbr_worldWithMo(rootTr, mo, rp, NULL)) {
                float rdy = rp[1] - feet[1];
                float rdx = rp[0] - feet[0], rdz = rp[2] - feet[2];
                if (ffbr_band(rdy, sqrtf(rdx * rdx + rdz * rdz),
                              FFBR_ROLE_ROOT))
                    anchored = 1;
            }
        }
        if (!anchored && ffbr_ptr(chestTr)) {
            float cp[3];
            if (ffbr_worldWithMo(chestTr, mo, cp, NULL)) {
                float cdy = cp[1] - feet[1];
                float cdx = cp[0] - feet[0], cdz = cp[2] - feet[2];
                if (ffbr_band(cdy, sqrtf(cdx * cdx + cdz * cdz),
                              FFBR_ROLE_CHEST))
                    anchored = 1;
            }
        }
        if (!anchored) continue;
        sMoLatched = mo;
        sFailRun = 0;
        snprintf(sStatus, sizeof(sStatus),
                 "real: mo=0x%X idx=%u latch=%s", mo, (unsigned)hix,
                 ffbr_ptr(rootTr) ? "root+head" : "chest+head");
        return YES;
    }
    return NO;
}

// ---- field table (BoneOffsets.md 2026-12-22, symbol-verified) ----------
typedef struct { uint64_t off; int role; } FFBRField;

static uint64_t ffbr_fieldNode(uint64_t player, uint64_t off, int role) {
    uint64_t node = ffbr_r64(player + off);
    if (!ffbr_ptr(node)) return 0;
    (void)role;
    return node;
}

BOOL FFBoneRealSolve(uint64_t player, const float feet[3],
                     FFBoneRealHit *out) {
    if (!out || !ffbr_ptr(player) || !feet) return NO;
    memset(out, 0, sizeof(*out));

    // ---- resolve the named nodes straight off Player -------------------
    uint64_t headA  = ffbr_fieldNode(player, OFF_PLAYER_HEADNODE_GETTER, FFBR_ROLE_HEAD);
    uint64_t headB  = ffbr_fieldNode(player, OFF_PLAYER_HEADNODE_GETHEADTF, FFBR_ROLE_HEAD);
    uint64_t chestN = ffbr_fieldNode(player, OFF_PLAYER_CHESTNODE_GETTER, FFBR_ROLE_CHEST);
    uint64_t neckN  = ffbr_fieldNode(player, OFF_PLAYER_NECKNODE_GETTER, FFBR_ROLE_NECK);
    uint64_t hipsN  = ffbr_fieldNode(player, OFF_PLAYER_HIPSNODE_GETTER, FFBR_ROLE_HIPS);
    uint64_t rootN  = ffbr_fieldNode(player, OFF_PLAYER_ROOTNODE_ROOTTF, FFBR_ROLE_ROOT);
    if (!ffbr_ptr(rootN))
        rootN = ffbr_fieldNode(player, OFF_PLAYER_ROOTNODE_BONEROOT, FFBR_ROLE_ROOT);

    uint64_t headTr = 0, chestTr = 0, neckTr = 0, hipsTr = 0, rootTr = 0;
    int headField = 0;
    if (ffbr_ptr(headA)) {
        headTr = ffbr_nodeTr(headA);
        if (ffbr_ptr(headTr)) { headField = OFF_PLAYER_HEADNODE_GETTER; }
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

    // ---- latch the native layout once (bone + anchor must agree) -------
    if (!sMoLatched) {
        static CFAbsoluteTime sLatchAt = 0;
        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        if (now - sLatchAt > 0.50) {       // bounded while unresolved
            sLatchAt = now;
            ffbr_latchMo(headTr, chestTr, rootTr, feet);
        }
        if (!sMoLatched) {
            // No layout yet: fall through anyway — ffbr_world sweeps and
            // will latch per-transform on the first validated hit.
        }
    }

    // ---- compose the bones --------------------------------------------
    int mo = 0; uint32_t ix = 0;
    float v[3];
    if (ffbr_world(headTr, FFBR_ROLE_HEAD, feet, v, &mo, &ix)) {
        out->head[0] = v[0]; out->head[1] = v[1]; out->head[2] = v[2];
        out->hasHead = 1;
        out->headNode = headA;
        out->headTr = headTr;
        out->headField = headField;
        out->mo = mo;
        out->index = ix;
        sLastIndex = ix;
        sLastField = headField;
        sFailRun = 0;
        snprintf(sStatus, sizeof(sStatus),
                 "real: head src=0x%X mo=%s idx=%u dy=%.2f",
                 (unsigned)headField,
                 mo < 0 ? "managed" : "latched", (unsigned)ix,
                 (double)(v[1] - feet[1]));
    } else {
        // A layout that produced nothing for the head is suspect —
        // drop it after a run of failures so the sweep can re-latch.
        if (++sFailRun > 60) {
            sMoLatched = 0;
            sFailRun = 0;
            memset(sLayouts, 0, sizeof(sLayouts));
            snprintf(sStatus, sizeof(sStatus), "real: layout reset (60 misses)");
        }
    }

    if (ffbr_ptr(chestTr) &&
        ffbr_world(chestTr, FFBR_ROLE_CHEST, feet, v, NULL, NULL)) {
        out->chest[0] = v[0]; out->chest[1] = v[1]; out->chest[2] = v[2];
        out->hasChest = 1;
        out->chestNode = chestN;
        out->chestTr = chestTr;
    }
    if (ffbr_ptr(neckTr) &&
        ffbr_world(neckTr, FFBR_ROLE_NECK, feet, v, NULL, NULL)) {
        out->neck[0] = v[0]; out->neck[1] = v[1]; out->neck[2] = v[2];
        out->hasNeck = 1;
    }
    if (ffbr_ptr(hipsTr) &&
        ffbr_world(hipsTr, FFBR_ROLE_HIPS, feet, v, NULL, NULL)) {
        out->hips[0] = v[0]; out->hips[1] = v[1]; out->hips[2] = v[2];
        out->hasHips = 1;
    }
    return out->hasHead;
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
