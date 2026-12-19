#import "FFBoneSolver.h"
#import "FFManaged.h"
#import "FFMemory.h"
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
    if (FFMgrGetTransformPos(transformObj, out)) return YES;
    return FFMgrGetTransformPosNative(transformObj, out);
}

static uint64_t sCurRootTr = 0;   // entity Transform* for the current solve
BOOL FFBoneComposeWorld(uint64_t boneTr, uint64_t rootTr,
                        const float rootWorld[3], float out[3]);

static uint64_t sCurEnt = 0;

// ============================================================
// 2026-12-19 (#175) — BONE POSITION AUTO-RESOLVER
// ============================================================
// Device log 12:02:09 proved the NODE side is solved:
//
//   nodeDict via Player+0x16B8 count=18
//   keys=[bone_Root,…,bone_Neck,bone_Head] head=0x13F0D5810
//
// and that the POSITION side is the only thing left:
//
//   chase#1: tr=0x13F399940 nat=0x0        ← m_CachedPtr@+0x10 is ZERO
//   r58 = (0.00,0.00,0.00)                 ← +0x58 zero on a bone node
//
// So in THIS build a bone node carries no cached world position, and the
// "Transform" reachable from it is not a managed wrapper with a
// m_CachedPtr (the external reader cannot call get_position anyway).
// The world position therefore has to be RESOLVED, not looked up — same
// idea as the camera yaw/pitch resolver, with a much better oracle:
// a HEAD bone has to sit 1.3–2.1 m above the entity's own feet and at
// most 0.95 m to the side. That is a geometric fact about the avatar,
// so a wrong candidate cannot survive it.
//
//   path 1  node      + off
//   path 2  Transform + off          (Transform = node+0x10)
//   path 3  Transform2+ off          (Transform2 = Transform+0x10)
//
// Each (path, off) is evaluated on EVERY entity seen; the layout is a
// property of the build, so a candidate is latched only after it holds
// for TWO different entities. Cost: 12 triplet reads per 0.5 s while
// unresolved, ONE read per entity after — cheaper than the dictionary
// walk it feeds.
// ============================================================

// A candidate layout seen on exactly one entity. It is only latched after
// the SAME (path, off) also lands in the head band of a DIFFERENT entity —
// that is what makes the guess a build property instead of a coincidence.
typedef struct { int path, off; uint64_t ent; } FFBoneCand;
#define FFBS_MAX_CAND 8

typedef struct {
    int      path;          // 1/2/3, 0 = unresolved
    int      off;
    FFBoneCand cand[FFBS_MAX_CAND];
    int      nCand;
} FFBoneSrcT;
static FFBoneSrcT sSrc;
static int  sScanPath = 1, sScanOff = 0x10;
static char sSrcStatus[96] = "src: scanning";
static int  sProbed = 0;

static uint64_t ffbs_srcBase(uint64_t node, int path) {
    if (path == 1) return node;
    uint64_t t = ffbs_r64(node + OFF_NODE_TRANSFORM);
    if (!ffbs_ptr(t)) return 0;
    if (path == 2) return t;
    uint64_t t2 = ffbs_r64(t + OFF_MANAGED_CACHED_PTR);
    return ffbs_ptr(t2) ? t2 : 0;
}

static BOOL ffbs_triplet(uint64_t base, int off, float out[3]) {
    if (!ffbs_ptr(base) || off < 0) return NO;
    float v[3] = { 0, 0, 0 };
    if (![[FFMemory shared] read:base + (uint64_t)off to:v size:12]) return NO;
    if (!isfinite(v[0]) || !isfinite(v[1]) || !isfinite(v[2])) return NO;
    out[0] = v[0]; out[1] = v[1]; out[2] = v[2];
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
    if (!sSrc.path) return NO;
    uint64_t base = ffbs_srcBase(node, sSrc.path);
    if (!base) return NO;
    float v[3] = { 0, 0, 0 };
    if (!ffbs_triplet(base, sSrc.off, v)) return NO;
    if (!ffbs_headBand(v, feet)) return NO;
    out[0] = v[0]; out[1] = v[1]; out[2] = v[2];
    return YES;
}

// One-shot layout dump: tells us where the floats actually live when the
// resolver cannot find them.
static void ffbs_probe(uint64_t node, const float feet[3]) {
    if (sProbed) return;
    sProbed = 1;
    uint64_t bases[3] = { node, ffbs_r64(node + OFF_NODE_TRANSFORM), 0 };
    if (ffbs_ptr(bases[1])) bases[2] = ffbs_r64(bases[1] + OFF_MANAGED_CACHED_PTR);
    char buf[700];
    int n = 0;
    n += snprintf(buf + n, sizeof(buf) - n,
                  "boneProbe: N=0x%llX T=0x%llX T2=0x%llX feet=(%.1f,%.1f,%.1f)",
                  (unsigned long long)node, (unsigned long long)bases[1],
                  (unsigned long long)bases[2], feet[0], feet[1], feet[2]);
    for (int b = 0; b < 3; b++) {
        if (!ffbs_ptr(bases[b])) continue;
        for (int off = 0x10; off <= 0x80 && n < (int)sizeof(buf) - 120; off += 4) {
            float v[3] = { 0, 0, 0 };
            if (!ffbs_triplet(bases[b], off, v)) continue;
            float dy = v[1] - feet[1];
            if (dy > -3.f && dy < 3.f && fabsf(v[0] - feet[0]) < 6.f &&
                fabsf(v[2] - feet[2]) < 6.f)
                n += snprintf(buf + n, sizeof(buf) - n,
                              " | p%d+%X=(%.2f,%.2f,%.2f)", b + 1, off, v[0], v[1], v[2]);
        }
    }
    NSLog(@"[FFBone] %s", buf);
}

static void ffbs_scanBatch(uint64_t node, uint64_t ent, const float feet[3], int budget) {
    if (sSrc.path || !budget || !ent) return;

    // (1) RE-VERIFY first. A candidate recorded for another entity is
    //     tested against THIS one before any new offset is tried, so a
    //     second sighting can always happen (the sweep pointer only moves
    //     forward and would otherwise never revisit an offset).
    for (int i = 0; i < sSrc.nCand; i++) {
        FFBoneCand *c = &sSrc.cand[i];
        if (c->ent == ent) continue;
        uint64_t base = ffbs_srcBase(node, c->path);
        float v[3] = { 0, 0, 0 };
        if (ffbs_triplet(base, c->off, v) && ffbs_headBand(v, feet)) {
            sSrc.path = c->path;
            sSrc.off = c->off;
            snprintf(sSrcStatus, sizeof(sSrcStatus),
                     "src: LATCHED p%d+0x%X (2 entities)", sSrc.path, sSrc.off);
            return;
        }
    }

    // (2) sweep the layout space, 12 offsets per call (~35 s worst case)
    for (int k = 0; k < budget; k++) {
        if (sScanPath > 3) return;
        uint64_t base = ffbs_srcBase(node, sScanPath);
        if (!base) { sScanPath++; sScanOff = 0x10; continue; }
        float v[3] = { 0, 0, 0 };
        if (ffbs_triplet(base, sScanOff, v) && ffbs_headBand(v, feet)) {
            BOOL dup = NO;
            for (int i = 0; i < sSrc.nCand; i++)
                if (sSrc.cand[i].path == sScanPath &&
                    sSrc.cand[i].off == sScanOff &&
                    sSrc.cand[i].ent == ent) dup = YES;
            if (!dup && sSrc.nCand < FFBS_MAX_CAND) {
                sSrc.cand[sSrc.nCand].path = sScanPath;
                sSrc.cand[sSrc.nCand].off = sScanOff;
                sSrc.cand[sSrc.nCand].ent = ent;
                sSrc.nCand++;
            }
        }
        sScanOff += 4;
        if (sScanOff > 0x180) { sScanPath++; sScanOff = 0x10; }
    }
}

// A node in the game's bone cache is either
//   ADMNGLOGIDL (managed object, Transform @ +0x10)  — the dump layout
// or a raw managed Transform. Both are tried; the position has to pass
// the envelope either way, so a wrong guess is dropped, not used.
static BOOL ffbs_nodePos(uint64_t node, const float feet[3], float out[3]) {
    if (!ffbs_ptr(node)) return NO;
    float p[3] = { 0, 0, 0 };

    // 0) the layout the resolver latched (1 read, no guessing)
    if (ffbs_srcPos(node, feet, out)) return YES;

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

    // ---- 4) resolve the layout from behaviour (see #175 block above) ---
    {
        static CFAbsoluteTime sScanAt = 0;
        CFAbsoluteTime nowS = CFAbsoluteTimeGetCurrent();
        if (nowS - sScanAt > 0.50) {
            sScanAt = nowS;
            ffbs_scanBatch(node, sCurEnt, feet, 12);
        }
    }
    if (!sSrc.path) ffbs_probe(node, feet);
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
            if (sSrc.path)
                snprintf(sStatus, sizeof(sStatus),
                         "bones[%d] %s via %s p%d+0x%X",
                         s->source, s->headKey, "resolved", sSrc.path, sSrc.off);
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
            ffbs_scanBatch(s->headNode, ent, feet, 24);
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
            ffbs_scanBatch(nh.headNode, ent, feet, 24);
            snprintf(sStatus, sizeof(sStatus),
                     "bones[1] node-only %s + %s", nh.headKey, sSrcStatus);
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
    return [NSString stringWithUTF8String:sTrsStatus];
}
