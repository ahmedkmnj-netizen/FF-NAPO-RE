#import "FFBoneSolver.h"
#import "FFManaged.h"
#import "FFMemory.h"
#import "FFGameReader.h"
#import "FFOffsets.h"
#import "FFBone.h"
#include <string.h>
#include <math.h>

// ============================================================
// FFBoneSolver — implementation
// ============================================================

typedef struct {
    uint64_t ent;
    uint64_t headNode, chestNode, neckNode;
    uint64_t headTr;
    CFAbsoluteTime at;
    CFAbsoluteTime scanAt;   // #243: last ffbs_scanBatch (≤1/s/entity)
    int      source;
    int      keys;
    char     headKey[40];
    uint8_t  ok;
} FFBoneCacheSlot;

static FFBoneCacheSlot sCache[64];
static char sStatus[192] = "bones: none yet";

static FFBoneCacheSlot *ffbs_slot(uint64_t ent, BOOL create) {
    FFBoneCacheSlot *freeSlot = NULL, *oldest = NULL;
    for (int i = 0; i < 64; i++) {
        if (sCache[i].ent == ent) return &sCache[i];
        if (!sCache[i].ent && !freeSlot) freeSlot = &sCache[i];
        if (!oldest || sCache[i].at < oldest->at) oldest = &sCache[i];
    }
    if (!create) return NULL;
    FFBoneCacheSlot *s = freeSlot ? freeSlot : oldest;
    memset(s, 0, sizeof(*s));
    s->ent = ent;
    return s;
}

// ---- small, bounds-checked readers -----------------------------------
static uint64_t ffbs_r64(uint64_t a) {
    uint64_t v = 0;
    if (![[FFMemory shared] read:a to:&v size:8]) return 0;
    return v;
}
static int32_t ffbs_r32(uint64_t a) {
    int32_t v = 0;
    if (![[FFMemory shared] read:a to:&v size:4]) return -1;
    return v;
}
static BOOL ffbs_ptr(uint64_t p) {
    return (p > 0x100000000ULL && p < 0x800000000ULL);
}

// UTF-16 IL2CPP string → ASCII (bone names are ASCII). Never allocates.
static int ffbs_str(uint64_t strObj, char *out, int outSz) {
    if (!out || outSz < 2) return 0;
    out[0] = 0;
    if (!ffbs_ptr(strObj)) return 0;
    int32_t len = ffbs_r32(strObj + OFF_STRING_LENGTH);
    if (len <= 0 || len > 96) return 0;
    uint16_t buf[97];
    if (![[FFMemory shared] read:strObj + OFF_STRING_CHARS to:buf
                            size:(size_t)len * 2]) return 0;
    int n = 0;
    for (int i = 0; i < len && n < outSz - 1; i++) {
        uint16_t c = buf[i];
        if (c == 0) break;
        out[n++] = (c < 0x80) ? (char)c : '?';
    }
    out[n] = 0;
    return n;
}

static BOOL ffbs_posOK(const float p[3], const float feet[3], float *dyOut) {
    if (!isfinite(p[0]) || !isfinite(p[1]) || !isfinite(p[2])) return NO;
    if (fabsf(p[0]) > 5000.f || fabsf(p[2]) > 5000.f) return NO;
    if (p[0] == 0.f && p[1] == 0.f && p[2] == 0.f) return NO;
    float dy = p[1] - feet[1];
    if (dy < -1.20f || dy > 3.00f) return NO;         // body column only
    float dx = p[0] - feet[0], dz = p[2] - feet[2];
    if (sqrtf(dx * dx + dz * dz) > 1.80f) return NO;  // never a prop/weapon
    if (dyOut) *dyOut = dy;
    return YES;
}

BOOL FFBoneTransformPos(uint64_t transformObj, float out[3]) {
    if (FFMgrScriptTransformPos(transformObj, out)) return YES;   // #234 script RVA
    if (FFMgrGetTransformPos(transformObj, out)) return YES;
    return FFMgrGetTransformPosNative(transformObj, out);
}

static uint64_t sCurRootTr = 0;   // entity Transform* for the current solve
BOOL FFBoneComposeWorld(uint64_t boneTr, uint64_t rootTr,
                        const float rootWorld[3], float out[3]);

static uint64_t sCurEnt = 0;

// ============================================================
// 2026-12-19 (#175 → #178) — BONE POSITION AUTO-RESOLVER
// ============================================================
// What the device logs settled:
//
//   12:02  bones: nodeDict via Player+0x16B8 count=18
//          keys=[…,bone_Neck,bone_Head] head=0x142E18DB0        ← IDENTITY OK
//   12:02  chase#1: tr=0x13F399940 nat=0x0
//   12:15  boneMapDiag … h2=0x143002420 g718=0x143002480
//                          g3=[-999,-999,-999] r58=(0,0,0)      ← POSITION DEAD
//
// and, after #175 shipped:
//
//   12:15  bones[1] node-only bone_Head + src: scanning        (5 minutes!)
//
// i.e. the sweep of `node+off` and `node+0x10+off` over 0x10…0x180 found
// nothing that sits in the head band of any entity. The conclusion is that
// the world position is NOT a float3 hanging off the managed node or its
// Transform wrapper — in this build those are pure IL2CPP wrappers and the
// real data lives on the NATIVE object they point at.
//
// So the sweep is now three levels deep and describes each candidate by a
// portable flat INDEX (the same index means the same layout on every
// entity, which is what makes the two-entity confirmation possible):
//
//   A  node                      + off    (0x00…0x17C)
//   B  [node+0x10]               + off    (0x00…0x17C)   managed Transform
//   C  [ [node+0x10] + 0x00…0x80 ] + off  (0x00…0x100)   native Transform
//
// C is the level the 12:15 log says we were missing: `m_CachedPtr` read 0
// through the fixed +0x10 slot, but the pointer may simply live at another
// slot of the managed object — so C tries them all.
//
// Oracle (unchanged and strict): a HEAD bone must sit 1.28–2.15 m above
// THAT entity's own feet, ≤0.95 m to the side, and the same index must do
// it on TWO different entities before it is latched.
// ============================================================

#define FFBS_OFF_N      96                                   // 0x00…0x17C
#define FFBS_NAT_OFF_N  65                                   // 0x00…0x100
#define FFBS_NAT_PTR_N  17                                   // +0x00…0x80
#define FFBS_MAX_CAND   12
#define FFBS_SWEEP_LEN  (FFBS_OFF_N * 2 + FFBS_NAT_PTR_N * FFBS_NAT_OFF_N)

typedef struct { int idx; uint64_t ent; } FFBoneCand;

typedef struct {
    int      latched;                  // 1 = idx below is in use
    int      idx;                      // latched flat index
    int      cursor;                   // sweep position
    int      exhausted;
    FFBoneCand cand[FFBS_MAX_CAND];
    int      nCand;
} FFBoneSrcT;

static FFBoneSrcT sSrc;                // zero-initialised: latched = 0
static char sSrcStatus[128] = "src: scanning";
static int  sProbed = 0;
static int  sProbedTrs = 0;

// flat index → (object, offset). `t1` is the managed Transform, passed in so
// the batch pays for it once.
static BOOL ffbs_sweepAt(uint64_t node, uint64_t t1, int idx,
                         uint64_t *baseOut, int *offOut) {
    if (!baseOut || !offOut || idx < 0 || idx >= FFBS_SWEEP_LEN) return NO;
    if (idx < FFBS_OFF_N) {                       // A — the node
        *baseOut = node; *offOut = idx * 4; return YES;
    }
    idx -= FFBS_OFF_N;
    if (idx < FFBS_OFF_N) {                       // B — managed Transform
        if (!ffbs_ptr(t1)) return NO;
        *baseOut = t1; *offOut = idx * 4; return YES;
    }
    idx -= FFBS_OFF_N;
    if (!ffbs_ptr(t1)) return NO;
    int po = idx / FFBS_NAT_OFF_N, of = idx % FFBS_NAT_OFF_N;   // C — native
    uint64_t nat = ffbs_r64(t1 + (uint64_t)(po * 8));
    if (!ffbs_ptr(nat)) return NO;
    *baseOut = nat; *offOut = of * 4;
    return YES;
}

static void ffbs_sweepName(int idx, char out[32]) {
    if (idx < 0) { snprintf(out, 32, "none"); return; }
    if (idx < FFBS_OFF_N) { snprintf(out, 32, "A+0x%X", idx * 4); return; }
    if (idx < FFBS_OFF_N * 2) { snprintf(out, 32, "B+0x%X", (idx - FFBS_OFF_N) * 4); return; }
    int k = idx - FFBS_OFF_N * 2;
    snprintf(out, 32, "C[%d]+0x%X", (k / FFBS_NAT_OFF_N) * 8, (k % FFBS_NAT_OFF_N) * 4);
}

static BOOL ffbs_triplet(uint64_t base, int off, float out[3]) {
    if (!ffbs_ptr(base) || off < 0) return NO;
    float v[3] = { 0, 0, 0 };
    if (![[FFMemory shared] read:base + (uint64_t)off to:v size:12]) return NO;
    if (!isfinite(v[0]) || !isfinite(v[1]) || !isfinite(v[2])) return NO;
    out[0] = v[0]; out[1] = v[1]; out[2] = v[2];
    return YES;
}

// #182 — a COMPOSED position carries the anchor error of the chain sum
// (the armature root is not exactly the entity pivot), so it gets a slightly
// wider band than a directly-read field. Still narrow enough that hips
// (≈0.9 m) and shoulders (≈1.4 m at the root) cannot both pass, and the
// 2-entity confirmation still applies.
static BOOL ffbs_headBandWide(const float v[3], const float feet[3]) {
    float dy = v[1] - feet[1];
    if (dy < 1.10f || dy > 2.25f) return NO;
    float dx = v[0] - feet[0], dz = v[2] - feet[2];
    if (sqrtf(dx * dx + dz * dz) > 1.20f) return NO;
    if (fabsf(v[0]) > 600.f || fabsf(v[2]) > 600.f) return NO;
    return YES;
}

// The oracle: a head bone lives in this band above the entity's feet.
static BOOL ffbs_headBand(const float v[3], const float feet[3]) {
    float dy = v[1] - feet[1];
    if (dy < 1.28f || dy > 2.15f) return NO;
    float dx = v[0] - feet[0], dz = v[2] - feet[2];
    if (sqrtf(dx * dx + dz * dz) > 0.95f) return NO;
    if (fabsf(v[0]) > 600.f || fabsf(v[2]) > 600.f) return NO;
    if (v[1] < -100.f || v[1] > 600.f) return NO;
    return YES;
}

static BOOL ffbs_srcPos(uint64_t node, const float feet[3], float out[3]) {
    if (!sSrc.latched) return NO;
    uint64_t t1 = ffbs_r64(node + OFF_NODE_TRANSFORM);
    uint64_t base = 0;
    int off = 0;
    if (!ffbs_sweepAt(node, t1, sSrc.idx, &base, &off)) return NO;
    float v[3] = { 0, 0, 0 };
    if (!ffbs_triplet(base, off, v)) return NO;
    if (!ffbs_headBand(v, feet)) return NO;
    out[0] = v[0]; out[1] = v[1]; out[2] = v[2];
    return YES;
}

static BOOL ffbs_q_unit(const float q[4]);   // defined with the quat helpers below

// One-shot layout dump — visible in the app log (FFDiagLog). Logs the raw
// words of the node / its Transform / the first native pointer, then every
// triplet in a LOOSE body band, which is what pins the layout by hand when
// the automatic sweep cannot.
static void ffbs_probe(uint64_t node, const float feet[3], BOOL force) {
    if (sProbed && !force) return;
    sProbed = 1;
    uint64_t t1 = ffbs_r64(node + OFF_NODE_TRANSFORM);
    // 12:22 log: [node+0x10] is the managed Transform and ITS +0x10 is the
    // real native Transform — the first probe read +0x00 (the klass) by
    // mistake, which is why it printed NAT0=klass and reported nothing.
    uint64_t nat = ffbs_ptr(t1) ? ffbs_r64(t1 + OFF_MANAGED_CACHED_PTR) : 0;
    FFDiagLog(@"boneProbe: N=0x%llX T1=0x%llX NAT0=0x%llX feet=(%.1f,%.1f,%.1f) "
              @"nodeWords=%llX,%llX,%llX,%llX t1Words=%llX,%llX,%llX,%llX",
              (unsigned long long)node, (unsigned long long)t1,
              (unsigned long long)nat, feet[0], feet[1], feet[2],
              (unsigned long long)ffbs_r64(node), (unsigned long long)ffbs_r64(node + 8),
              (unsigned long long)ffbs_r64(node + 0x10), (unsigned long long)ffbs_r64(node + 0x18),
              (unsigned long long)(ffbs_ptr(t1) ? ffbs_r64(t1) : 0),
              (unsigned long long)(ffbs_ptr(t1) ? ffbs_r64(t1 + 8) : 0),
              (unsigned long long)(ffbs_ptr(t1) ? ffbs_r64(t1 + 0x10) : 0),
              (unsigned long long)(ffbs_ptr(t1) ? ffbs_r64(t1 + 0x18) : 0));

    uint64_t bases[3] = { node, t1, nat };
    const char *tags[3] = { "A", "B", "C" };
    for (int b = 0; b < 3; b++) {
        if (!ffbs_ptr(bases[b])) continue;
        char buf[900];
        int n = snprintf(buf, sizeof(buf), "boneProbe.%s 0x%llX:", tags[b],
                         (unsigned long long)bases[b]);
        int shown = 0;
        for (int off = 0; off <= 0x100 && n < (int)sizeof(buf) - 90; off += 4) {
            float v[3] = { 0, 0, 0 };
            if (!ffbs_triplet(bases[b], off, v)) continue;
            float dy = v[1] - feet[1];
            float dx = v[0] - feet[0], dz = v[2] - feet[2];
            BOOL near = (dy > -0.6f && dy < 3.4f && fabsf(dx) < 8.f && fabsf(dz) < 8.f);
            float mag = sqrtf(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]);
            BOOL small = (mag > 0.02f && mag < 1.20f);      // looks like a LOCAL pos
            if (!near && !small) continue;
            n += snprintf(buf + n, sizeof(buf) - n, " %s+%X=(%.2f,%.2f,%.2f)",
                          near ? "w" : "l", off, v[0], v[1], v[2]);
            if (++shown >= 14) break;
        }
        if (shown == 0) snprintf(buf + n, sizeof(buf) - n, " (no plausible triplet)");
        FFDiagLog(@"%s", buf);
    }

    // Parent-pointer census: which slot of the native Transform walks a
    // short (2…12 link) chain that ends somewhere sane. This is what pins
    // the parent offset when the automatic compose sweep cannot.
    if (ffbs_ptr(nat)) {
        char buf[700];
        int n = snprintf(buf, sizeof(buf), "boneProbe.chain 0x%llX:",
                         (unsigned long long)nat);
        for (unsigned pi = 0; pi < 16 && n < (int)sizeof(buf) - 40; pi++) {
            int off = pi * 8;
            uint64_t cur = nat, par = ffbs_r64(nat + (uint64_t)off);
            if (!ffbs_ptr(par) || par == cur) continue;
            int len = 1;
            for (int k = 0; k < 20 && ffbs_ptr(par) && par != cur; k++) {
                cur = par;
                par = ffbs_r64(cur + (uint64_t)off);
                len++;
            }
            n += snprintf(buf + n, sizeof(buf) - n, " +%X:len=%d", off, len);
        }
        FFDiagLog(@"%s", buf);

        // Rotation census: unit quaternions on the native Transform. One of
        // these is m_LocalRotation; the compose sweep picks the one that
        // reproduces the head height.
        char qb[600];
        int qn = snprintf(qb, sizeof(qb), "boneProbe.quat 0x%llX:",
                          (unsigned long long)nat);
        for (int off = 0x10; off <= 0x100 && qn < (int)sizeof(qb) - 40; off += 4) {
            float q[4] = { 0, 0, 0, 0 };
            if (![[FFMemory shared] read:nat + (uint64_t)off to:q size:16]) continue;
            if (!ffbs_q_unit(q)) continue;
            qn += snprintf(qb + qn, sizeof(qb) - qn, " +%X=(%.2f,%.2f,%.2f,%.2f)",
                           off, q[0], q[1], q[2], q[3]);
        }
        FFDiagLog(@"%s", qb);
    }
}

static void ffbs_scanBatch(uint64_t node, uint64_t ent, const float feet[3], int budget) {
    if (sSrc.latched || !budget || !ent) return;
    uint64_t t1 = ffbs_r64(node + OFF_NODE_TRANSFORM);

    // (1) re-verify earlier candidates against THIS entity first — the sweep
    //     cursor only moves forward and would never revisit an offset, so
    //     the second sighting has to be checked explicitly.
    for (int i = 0; i < sSrc.nCand; i++) {
        FFBoneCand *c = &sSrc.cand[i];
        if (c->ent == ent) continue;
        uint64_t base = 0;
        int off = 0;
        if (!ffbs_sweepAt(node, t1, c->idx, &base, &off)) continue;
        float v[3] = { 0, 0, 0 };
        if (ffbs_triplet(base, off, v) && ffbs_headBand(v, feet)) {
            sSrc.latched = 1;
            sSrc.idx = c->idx;
            char nm[32];
            ffbs_sweepName(c->idx, nm);
            snprintf(sSrcStatus, sizeof(sSrcStatus),
                     "src: LATCHED %s (2 entities)", nm);
            FFDiagLog(@"bones: POSITION LAYOUT LATCHED %s — head is now a real "
                      @"animated bone (%.2f m above feet)", nm, v[1] - feet[1]);
            return;
        }
    }

    // (2) sweep
    int tries = 0;
    while (tries < budget && sSrc.cursor < FFBS_SWEEP_LEN) {
        int idx = sSrc.cursor++;
        uint64_t basen = 0;
        int offn = 0;
        if (!ffbs_sweepAt(node, t1, idx, &basen, &offn)) continue;
        float v[3] = { 0, 0, 0 };
        if (!ffbs_triplet(basen, offn, v)) continue;
        tries++;
        if (!ffbs_headBand(v, feet)) continue;
        BOOL dup = NO;
        for (int i = 0; i < sSrc.nCand; i++)
            if (sSrc.cand[i].idx == idx && sSrc.cand[i].ent == ent) dup = YES;
        if (!dup && sSrc.nCand < FFBS_MAX_CAND) {
            sSrc.cand[sSrc.nCand].idx = idx;
            sSrc.cand[sSrc.nCand].ent = ent;
            sSrc.nCand++;
        }
    }
    if (sSrc.cursor >= FFBS_SWEEP_LEN && !sSrc.exhausted) {
        sSrc.exhausted = 1;
        snprintf(sSrcStatus, sizeof(sSrcStatus),
                 "src: sweep done, %d candidates", sSrc.nCand);
        FFDiagLog(@"bones: layout sweep finished (%d reads deep, %d candidates) "
                  @"— head stays on the %.2f m fallback until a candidate is "
                  @"confirmed on a second entity",
                  FFBS_SWEEP_LEN, sSrc.nCand, (double)HH_STANDING);
        ffbs_probe(node, feet, NO);
    }
}

// ---- #180 state (functions live next to the quaternion helpers below) --
typedef struct { int idx; uint64_t ent; } FFTrsCand;
typedef struct {
    int   latched;
    int   matMode;    // #227 — 1 = latched via world matrix (ffbs_trsPos
                      // reads the matrix translation instead of composing)
    int   posOff, rotOff, parOff;
    int   cursor;
    int   exhausted;
    FFTrsCand cand[8];
    int   nCand;
} FFTrsSrcT;
static FFTrsSrcT sTrs;

// ---- #180 (implemented next to the quaternion helpers below) ----------
// Compose a bone's WORLD position from the native Transform hierarchy,
// with the (position, rotation, parent) offsets resolved from behaviour.
static BOOL ffbs_composeTRS(uint64_t boneNat, int posOff, int rotOff,
                            int parOff, const float feet[3], float out[3]);
static BOOL ffbs_trsPos(uint64_t node, const float feet[3], float out[3]);
static void ffbs_composeSweep(uint64_t node, uint64_t ent,
                              const float feet[3], int budget);

// A node in the game's bone cache is either
//   ADMNGLOGIDL (managed object, Transform @ +0x10)  — the dump layout
// or a raw managed Transform. Both are tried; the position has to pass
// the envelope either way, so a wrong guess is dropped, not used.
static BOOL ffbs_nodePos(uint64_t node, const float feet[3], float out[3]) {
    if (!ffbs_ptr(node)) return NO;
    float p[3] = { 0, 0, 0 };

    // 0) the layout the resolver latched (1 read, no guessing)
    if (ffbs_srcPos(node, feet, out)) return YES;
    // 0b) composed from the native parent chain with the latched TRS offsets
    if (ffbs_trsPos(node, feet, out)) return YES;

    uint64_t tr = ffbs_r64(node + OFF_NODE_TRANSFORM);
    if (ffbs_ptr(tr) && FFBoneTransformPos(tr, p) && ffbs_posOK(p, feet, NULL)) {
        memcpy(out, p, sizeof(p));
        return YES;
    }
    if (FFBoneTransformPos(node, p) && ffbs_posOK(p, feet, NULL)) {
        memcpy(out, p, sizeof(p));
        return YES;
    }
    // ---- external-process path: compose from the native hierarchy -----
    if (sCurRootTr) {
        if (ffbs_ptr(tr) && FFBoneComposeWorld(tr, sCurRootTr, feet, p) &&
            ffbs_posOK(p, feet, NULL)) {
            memcpy(out, p, sizeof(p));
            return YES;
        }
        if (FFBoneComposeWorld(node, sCurRootTr, feet, p) &&
            ffbs_posOK(p, feet, NULL)) {
            memcpy(out, p, sizeof(p));
            return YES;
        }
    }

    // ---- 4) resolve the layout from behaviour (see the #175/#178 block) --
    ffbs_scanBatch(node, sCurEnt, feet, 24);
    // ---- 5) or compose it from the native hierarchy (#180) --------------
    ffbs_composeSweep(node, sCurEnt, feet, 6);
    return NO;
}

// Walk Dictionary<string, TValue> (Entry stride 0x18: hash@0x00,
// next@0x04, key@0x08, value@0x10). Returns the number of live entries
// visited; fills head/chest/neck by NAME.
static int ffbs_scanStringDict(uint64_t dict, const float feet[3],
                               FFBoneHit *hit, char *namesOut, int namesSz) {
    if (!ffbs_ptr(dict)) return 0;
    uint64_t entries = ffbs_r64(dict + OFF_DICT_ENTRIES);
    int32_t count = ffbs_r32(dict + OFF_DICT_COUNT);
    if (!ffbs_ptr(entries) || count <= 0 || count > 512) return 0;
    int seen = 0;
    for (int32_t i = 0; i < count; i++) {
        uint64_t e = entries + OFF_ARRAY_DATA + (uint64_t)i * OFF_DICT_ENTRY_STRIDE;
        int32_t hash = ffbs_r32(e);
        if (hash < 0) continue;                       // free entry
        uint64_t keyObj = ffbs_r64(e + OFF_DICT_ENTRY_KEY);
        uint64_t valObj = ffbs_r64(e + OFF_DICT_ENTRY_VALUE);
        char key[48];
        if (!ffbs_str(keyObj, key, sizeof(key)) || !ffbs_ptr(valObj)) continue;
        seen++;
        if (namesOut && namesSz > 8) {
            // keep a short sample of the rig's vocabulary for the log
            size_t used = strlen(namesOut);
            if (used < (size_t)namesSz - 24) {
                snprintf(namesOut + used, (size_t)namesSz - used, "%s%s",
                         used ? "," : "", key);
            }
        }
        float p[3] = { 0, 0, 0 };
        if (!hit->hasHead && FFBoneNameIsHead(key) &&
            ffbs_nodePos(valObj, feet, p)) {
            memcpy(hit->head, p, sizeof(p));
            hit->headNode = valObj;
            hit->hasHead = 1;
            snprintf(hit->headKey, sizeof(hit->headKey), "%s", key);
            continue;
        }
        if (!hit->hasNeck && FFBoneNameIsNeck(key) &&
            ffbs_nodePos(valObj, feet, p)) {
            memcpy(hit->neck, p, sizeof(p));
            hit->neckNode = valObj;
            hit->hasNeck = 1;
            continue;
        }
        int cs = FFBoneChestScore(key);
        if (cs > 0 && cs > hit->chestScore && ffbs_nodePos(valObj, feet, p)) {
            memcpy(hit->chest, p, sizeof(p));
            hit->chestNode = valObj;
            hit->hasChest = 1;
            hit->chestScore = cs;
            continue;
        }
    }
    return seen;
}

// #175 — NODE-ONLY walk. Same dictionary, same name matchers, but it does
// NOT require a world position: in this build a bone node carries no cached
// position, so requiring one made the whole chain return NO and the layout
// resolver below never got a node to work on. Node identity and node
// position are separate problems — solve identity here, position there.
static int ffbs_scanStringDictNodes(uint64_t dict, FFBoneHit *hit) {
    if (!ffbs_ptr(dict)) return 0;
    uint64_t entries = ffbs_r64(dict + OFF_DICT_ENTRIES);
    int32_t count = ffbs_r32(dict + OFF_DICT_COUNT);
    if (!ffbs_ptr(entries) || count <= 0 || count > 512) return 0;
    int seen = 0;
    for (int32_t i = 0; i < count; i++) {
        uint64_t e = entries + OFF_ARRAY_DATA + (uint64_t)i * OFF_DICT_ENTRY_STRIDE;
        if (ffbs_r32(e) < 0) continue;
        uint64_t keyObj = ffbs_r64(e + OFF_DICT_ENTRY_KEY);
        uint64_t valObj = ffbs_r64(e + OFF_DICT_ENTRY_VALUE);
        char key[48];
        if (!ffbs_str(keyObj, key, sizeof(key)) || !ffbs_ptr(valObj)) continue;
        seen++;
        if (!hit->headKey[0] && FFBoneNameIsHead(key)) {
            hit->headNode = valObj;
            snprintf(hit->headKey, sizeof(hit->headKey), "%s", key);
        } else if (!hit->neckNode && FFBoneNameIsNeck(key)) {
            hit->neckNode = valObj;
        } else if (FFBoneChestScore(key) > hit->chestScore) {
            hit->chestNode = valObj;
            hit->chestScore = FFBoneChestScore(key);
        }
    }
    return seen;
}

// UMA rig: Dictionary<int, BoneData> — the only place the skeleton
// still exposes names (BoneData.umaTransform@0x18 → UMATransform.name@0x38).
static int ffbs_scanUmaDict(uint64_t dict, const float feet[3], FFBoneHit *hit) {
    if (!ffbs_ptr(dict)) return 0;
    uint64_t entries = ffbs_r64(dict + OFF_DICT_ENTRIES);
    int32_t count = ffbs_r32(dict + OFF_DICT_COUNT);
    if (!ffbs_ptr(entries) || count <= 0 || count > 512) return 0;
    int seen = 0;
    for (int32_t i = 0; i < count; i++) {
        uint64_t e = entries + OFF_ARRAY_DATA + (uint64_t)i * OFF_DICT_ENTRY_STRIDE;
        if (ffbs_r32(e) < 0) continue;
        uint64_t boneData = ffbs_r64(e + OFF_DICT_ENTRY_VALUE);
        if (!ffbs_ptr(boneData)) continue;
        uint64_t umaTr = ffbs_r64(boneData + OFF_BONEDATA_UMATRANSFORM);
        if (!ffbs_ptr(umaTr)) continue;
        uint64_t nameObj = ffbs_r64(umaTr + OFF_UMATRANSFORM_NAME);
        char key[48];
        if (!ffbs_str(nameObj, key, sizeof(key))) continue;
        seen++;
        uint64_t tr = ffbs_r64(boneData + OFF_BONEDATA_TRANSFORM);
        if (!ffbs_ptr(tr)) continue;
        float p[3] = { 0, 0, 0 };
        if (!FFBoneTransformPos(tr, p) || !ffbs_posOK(p, feet, NULL)) continue;
        if (!hit->hasHead && FFBoneNameIsHead(key)) {
            memcpy(hit->head, p, sizeof(p));
            hit->headNode = tr;                 // here the node IS the Transform
            hit->hasHead = 1;
            snprintf(hit->headKey, sizeof(hit->headKey), "%s", key);
        } else if (!hit->hasNeck && FFBoneNameIsNeck(key)) {
            memcpy(hit->neck, p, sizeof(p));
            hit->neckNode = tr;
            hit->hasNeck = 1;
        } else if (FFBoneChestScore(key) > hit->chestScore) {
            memcpy(hit->chest, p, sizeof(p));
            hit->chestNode = tr;
            hit->hasChest = 1;
            hit->chestScore = FFBoneChestScore(key);
        }
        if (hit->hasHead && hit->hasChest) break;
    }
    return seen;
}

static BOOL ffbs_resolve(uint64_t ent, const float feet[3], FFBoneHit *out,
                         int *srcOut, int *keysOut, char *headKeyOut) {
    FFMgrInit();

    // ---- 1) Player.JOACEPLLDFP @ +0x16B8 → dict @ +0x10 ---------------
    {
        uint64_t helper = ffbs_r64(ent + OFF_PLAYER_BONE_HELPER);
        if (ffbs_ptr(helper)) {
            uint64_t dict = ffbs_r64(helper + OFF_BONE_HELPER_DICT);
            if (ffbs_ptr(dict)) {
                char sample[256] = { 0 };
                int n = ffbs_scanStringDict(dict, feet, out, sample, sizeof(sample));
                if (n > 0) {
                    if (out->hasHead) {
                        *srcOut = 1; *keysOut = n;
                        if (headKeyOut) snprintf(headKeyOut, 40, "%s", out->headKey);
                        snprintf(sStatus, sizeof(sStatus),
                                 "bones[1] player+0x16B8 dict=%d keys head=%s",
                                 n, out->headKey[0] ? out->headKey : "-");
                        return YES;
                    }
                    // dictionary readable but no head key: fall through
                    // (source 2 may still have it) but remember the count
                    *keysOut = n;
                }
            }
        }
    }

    // ---- 2) Entity+0x48 m_cachedTransformNodeDic ----------------------
    {
        uint64_t dict = ffbs_r64(ent + OFF_ENTITY_BONE_DICT);
        if (ffbs_ptr(dict)) {
            int n = ffbs_scanStringDict(dict, feet, out, NULL, 0);
            if (n > 0 && out->hasHead) {
                *srcOut = 2; *keysOut = n;
                if (headKeyOut) snprintf(headKeyOut, 40, "%s", out->headKey);
                snprintf(sStatus, sizeof(sStatus),
                         "bones[2] Entity+0x48 dict=%d keys head=%s", n, out->headKey);
                return YES;
            }
        }
    }

    // ---- 3) UMA skeleton ---------------------------------------------
    {
        uint64_t uma = ffbs_r64(ent + OFF_PLAYER_UMADATA);       // UMAData @ 0xB8
        uint64_t skel = uma ? ffbs_r64(uma + OFF_UMADATA_SKELETON) : 0;
        uint64_t dict = skel ? ffbs_r64(skel + OFF_UMASKELETON_LOOKUP) : 0;
        if (ffbs_ptr(dict)) {
            FFBoneHit tmp;
            memset(&tmp, 0, sizeof(tmp));
            int n = ffbs_scanUmaDict(dict, feet, &tmp);
            if (n > 0 && tmp.hasHead) {
                if (!out->hasHead)  { memcpy(out->head, tmp.head, sizeof(tmp.head));
                                      out->headNode = tmp.headNode; out->hasHead = 1;
                                      snprintf(out->headKey, sizeof(out->headKey), "%s", tmp.headKey); }
                if (!out->hasChest && tmp.hasChest) { memcpy(out->chest, tmp.chest, sizeof(tmp.chest));
                                      out->chestNode = tmp.chestNode; out->hasChest = 1; }
                if (!out->hasNeck && tmp.hasNeck)  { memcpy(out->neck, tmp.neck, sizeof(tmp.neck));
                                      out->neckNode = tmp.neckNode; out->hasNeck = 1; }
                *srcOut = 3; *keysOut = n;
                if (headKeyOut) snprintf(headKeyOut, 40, "%s", out->headKey);
                snprintf(sStatus, sizeof(sStatus),
                         "bones[3] UMA dict=%d keys head=%s", n, out->headKey);
                return YES;
            }
        }
    }
    return NO;
}

BOOL FFBoneSolve(uint64_t ent, const float feet[3], FFBoneHit *out) {
    if (!out) return NO;
    if (!ent || !feet) return NO;
    memset(out, 0, sizeof(*out));

    sCurEnt = ent;
    sCurRootTr = ffbs_r64(ent + OFF_ENTITY_TRANSFORM);   // Entity.m_CachedTransform @0x58
    if (!ffbs_ptr(sCurRootTr)) sCurRootTr = 0;

    FFBoneCacheSlot *s = ffbs_slot(ent, YES);
    if (!s) return NO;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();

    // Fast path: nodes already known → one get_position per bone, no
    // dictionary walk. This is what makes per-tick head tracking cheap
    // (3 managed calls instead of ~80 memory reads).
    if (s->ok && s->headNode && s->source != 3 && (now - s->at) < 6.0) {
        float p[3] = { 0, 0, 0 };
        if (ffbs_nodePos(s->headNode, feet, p)) {
            memcpy(out->head, p, sizeof(p));
            out->headNode = s->headNode;
            out->hasHead = 1;
            out->source = s->source;
            out->keys = s->keys;
            snprintf(out->headKey, sizeof(out->headKey), "%s", s->headKey);
            if (sSrc.latched) {
                char nm[32];
                ffbs_sweepName(sSrc.idx, nm);
                snprintf(sStatus, sizeof(sStatus), "bones[%d] %s via %s",
                         s->source, s->headKey, nm);
            } else if (sTrs.latched) {
                snprintf(sStatus, sizeof(sStatus),
                         "bones[%d] %s composed pos=0x%X rot=0x%X par=0x%X",
                         s->source, s->headKey, sTrs.posOff, sTrs.rotOff,
                         sTrs.parOff);
            }
            if (s->chestNode && ffbs_nodePos(s->chestNode, feet, p)) {
                memcpy(out->chest, p, sizeof(p));
                out->chestNode = s->chestNode; out->hasChest = 1;
            }
            if (s->neckNode && ffbs_nodePos(s->neckNode, feet, p)) {
                memcpy(out->neck, p, sizeof(p));
                out->neckNode = s->neckNode; out->hasNeck = 1;
            }
            s->at = now;
            return YES;
        }
        // #175: the NODES are still there (the dictionary entry is live) but
        // no position could be produced — that is the layout resolver's job,
        // not a reason to throw the node away and re-walk the dictionary.
        if (ffbs_ptr(s->headNode)) {
            // #243 — the layout scan is a LEARNING probe (≤24 sweep
            // probes ≈ hundreds of reads); it ran on EVERY failed
            // fast-path tick for remotes, a top read sink. ≤1/s.
            if (now - s->scanAt >= 1.0) {
                s->scanAt = now;
                ffbs_scanBatch(s->headNode, ent, feet, 24);
            }
            return NO;
        }
        // node died with the avatar → full re-resolve below
        s->ok = 0; s->headNode = s->chestNode = s->neckNode = 0;
    }

    // Re-resolve at most every 400 ms per entity (name walk is expensive).
    static CFAbsoluteTime sLastResolve = 0;
    if (now - sLastResolve < 0.05) return NO;
    sLastResolve = now;

    FFBoneHit hit;
    memset(&hit, 0, sizeof(hit));
    int src = 0, keys = 0;
    char hk[40] = { 0 };
    if (!ffbs_resolve(ent, feet, &hit, &src, &keys, hk)) {
        // #175: positions unresolved, but the bone NODES may be perfectly
        // fine. Cache them anyway and let ffbs_scanBatch work out where the
        // floats live (2-entity confirmation inside the head-height band).
        uint64_t helper = ffbs_r64(ent + OFF_PLAYER_BONE_HELPER);
        uint64_t dict = ffbs_ptr(helper) ? ffbs_r64(helper + OFF_BONE_HELPER_DICT) : 0;
        if (!ffbs_ptr(dict)) dict = ffbs_r64(ent + OFF_ENTITY_BONE_DICT);
        FFBoneHit nh;
        memset(&nh, 0, sizeof(nh));
        if (ffbs_scanStringDictNodes(dict, &nh) > 0 && nh.headNode) {
            s->ok = 1;
            s->source = 1;
            s->keys = 0;
            s->headNode = nh.headNode;
            s->chestNode = nh.chestNode;
            s->neckNode = nh.neckNode;
            s->at = now;
            snprintf(s->headKey, sizeof(s->headKey), "%s", nh.headKey);
            if (now - s->scanAt >= 1.0) {   // #243
                s->scanAt = now;
                ffbs_scanBatch(nh.headNode, ent, feet, 24);
            }
            snprintf(sStatus, sizeof(sStatus),
                     "bones[1] node-only %s | %s", nh.headKey, sSrcStatus);
        }
        return NO;
    }

    s->ok = 1;
    s->source = src;
    s->keys = keys;
    s->headNode = hit.headNode;
    s->chestNode = hit.chestNode;
    s->neckNode = hit.neckNode;
    s->at = now;
    snprintf(s->headKey, sizeof(s->headKey), "%s", hit.headKey);

    *out = hit;
    out->source = src;
    out->keys = keys;
    return hit.hasHead ? YES : NO;
}

void FFBoneInvalidate(uint64_t ent) {
    FFBoneCacheSlot *s = ffbs_slot(ent, NO);
    if (s) memset(s, 0, sizeof(*s));
}
void FFBoneInvalidateAll(void) {
    memset(sCache, 0, sizeof(sCache));
    snprintf(sStatus, sizeof(sStatus), "bones: cache cleared");
    // Keep the latched layout (it is a property of the build), but re-arm the
    // one-shot probe so the next match re-documents the node if it is still
    // unresolved.
    if (!sSrc.latched) sProbed = 0;
    if (!sTrs.latched) sProbedTrs = 0;
    if (!sTrs.latched) { sTrs.cursor = 0; sTrs.exhausted = 0; sTrs.nCand = 0; }
}

NSString *FFBoneSrcStatus(void) {
    return [NSString stringWithUTF8String:sSrcStatus];
}

NSString *FFBoneStatusString(void) {
    return [NSString stringWithUTF8String:sStatus];
}

NSString *FFBoneKeysOfEntity(uint64_t ent) {
    if (!ent) return @"";
    uint64_t helper = ffbs_r64(ent + OFF_PLAYER_BONE_HELPER);
    uint64_t dict = helper ? ffbs_r64(helper + OFF_BONE_HELPER_DICT) : 0;
    char sample[300] = { 0 };
    FFBoneHit dummy;
    memset(&dummy, 0, sizeof(dummy));
    float feet[3] = { 0, 0, 0 };
    int n = ffbs_scanStringDict(dict, feet, &dummy, sample, sizeof(sample));
    if (n <= 0) {
        uint64_t d2 = ffbs_r64(ent + OFF_ENTITY_BONE_DICT);
        n = ffbs_scanStringDict(d2, feet, &dummy, sample, sizeof(sample));
    }
    return [NSString stringWithFormat:@"keys=%d [%s]", n, sample];
}

// ============================================================
// NATIVE TRS CHAIN COMPOSER  (2026-12-19, #174)
// ============================================================
// WHY: NAPOESP.app is an EXTERNAL reader (task_for_pid + vm_read), so
// the managed bridge (Transform.get_position) is only callable when the
// build runs in-process. In the external case the head node still
// RESOLVES fine (it is just a pointer), but its world position must be
// computed from the native transform hierarchy.
//
// The previous attempts all failed for one reason: they tried to READ a
// finished world position (a cached matrix, a baked wallet field). Unity
// does not keep one for child transforms — it composes
//
//     world_i = world_parent + R_parent * (localPos_i * localScale_i)
//     R_i     = R_parent * localRot_i
//
// from the root down. So: resolve the chain (bone → … → avatar root),
// take the root's world position (which this codebase already reads
// correctly for every entity) and compose downward. Local TRS offsets
// are NOT in the metadata (engine internals are stripped), so they are
// LATCHED from behaviour, exactly like _posOffset was:
//
//   * localPosition of the ROOT equals its world position → an offset
//     whose triplet matches the known entity position is the real one.
//   * localRotation is a unit quaternion (|q| ≈ 1).
//   * localScale is (1,1,1) for avatar rigs.
//   * the parent pointer is the offset that, followed from a bone,
//     terminates at the root within 40 hops.
//
// Everything is validated before use: a composed head must land in the
// entity's body column (dy 0.9…2.3 m, ≤1.2 m horizontal) or it is
// rejected and the pose fallback keeps running. Nothing is written to
// the target process here.
// ============================================================

static int sTrsPosOff = 0, sTrsRotOff = 0, sTrsScaleOff = 0, sTrsParentOff = 0;
static int sTrsTried = 0;
static char sTrsStatus[128] = "trs: not probed";

static BOOL ffbs_q_unit(const float q[4]) {
    float n = q[0]*q[0] + q[1]*q[1] + q[2]*q[2] + q[3]*q[3];
    return (n > 0.90f && n < 1.10f);
}

// q * v  (rotate a vector by a unit quaternion, Unity order xyzw)
static void ffbs_qrot(const float q[4], const float v[3], float out[3]) {
    float x = q[0], y = q[1], z = q[2], w = q[3];
    float vx = v[0], vy = v[1], vz = v[2];
    // t = 2 * cross(q.xyz, v)
    float tx = 2.f * (y * vz - z * vy);
    float ty = 2.f * (z * vx - x * vz);
    float tz = 2.f * (x * vy - y * vx);
    out[0] = vx + w * tx + (y * tz - z * ty);
    out[1] = vy + w * ty + (z * tx - x * tz);
    out[2] = vz + w * tz + (x * ty - y * tx);
}

static void ffbs_qmul(const float a[4], const float b[4], float out[4]) {
    float ax = a[0], ay = a[1], az = a[2], aw = a[3];
    float bx = b[0], by = b[1], bz = b[2], bw = b[3];
    out[0] = aw*bx + ax*bw + ay*bz - az*by;
    out[1] = aw*by - ax*bz + ay*bw + az*bx;
    out[2] = aw*bz + ax*by - ay*bx + az*bw;
    out[3] = aw*bw - ax*bx - ay*by - az*bz;
}

// Native pointer of a managed UnityEngine.Transform (m_CachedPtr@0x10).
static uint64_t ffbs_native(uint64_t managedTr) {
    if (!ffbs_ptr(managedTr)) return 0;
    uint64_t n = ffbs_r64(managedTr + OFF_MANAGED_CACHED_PTR);
    return ffbs_ptr(n) ? n : 0;
}

// ============================================================
// #180 — COMPOSE THE BONE FROM THE NATIVE HIERARCHY
// ============================================================
// The 12:22 boneProbe settled the missing link:
//
//   boneProbe: N=0x1417D73C0 T1=0x14177A040 NAT0=0x1220D3220
//   nodeWords=12907EA30,0,14177A040,14187B240      (klass, 0, Transform, List)
//   t1Words  =1220D3220,0,2893201B0,0              (klass, 0, NATIVE, 0)
//
// So [node+0x10] IS a managed Transform and its m_CachedPtr@+0x10 IS a real
// native Transform (0x28…) — it was never zero. What is zero is
// Entity+0x58 (`chase#1: tr=0x0`), the root transform the old composer
// insisted on, so the composer was gated off for every remote entity and
// every bone fell back to `worldPos + 1.62 m`.
//
// A native Unity Transform stores LOCAL position + rotation and a PARENT
// pointer, so the world position is the chain sum — and the chain sum is
// what this does. The three offsets are RESOLVED, not assumed: every
// (pos, rot, parent) combination is scored by the same head-height oracle
// and latched only when it holds on TWO different entities.
//
// Cost while unresolved: 6 combinations per call (~15 reads each), a few
// seconds in total. Once latched: one chain walk per bone per frame.
// ============================================================

// #223 — the grid now also carries the layout ffbs_learnTRS actually
// identifies on this build (pos=0xD0 identity-verified, rot=0xE0 or
// the 0xDC stride-variant, parent=0x90 chain-verified). Before this
// the sweep could never produce the real triple (pos lacked 0xD0,
// rot stopped at 0x60, parent lacked 0x90), so `sw=done … n=0` was
// guaranteed even after the compose fix — the grid now doubles as the
// safety net when the learn's first-unit-quat scan picks a wrong
// rotation (it did pick 0xDC in the build-220 session).
static const int kTrsPosCand[] = { 0x40, 0x38, 0x48, 0x50, 0x58, 0x60, 0x30, 0x90,
                                   0xD0 };
static const int kTrsRotCand[] = { 0x00, 0x30, 0x38, 0x40, 0x48, 0x50, 0x20, 0x60,
                                   0xE0, 0xDC };
static const int kTrsParCand[] = { 0x28, 0x20, 0x30, 0x18, 0x38, 0x48, 0x50,
                                   0x90 };
#define FFTRS_NPOS ((int)(sizeof(kTrsPosCand) / sizeof(kTrsPosCand[0])))
#define FFTRS_NROT ((int)(sizeof(kTrsRotCand) / sizeof(kTrsRotCand[0])))
#define FFTRS_NPAR ((int)(sizeof(kTrsParCand) / sizeof(kTrsParCand[0])))
#define FFTRS_LEN  (FFTRS_NPOS * FFTRS_NROT * FFTRS_NPAR)

static void ffbs_trsDecode(int idx, int *p, int *r, int *pa) {
    if (p)  *p  = kTrsPosCand[(idx / (FFTRS_NROT * FFTRS_NPAR)) % FFTRS_NPOS];
    if (r)  *r  = kTrsRotCand[(idx / FFTRS_NPAR) % FFTRS_NROT];
    if (pa) *pa = kTrsParCand[idx % FFTRS_NPAR];
}

// #224 — why the last ffbs_composeTRS call returned NO (for the F-A diag).
static const char *sCmpWhy = "never";
static int sCmpN = 0;
static int sCmpAnchor = -1;
// #225 — first/top localPos the walk actually read: one glance answers
// "local-ish (0,1.34,0) / world-ish (43.8,8.6,12.9) / garbage" and pins
// whether 0xD0 behaves as m_LocalPosition on this build.
static float sCmpLp0[3] = { 0.f, 0.f, 0.f };
static float sCmpLpTop[3] = { 0.f, 0.f, 0.f };
// #225 — LIVE F-A state, appended to every aimCore status line: the
// quota-based detail lines burned their 4–8 shots before the user's
// paste window started (twice in a row), so the state must ride the
// line that always prints.
static char sFaState[64] = "never";
// #228 — PIVOT: the build-227 raw dump proved the native chain carries
// no live bone data (chain[0]+0xC0..0xFC = pointer soup / NaN where
// localPos/rot/scale should be, while the root of the SAME class reads
// a live world vector) and the matrix learn found no offset (m=0,
// mt=(0,0,0) always). After 50 consecutive band-fails with dy<0.1 the
// native thread CLOSES: composeSweep returns immediately and the aim
// runs on pose/track/chainY/box only — which is what every
// build-230 lock line already shows working (hSrc=track, measured
// dy, err 5-8°).
static int sFaClosed = 0;
static int sFaZeroN = 0;   // consecutive band-fails with |dy|<0.1
// #226 — skip accounting for the compose walk + top-node dw/ok so the
// detail line can prove WHY an anchor did or did not fire (the build-225
// log showed a=-1 next to lpTop≈feet, which is unexplainable without
// these values).
static int sCmpSkip = 0;    // nodes skipped (bad read / non-finite / huge)
static int sCmpSkipI = -1;  // first skipped chain index
static float sCmpDwTop = -1.f; // |lps[n-1]-feet| at walk end (nan if lp NaN)
static int sCmpOkTop = 0;   // lpOk[n-1] at walk end
// #227 — the walk's chain (saved for the world-matrix ladder) + the
// learned m_LocalToWorldMatrix layout. Build-226 proved the compose
// data dead: every bone's localPos reads (0,0,nan)/(0,0,0), so the
// skip-fixed compose lands on feet (fa=band dy=+0.00) on every entity.
// If the matrix is alive its TRANSLATION is the world position in a
// single read — no chain arithmetic. sMatOff==0 && sMatTried → the
// learn ran and found nothing (never rescan).
static uint64_t sCmpChain[40] = { 0 };
static int sMatOff = 0;     // localToWorld offset (0 = not learned yet)
static int sMatSlot = 0;    // 0 → translation at floats 3/7/11 (Unity),
                            // 1 → floats 12/13/14 (GL column-major)
static int sMatTried = 0;

// Walk the chain and compose. `rotOff == 0` means "ignore rotations" — a
// deliberate candidate: an avatar's bone offsets are dominated by the
// vertical spine, so even an unrotated sum lands inside the head band, and
// that keeps the resolver honest when the rotation slot cannot be read.
static BOOL ffbs_composeTRS(uint64_t boneNat, int posOff, int rotOff,
                            int parOff, const float feet[3], float out[3]) {
    // #227 — invalidate the saved chain FIRST: an entry failure must not
    // leave the PREVIOUS entity's chain visible to the matrix ladder.
    sCmpN = 0;
    sCmpAnchor = -1;
    if (!ffbs_ptr(boneNat) || !feet || !out || !posOff || !parOff) {
        sCmpWhy = "entry"; return NO;
    }
    // #225 — sized to 40 like learnTRS's ffbs_chain(maxN=40): the two
    // caps must agree, or a chain learn accepts gets rejected here.
    uint64_t chain[40];
    float   lps[40][3];
    char    lpOk[40];
    int n = 0;
    int anchor = -1;
    uint64_t cur = boneNat;
    for (int i = 0; i < 40; i++) {
        if (!ffbs_ptr(cur)) break;
        chain[n] = cur;
        lpOk[n] = 0;
        lps[n][0] = lps[n][1] = lps[n][2] = 0.f;
        if ([[FFMemory shared] read:cur + (uint64_t)posOff to:lps[n] size:12])
            lpOk[n] = 1;
        n++;
        // ============================================================
        // #224 — ANCHOR-STOP WALK.
        // learnTRS verified "the chain ends on the avatar root" on the
        // LOCAL avatar — whose root has no scene parent. A REMOTE root
        // can parent to a pool/manager node, so the walk CONTINUES past
        // it into scene plumbing. The avatar root's "local" position IS
        // the world position (identity-verified: (24.8,8.4,68.6) …),
        // and with the walk running past it the old loop read that
        // world-sized vector as a bone link → `mag > 40 → return NO`
        // on every entity of this map — build-223
        // `sw=done idx=720 n=0`, `node-only bone_Head`, table locks,
        // with the CORRECT offsets (F-A) and all 720 grid combos dead
        // at the same line. Stop the walk AT the world anchor
        // (|lp − feet| ≤ 2 m — exact, rootWorld == feet — or |lp| > 40
        // for a manager-relative root) and compose only the bones
        // below it; everything above is scene plumbing whose offset
        // `feet` already covers.
        // ============================================================
        if (lpOk[n - 1]) {
            float dx = lps[n-1][0] - feet[0];
            float dy = lps[n-1][1] - feet[1];
            float dz = lps[n-1][2] - feet[2];
            float dw = sqrtf(dx * dx + dy * dy + dz * dz);
            float mg = sqrtf(lps[n-1][0] * lps[n-1][0] +
                             lps[n-1][1] * lps[n-1][1] +
                             lps[n-1][2] * lps[n-1][2]);
            if (dw <= 2.0f || mg > 40.f) { anchor = n - 1; break; }
        }
        uint64_t par = ffbs_r64(cur + (uint64_t)parOff);
        if (!ffbs_ptr(par) || par == cur) break;
        cur = par;
    }
    sCmpN = n;
    sCmpAnchor = anchor;
    sCmpSkip = 0;
    sCmpSkipI = -1;
    memcpy(sCmpChain, chain, sizeof(uint64_t) * (size_t)n);  // #227
    if (n > 0) {
        memcpy(sCmpLp0, lps[0], sizeof(sCmpLp0));
        memcpy(sCmpLpTop, lps[n - 1], sizeof(sCmpLpTop));
        sCmpOkTop = lpOk[n - 1] ? 1 : 0;
        float dxt = lps[n - 1][0] - feet[0];
        float dyt = lps[n - 1][1] - feet[1];
        float dzt = lps[n - 1][2] - feet[2];
        sCmpDwTop = sqrtf(dxt * dxt + dyt * dyt + dzt * dzt);
    }
    if (n < 2) { sCmpWhy = "n<2"; return NO; }   // a single node says nothing
    // ============================================================
    // #225 — TRUST A CHAIN THAT REACHED THE WORLD ANCHOR.
    // learnTRS validates the parent offset by ending on the avatar
    // root and accepts up to 39 hops; this old `n > 20` heuristic
    // rejected ANY chain over 20 BEFORE the anchor logic could
    // matter. A modern rig has 21+ transforms below the character
    // root (per-bone wrapper nodes, twist joints), so every compose
    // died `n>20` first — the universal failure under
    // `sw=done idx=720 n=0` in build-224 (and why the #223/#224
    // mag/anchor fixes never got a chance to run). An anchor REACHED
    // is proof the offset is right → allow the full array. Keep the
    // heuristic only for anchor-less walks nothing validated.
    // ============================================================
    if (anchor < 0 && n > 20) { sCmpWhy = "n>20"; return NO; }

    float pos[3] = { feet[0], feet[1], feet[2] };
    float rot[4] = { 0.f, 0.f, 0.f, 1.f };
    // #224 — start the rotation frame at the ANCHOR's own rotation (the
    // avatar root's world facing). Its POSITION is skipped — `feet`
    // already anchors it — but its rotation is the frame the bone
    // localPoss below are expressed in. FFBoneComposeWorld has always
    // applied rootQ; the old loop dropped the facing and composed any
    // spine lean in the wrong frame.
    if (anchor >= 0 && rotOff) {
        float aq[4] = { 0, 0, 0, 1 };
        if ([[FFMemory shared] read:chain[anchor] + (uint64_t)rotOff
                                  to:aq size:16] && ffbs_q_unit(aq)) {
            memcpy(rot, aq, sizeof(rot));
        }
    }
    int start = (anchor >= 0) ? anchor - 1 : n - 1;
    int skips = 0, skipI = -1;
    for (int i = start; i >= 0; i--) {
        // #226 — SKIP broken links instead of killing the whole compose.
        // The build-225 log pinned the killer: bone nodes read
        // `localPos=(0,0,nan)` at posOff, and ONE NaN used to `return NO`
        // for the entire entity (fa=c:finite), so the latch never fired on
        // ANY of them. A skipped node contributes nothing (its rotation is
        // not applied either) and the BAND judges the result — a compose
        // landing in the head band is still a measured point on this body,
        // while a hard fail guarantees the fixed stance table instead.
        float *lp = lps[i];
        if (!lpOk[i] ||
            !isfinite(lp[0]) || !isfinite(lp[1]) || !isfinite(lp[2]) ||
            fabsf(lp[0]) > 50.f || fabsf(lp[1]) > 50.f ||
            fabsf(lp[2]) > 50.f) {
            skips++;
            if (skipI < 0) skipI = i;
            continue;
        }
        if (rotOff) {
            float lq[4] = { 0, 0, 0, 1 };
            if (![[FFMemory shared] read:chain[i] + (uint64_t)rotOff
                                      to:lq size:16] || !ffbs_q_unit(lq)) {
                // #224 — soften exactly like FFBoneComposeWorld: a
                // non-unit read becomes identity and the BAND (the
                // real oracle) judges the result, instead of one bad
                // quat on one node killing every compose — the old
                // `return NO` here was the second hard-fail mode.
                lq[0] = lq[1] = lq[2] = 0.f; lq[3] = 1.f;
            }
            float rl[3];
            ffbs_qrot(rot, lp, rl);
            pos[0] += rl[0]; pos[1] += rl[1]; pos[2] += rl[2];
            float nr[4];
            ffbs_qmul(rot, lq, nr);
            memcpy(rot, nr, sizeof(rot));
        } else {
            pos[0] += lp[0]; pos[1] += lp[1]; pos[2] += lp[2];
        }
    }
    sCmpSkip = skips;
    sCmpSkipI = skipI;
    sCmpWhy = "ok";
    out[0] = pos[0]; out[1] = pos[1]; out[2] = pos[2];
    return YES;
}

// The bone's native Transform, from the node we already resolved.
static uint64_t ffbs_nodeNative(uint64_t node) {
    uint64_t t1 = ffbs_r64(node + OFF_NODE_TRANSFORM);
    return ffbs_native(t1);
}

static BOOL ffbs_trsPos(uint64_t node, const float feet[3], float out[3]) {
    if (!sTrs.latched) return NO;
    uint64_t nat = ffbs_nodeNative(node);
    if (!nat) return NO;
    float p[3] = { 0, 0, 0 };
    if (sTrs.matMode) {
        // #227 — matrix latch: ONE read of m_LocalToWorldMatrix gives
        // the bone's world position. The band re-checks it against the
        // LIVE feet every resolve, so a stale matrix degrades to the
        // next ladder rung instead of aiming at an old position.
        if (!sMatOff) return NO;
        float m[16];
        if (![[FFMemory shared] read:nat + (uint64_t)sMatOff to:m size:64])
            return NO;
        float *t = sMatSlot ? m + 12 : m + 3;
        if (!isfinite(t[0]) || !isfinite(t[1]) || !isfinite(t[2])) return NO;
        p[0] = t[0]; p[1] = t[1]; p[2] = t[2];
    } else if (!ffbs_composeTRS(nat, sTrs.posOff, sTrs.rotOff, sTrs.parOff,
                               feet, p)) {
        return NO;
    }
    if (!ffbs_headBandWide(p, feet)) return NO;
    out[0] = p[0]; out[1] = p[1]; out[2] = p[2];
    return YES;
}

static void ffbs_composeSweep(uint64_t node, uint64_t ent,
                              const float feet[3], int budget) {
    if (sTrs.latched || !ent || !budget) return;
    // #228 — the native thread is CLOSED (see sFaClosed): no live
    // localPos/matrix exists to compose from — returning here turns
    // the whole native rung (F-A + candidates + grid) into a no-op
    // and hands the head to the pose/track/chainY/table ladder.
    if (sFaClosed) return;
    uint64_t nat = ffbs_nodeNative(node);
    if (!nat) return;

    // ============================================================
    // #221 — TRY THE LEARNED LAYOUT FIRST.
    // The build-220 log shows the two composers never meeting:
    //   `trs: pos=0xD0 rot=0xDC scale=0xF0 parent=0x90`
    //   `bones[1] node-only bone_Head | src: sweep done, 0 candidates`
    //   `chase#2: tr=0x0`
    // ffbs_learnTRS already IDENTITY-VERIFIED the native Transform
    // layout (root localPos == rootWorld < 0.05 m on the local
    // avatar), but the grid below sweeps
    //   pos {0x40,0x38,0x48,0x50,0x58,0x60,0x30,0x90} x
    //   rot {0x00,0x30,0x38,0x40,0x48,0x50,0x20,0x60} x
    //   par {0x28,0x20,0x30,0x18,0x38,0x48,0x50}
    // which does NOT contain 0xD0/0xDC/0x90 — so the sweep could
    // never latch, ffbs_trsPos stayed dead, and every pooled-chain
    // enemy (latRej 5-80 m, 58% of body ticks) fell through to the
    // fixed stance table `off=(0.00,1.34,0.00)` — the "head point
    // marked at one spot while the enemy stands still" the user
    // reports. The OTHER composer (FFBoneComposeWorld) consumes the
    // learned offsets but is gated on Entity+0x58 != 0, which reads
    // 0 for every remote body. Seed THIS feet-anchored composer
    // with the learned layout: it needs no root transform.
    // ============================================================
    if (sTrsPosOff && sTrsRotOff && sTrsParentOff) {
        float v[3] = { 0, 0, 0 };
        BOOL faComp = ffbs_composeTRS(nat, sTrsPosOff, sTrsRotOff,
                                      sTrsParentOff, feet, v);
        if (faComp && ffbs_headBandWide(v, feet)) {
            sTrs.latched = 1;
            sTrs.posOff = sTrsPosOff;
            sTrs.rotOff = sTrsRotOff;
            sTrs.parOff = sTrsParentOff;
            snprintf(sTrsStatus, sizeof(sTrsStatus),
                     "trs: LATCHED learned pos=0x%X rot=0x%X parent=0x%X",
                     sTrs.posOff, sTrs.rotOff, sTrs.parOff);
            snprintf(sFaState, sizeof(sFaState), "LATCH");
            FFDiagLog(@"bones: NATIVE TRS LATCHED from the LEARNED layout "
                      @"pos=0x%X rot=0x%X parent=0x%X — head composed from "
                      @"the real bone chain (%.2f m above feet)",
                      sTrs.posOff, sTrs.rotOff, sTrs.parOff,
                      v[1] - feet[1]);
            return;
        }
        // ============================================================
        // #227 — DIRECT WORLD-MATRIX RUNG.
        // Build-226 pinned the compose data as dead: bone nodes read
        // localPos=(0,0,nan)/(0,0,0), so the skip-fixed compose lands
        // on FEET (fa=band dy=+0.00 sk=...@...) on every entity — bone
        // localPosition is simply not maintained by this game. But the
        // renderer still needs each bone's world matrix: if
        // m_LocalToWorldMatrix is alive its TRANSLATION is the world
        // position in ONE read, no chain arithmetic. Learn the offset
        // on the feet-validated anchor root (translation == feet — the
        // same identity learn as posOff, plus matrix structure checks
        // so the localPos field cannot alias as a "translation"), then
        // ladder the saved chain HEAD-FIRST; the band against the LIVE
        // feet is the oracle (a stale matrix fails |lat|/dy).
        // ============================================================
        if (sCmpN > 0) {
            if (!sMatOff && !sMatTried && sCmpAnchor >= 0) {
                uint64_t rootNat = sCmpChain[sCmpAnchor];
                for (int o = 0x20; o <= 0x180 && !sMatOff; o += 4) {
                    float m[16];
                    if (![[FFMemory shared] read:rootNat + (uint64_t)o
                                            to:m size:64]) continue;
                    if (!isfinite(m[15]) || fabsf(m[15] - 1.f) > 0.01f)
                        continue;                       // affine last cell
                    if (!isfinite(m[0]) || !isfinite(m[1]) || !isfinite(m[2]))
                        continue;
                    float r0 = m[0] * m[0] + m[1] * m[1] + m[2] * m[2];
                    if (r0 < 0.4f || r0 > 1.6f) continue;  // rotation row
                    float *t0 = m + 3, *t1 = m + 12;
                    BOOL z12 = fabsf(m[12]) < 0.01f && fabsf(m[13]) < 0.01f &&
                               fabsf(m[14]) < 0.01f;    // last row 0,0,0,1
                    BOOL z3 = fabsf(m[3]) < 0.01f && fabsf(m[7]) < 0.01f &&
                              fabsf(m[11]) < 0.01f;
                    if (z12 && fabsf(t0[0] - feet[0]) < 0.05f &&
                        fabsf(t0[1] - feet[1]) < 0.05f &&
                        fabsf(t0[2] - feet[2]) < 0.05f) {
                        sMatOff = o; sMatSlot = 0; break;   // Unity layout
                    }
                    if (z3 && fabsf(t1[0] - feet[0]) < 0.05f &&
                        fabsf(t1[1] - feet[1]) < 0.05f &&
                        fabsf(t1[2] - feet[2]) < 0.05f) {
                        sMatOff = o; sMatSlot = 1; break;   // GL layout
                    }
                }
                sMatTried = 1;
            }
            if (sMatOff) {
                for (int i = 0; i < sCmpN; i++) {   // head first
                    float m[16];
                    if (![[FFMemory shared] read:sCmpChain[i] +
                                                  (uint64_t)sMatOff
                                            to:m size:64]) continue;
                    float *t = sMatSlot ? m + 12 : m + 3;
                    if (!isfinite(t[0]) || !isfinite(t[1]) ||
                        !isfinite(t[2])) continue;
                    float mv[3] = { t[0], t[1], t[2] };
                    if (!ffbs_headBandWide(mv, feet)) continue;
                    sTrs.latched = 1;
                    sTrs.matMode = 1;
                    snprintf(sTrsStatus, sizeof(sTrsStatus),
                             "trs: LATCHED matrix off=0x%X slot=%d",
                             sMatOff, sMatSlot);
                    snprintf(sFaState, sizeof(sFaState), "LATCH");
                    FFDiagLog(@"bones: NATIVE TRS LATCHED via WORLD MATRIX "
                              @"off=0x%X slot=%d node[%d] of %d — head world "
                              @"in one read (%.2f m above feet)",
                              sMatOff, sMatSlot, i, sCmpN,
                              mv[1] - feet[1]);
                    return;
                }
            }
        }
        // #225 — LIVE state for FFBoneTRSStatus: rides every aimCore
        // line, so the next log answers compose-vs-band even when the
        // paste window starts long after the app did.
        float dyl = v[1] - feet[1];
        float lat = sqrtf((v[0] - feet[0]) * (v[0] - feet[0]) +
                          (v[2] - feet[2]) * (v[2] - feet[2]));
        // #228 — PIVOT: dy<0.1 on a band-fail = the compose lands ON
        // THE FEET (no head height exists anywhere in the walk) — the
        // exact signature of a compose built from dead/stale localPos.
        // lat is deliberately NOT part of the test (the log had
        // lat=0.46 with dy=0 — horizontal-only junk still means no
        // head height). 50 consecutive such band-fails (any entity)
        // = the native thread has no data worth retrying: CLOSE it
        // (see sFaClosed) and let the aim ladder run on pose/track/
        // chainY/box only. A single dy>0.1 result (real height data
        // anywhere) resets the counter and keeps the thread alive.
        if (faComp && fabsf(dyl) < 0.10f) {
            if (++sFaZeroN >= 50 && !sFaClosed) {
                sFaClosed = 1;
                snprintf(sFaState, sizeof(sFaState),
                         "closed dy<0.1 x%d", sFaZeroN);
                FFDiagLog(@"bones: native compose CLOSED after %d band "
                          @"fails with dy<0.1 — raw dump showed dead "
                          @"localPos + no matrix offset; aim = pose/"
                          @"track/box only from here", sFaZeroN);
                return;
            }
        } else if (faComp) {
            sFaZeroN = 0;   // real height data — thread stays open
        }
        if (faComp) {
            if (sCmpSkip > 0)
                snprintf(sFaState, sizeof(sFaState),
                         "band dy=%+.2f lat=%.2f sk=%d@%d m=%d",
                         dyl, lat, sCmpSkip, sCmpSkipI, sMatOff);
            else
                snprintf(sFaState, sizeof(sFaState),
                         "band dy=%+.2f lat=%.2f m=%d",
                         dyl, lat, sMatOff);
        } else {
            snprintf(sFaState, sizeof(sFaState), "c:%s n=%d a=%d",
                     sCmpWhy, sCmpN, sCmpAnchor);
        }
        // #225 — detail re-emit every 8 s (the old 4/8-shot quota was
        // always spent before the user's paste window opened). lp0/
        // lpTop show what the walk really read at posOff: local-ish
        // (0,1.34,0) vs world-ish (43.8,8.6,12.9) vs garbage.
        static CFAbsoluteTime sFaAt = 0;
        CFAbsoluteTime nowFa = CFAbsoluteTimeGetCurrent();
        if (nowFa - sFaAt > 8.0) {
            sFaAt = nowFa;
            if (faComp) {
                // #227 — decisive witnesses for the next log: both
                // native vtables (same class → the (0,0,nan) localPos
                // is REAL data, not a wrong-object read), the head's
                // matrix translation if learned, and the raw16 floats
                // at +0xC0 (covers localPos@0xD0, rot@0xE0, scale@0xF0).
                uint64_t kls = 0, rkl = 0;
                float raw[16];
                memset(raw, 0, sizeof(raw));
                [[FFMemory shared] read:nat to:&kls size:8];
                if (sCmpN > 0) {
                    uint64_t rootN = (sCmpAnchor >= 0)
                        ? sCmpChain[sCmpAnchor] : sCmpChain[sCmpN - 1];
                    [[FFMemory shared] read:rootN to:&rkl size:8];
                }
                [[FFMemory shared] read:nat + 0xC0 to:raw size:64];
                float mt[3] = { 0, 0, 0 };
                int mtOK = 0;
                if (sMatOff && sCmpN > 0) {
                    float m[16];
                    if ([[FFMemory shared] read:sCmpChain[0] +
                                              (uint64_t)sMatOff
                                            to:m size:64]) {
                        float *t = sMatSlot ? m + 12 : m + 3;
                        mt[0] = t[0]; mt[1] = t[1]; mt[2] = t[2];
                        mtOK = 1;
                    }
                }
                FFDiagLog(@"bones: F-A band FAIL dy=%.2f lat=%.2f nat=0x%llX "
                          @"lp0=(%.2f,%.2f,%.2f) lpTop=(%.2f,%.2f,%.2f) "
                          @"dwTop=%.2f okTop=%d sk=%d@%d mat=0x%X/%d "
                          @"kls=0x%llX rkl=0x%llX mt=(%.2f,%.2f,%.2f)%d "
                          @"raw=(%.3g,%.3g,%.3g,%.3g,%.3g,%.3g,%.3g,%.3g,"
                          @"%.3g,%.3g,%.3g,%.3g,%.3g,%.3g,%.3g,%.3g) "
                          @"feet=(%.1f,%.1f,%.1f)",
                          dyl, lat, nat,
                          sCmpLp0[0], sCmpLp0[1], sCmpLp0[2],
                          sCmpLpTop[0], sCmpLpTop[1], sCmpLpTop[2],
                          sCmpDwTop, sCmpOkTop, sCmpSkip, sCmpSkipI,
                          sMatOff, sMatSlot, kls, rkl,
                          mt[0], mt[1], mt[2], mtOK,
                          raw[0], raw[1], raw[2], raw[3],
                          raw[4], raw[5], raw[6], raw[7],
                          raw[8], raw[9], raw[10], raw[11],
                          raw[12], raw[13], raw[14], raw[15],
                          feet[0], feet[1], feet[2]);
            } else {
                FFDiagLog(@"bones: F-A compose FAIL why=%s n=%d a=%d "
                          @"nat=0x%llX lp0=(%.2f,%.2f,%.2f) "
                          @"lpTop=(%.2f,%.2f,%.2f) dwTop=%.2f okTop=%d "
                          @"sk=%d@%d feet=(%.1f,%.1f,%.1f) "
                          @"pos=0x%X rot=0x%X par=0x%X",
                          sCmpWhy, sCmpN, sCmpAnchor, nat,
                          sCmpLp0[0], sCmpLp0[1], sCmpLp0[2],
                          sCmpLpTop[0], sCmpLpTop[1], sCmpLpTop[2],
                          sCmpDwTop, sCmpOkTop, sCmpSkip, sCmpSkipI,
                          feet[0], feet[1], feet[2],
                          sTrsPosOff, sTrsRotOff, sTrsParentOff);
            }
        }
    }

    // (1) a combination recorded on another entity gets tested on THIS one
    for (int i = 0; i < sTrs.nCand; i++) {
        FFTrsCand *c = &sTrs.cand[i];
        if (c->ent == ent) continue;
        int p = 0, r = 0, pa = 0;
        ffbs_trsDecode(c->idx, &p, &r, &pa);
        float v[3] = { 0, 0, 0 };
        if (ffbs_composeTRS(nat, p, r, pa, feet, v) && ffbs_headBandWide(v, feet)) {
            sTrs.latched = 1;
            sTrs.posOff = p; sTrs.rotOff = r; sTrs.parOff = pa;
            FFDiagLog(@"bones: NATIVE TRS LATCHED pos=0x%X rot=0x%X parent=0x%X "
                      @"— head is composed from the real bone chain "
                      @"(%.2f m above feet)", p, r, pa, v[1] - feet[1]);
            return;
        }
    }

    // (2) sweep the combination space
    int tries = 0;
    while (tries < budget && sTrs.cursor < FFTRS_LEN) {
        int idx = sTrs.cursor++;
        // #224 — count ATTEMPTS, not successes: with the compose
        // rewrite a dead entity must not churn the whole grid
        // (720 combos × ~30 reads) inside a single solve call — the
        // build-223 perf spikes (17–30 ms) came from exactly that.
        tries++;
        int p = 0, r = 0, pa = 0;
        ffbs_trsDecode(idx, &p, &r, &pa);
        float v[3] = { 0, 0, 0 };
        if (!ffbs_composeTRS(nat, p, r, pa, feet, v)) continue;
        if (!ffbs_headBandWide(v, feet)) continue;
        BOOL dup = NO;
        for (int i = 0; i < sTrs.nCand; i++)
            if (sTrs.cand[i].idx == idx && sTrs.cand[i].ent == ent) dup = YES;
        if (!dup && sTrs.nCand < 8) {
            sTrs.cand[sTrs.nCand].idx = idx;
            sTrs.cand[sTrs.nCand].ent = ent;
            sTrs.nCand++;
        }
    }
    if (sTrs.cursor >= FFTRS_LEN && !sTrs.exhausted) {
        sTrs.exhausted = 1;
        int p = 0, r = 0, pa = 0;
        FFDiagLog(@"bones: native TRS sweep finished (%d combinations, %d in the "
                  @"head band) — waiting for a second entity to confirm",
                  FFTRS_LEN, sTrs.nCand);
        if (sTrs.nCand > 0) {
            ffbs_trsDecode(sTrs.cand[0].idx, &p, &r, &pa);
            FFDiagLog(@"bones: best TRS candidate pos=0x%X rot=0x%X parent=0x%X",
                      p, r, pa);
        } else if (!sProbedTrs) {
            // nothing passed AND we have not documented the node the composer
            // actually walks yet — this census (parent slots + unit quats) is
            // what pins the layout by hand when the automatic sweep cannot.
            sProbedTrs = 1;
            ffbs_probe(node, feet, YES);
        }
    }
}

// Walk parent pointers from `native` until the chain ends; returns the
// number of hops (or -1 when the parent offset is unusable).
static int ffbs_chain(uint64_t native, uint64_t *chain, int maxN) {
    if (!sTrsParentOff) return -1;
    int n = 0;
    uint64_t cur = native;
    for (int i = 0; i < maxN; i++) {
        if (!ffbs_ptr(cur)) return -1;
        if (chain) chain[n] = cur;
        n++;
        uint64_t par = ffbs_r64(cur + sTrsParentOff);
        if (!ffbs_ptr(par) || par == cur) break;
        cur = par;
    }
    return n;
}

// Latch the four native offsets from behaviour. `boneTr` is any resolved
// bone Transform of the same avatar, `rootTr` the entity's own Transform
// and `rootWorld` its world position (already read correctly).
static void ffbs_learnTRS(uint64_t boneTr, uint64_t rootTr, const float rootWorld[3]) {
    if (sTrsTried && sTrsPosOff && sTrsRotOff && sTrsParentOff) return;
    sTrsTried = 1;
    uint64_t boneNat = ffbs_native(boneTr);
    uint64_t rootNat = ffbs_native(rootTr);
    if (!boneNat || !rootNat) {
        snprintf(sTrsStatus, sizeof(sTrsStatus), "trs: no native transform");
        return;
    }

    // ---- localPosition: for the ROOT, local == world ------------------
    if (!sTrsPosOff) {
        for (int o = 0x20; o <= 0x140; o += 4) {
            float v[3] = { 0, 0, 0 };
            if (![[FFMemory shared] read:rootNat + (uint64_t)o to:v size:12]) continue;
            if (!isfinite(v[0]) || !isfinite(v[1]) || !isfinite(v[2])) continue;
            if (fabsf(v[0] - rootWorld[0]) < 0.05f &&
                fabsf(v[1] - rootWorld[1]) < 0.05f &&
                fabsf(v[2] - rootWorld[2]) < 0.05f) {
                sTrsPosOff = o;
                break;
            }
        }
    }

    // ---- localRotation: unit quaternion, not the position field -------
    if (sTrsPosOff && !sTrsRotOff) {
        for (int o = 0x20; o <= 0x140; o += 4) {
            if (o == sTrsPosOff) continue;
            float q[4] = { 0, 0, 0, 0 };
            if (![[FFMemory shared] read:rootNat + (uint64_t)o to:q size:16]) continue;
            if (ffbs_q_unit(q)) { sTrsRotOff = o; break; }
        }
    }

    // ---- localScale: (1,1,1) for avatar rigs --------------------------
    if (sTrsPosOff && !sTrsScaleOff) {
        for (int o = 0x20; o <= 0x140; o += 4) {
            if (o == sTrsPosOff || o == sTrsRotOff) continue;
            float v[3] = { 0, 0, 0 };
            if (![[FFMemory shared] read:rootNat + (uint64_t)o to:v size:12]) continue;
            if (fabsf(v[0] - 1.f) < 0.01f && fabsf(v[1] - 1.f) < 0.01f &&
                fabsf(v[2] - 1.f) < 0.01f) { sTrsScaleOff = o; break; }
        }
    }

    // ---- parent pointer: the one that walks the bone up to the root ----
    if (sTrsPosOff && !sTrsParentOff) {
        for (int o = 0x20; o <= 0x140; o += 8) {
            if (o == sTrsPosOff || o == sTrsRotOff || o == sTrsScaleOff) continue;
            uint64_t p = ffbs_r64(boneNat + (uint64_t)o);
            if (!ffbs_ptr(p) || p == boneNat) continue;
            int saved = sTrsParentOff;
            sTrsParentOff = o;
            uint64_t chain[40] = { 0 };
            int n = ffbs_chain(boneNat, chain, 40);
            sTrsParentOff = saved;
            if (n <= 0 || n >= 40) continue;
            // the chain must end on the avatar root
            if (chain[n - 1] == rootNat) { sTrsParentOff = o; break; }
        }
    }

    snprintf(sTrsStatus, sizeof(sTrsStatus),
             "trs: pos=0x%X rot=0x%X scale=0x%X parent=0x%X",
             sTrsPosOff, sTrsRotOff, sTrsScaleOff, sTrsParentOff);
}

// Compose the world position of `boneTr` given the entity's root
// Transform + its known world position. Returns NO when anything is
// missing or the result fails the body-column test.
BOOL FFBoneComposeWorld(uint64_t boneTr, uint64_t rootTr,
                        const float rootWorld[3], float out[3]) {
    if (!boneTr || !rootTr || !rootWorld || !out) return NO;
    ffbs_learnTRS(boneTr, rootTr, rootWorld);
    if (!sTrsPosOff || !sTrsRotOff || !sTrsParentOff) return NO;

    uint64_t boneNat = ffbs_native(boneTr);
    uint64_t rootNat = ffbs_native(rootTr);
    if (!boneNat || !rootNat) return NO;

    uint64_t chain[40] = { 0 };
    int n = ffbs_chain(boneNat, chain, 40);
    if (n <= 0 || n >= 40) return NO;

    // chain[0] = bone … chain[n-1] = root.  Compose downward.
    float pos[3] = { rootWorld[0], rootWorld[1], rootWorld[2] };
    float rot[4] = { 0, 0, 0, 1 };
    float rootQ[4] = { 0, 0, 0, 1 };
    if ([[FFMemory shared] read:rootNat + (uint64_t)sTrsRotOff to:rootQ size:16] &&
        ffbs_q_unit(rootQ)) {
        memcpy(rot, rootQ, sizeof(rot));
    }
    for (int i = n - 2; i >= 0; i--) {
        uint64_t node = chain[i];
        float lq[4] = { 0, 0, 0, 1 };
        float lp[3] = { 0, 0, 0 };
        float ls[3] = { 1, 1, 1 };
        if (![[FFMemory shared] read:node + (uint64_t)sTrsRotOff to:lq size:16]) return NO;
        if (!ffbs_q_unit(lq)) lq[0] = lq[1] = lq[2] = 0.f, lq[3] = 1.f;
        if (![[FFMemory shared] read:node + (uint64_t)sTrsPosOff to:lp size:12]) return NO;
        if (sTrsScaleOff &&
            ![[FFMemory shared] read:node + (uint64_t)sTrsScaleOff to:ls size:12])
            ls[0] = ls[1] = ls[2] = 1.f;
        float v[3] = { lp[0] * ls[0], lp[1] * ls[1], lp[2] * ls[2] };
        if (!isfinite(v[0]) || !isfinite(v[1]) || !isfinite(v[2])) return NO;
        if (fabsf(v[0]) > 50.f || fabsf(v[1]) > 50.f || fabsf(v[2]) > 50.f) return NO;
        float rv[3] = { 0, 0, 0 };
        ffbs_qrot(rot, v, rv);
        pos[0] += rv[0]; pos[1] += rv[1]; pos[2] += rv[2];
        float nq[4] = { 0, 0, 0, 1 };
        ffbs_qmul(rot, lq, nq);
        memcpy(rot, nq, sizeof(rot));
    }

    // ---- validate: body column above the feet -------------------------
    float dy = pos[1] - rootWorld[1];
    float dx = pos[0] - rootWorld[0], dz = pos[2] - rootWorld[2];
    if (!isfinite(pos[0]) || !isfinite(pos[1]) || !isfinite(pos[2])) return NO;
    if (dy < 0.60f || dy > 2.40f) return NO;
    if (sqrtf(dx * dx + dz * dz) > 1.20f) return NO;
    out[0] = pos[0]; out[1] = pos[1]; out[2] = pos[2];
    return YES;
}

NSString *FFBoneTRSStatus(void) {
    // #221 — one line must answer BOTH machines: the learned native
    // layout (sTrsStatus) and the feet-anchored grid sweep (sTrs), so
    // "sw=LATCH/done/running" says whether the composer is latched
    // (heads resolve) or still sweeping / exhausted (stance table).
    // #229 — after the #228 closure composeSweep returns at the top,
    // so the grid cursor freezes mid-sweep and "running idx=294"
    // printed forever was a lie: say "closed".
    const char *sw = sTrs.latched ? "LATCH" :
                     (sFaClosed ? "closed" :
                      (sTrs.exhausted ? "done" : "running"));
    return [NSString stringWithFormat:@"%s | sw=%s idx=%d n=%d | fa=%s",
            sTrsStatus, sw, sTrs.cursor, sTrs.nCand, sFaState];
}
