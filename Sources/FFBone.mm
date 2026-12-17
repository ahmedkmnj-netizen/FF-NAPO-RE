#include "FFBone.h"
#include "FFOffsets.h"
#include <string.h>
#include <ctype.h>

#ifdef __cplusplus
extern "C" {
#endif

int FFBoneNorm(const char *in, char *out, int outSz) {
    if (!out || outSz <= 1) return 0;
    int n = 0;
    if (in) {
        for (const char *p = in; *p && n < outSz - 1; p++) {
            unsigned char c = (unsigned char)*p;
            if (c >= 'A' && c <= 'Z') c = (unsigned char)(c - 'A' + 'a');
            if ((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9'))
                out[n++] = (char)c;
        }
    }
    out[n] = 0;
    return n;
}

// "ends with" helper on the normalised string.
static int ffEndsWith(const char *s, const char *suf) {
    size_t ls = strlen(s), lf = strlen(suf);
    if (lf > ls) return 0;
    return memcmp(s + (ls - lf), suf, lf) == 0;
}

// Nodes that contain "head" but are NOT the skeleton head.
static int ffHeadBlacklisted(const char *n) {
    static const char *bad[] = {
        "forehead", "bighead", "headbig", "headsign", "headwear",
        "headgear", "headband", "headshot", "headpic", "headicon",
        "headline", "header", "headup", "headlight", "headhud",
        "headname", "headtext", "headmark", "headtag", "headui",
        "headboneattach", "headshape", "headdeco", "headequip"
    };
    for (unsigned i = 0; i < sizeof(bad) / sizeof(bad[0]); i++)
        if (strstr(n, bad[i])) return 1;
    return 0;
}

// "head" followed by a bone-ish suffix only (Head_JNT, Head01, Head_L ...)
static int ffHeadPrefixOK(const char *n) {
    if (memcmp(n, "head", 4) != 0) return 0;
    static const char *suf[] = {
        "", "jnt", "joint", "bone", "b", "l", "r", "m",
        "1", "2", "3", "4", "5", "6", "7", "8", "9",
        "01", "02", "03", "bip", "bip01", "node", "tr"
    };
    const char *rest = n + 4;
    for (unsigned i = 0; i < sizeof(suf) / sizeof(*suf); i++)
        if (strcmp(rest, suf[i]) == 0) return 1;
    return 0;
}

int FFBoneNameIsHead(const char *name) {
    char n[64];
    int len = FFBoneNorm(name, n, sizeof(n));
    if (len < 4 || len > 18) return 0;          // "head" .. "mixamorighead"
    if (!ffEndsWith(n, "head") && !ffHeadPrefixOK(n)) return 0;
    if (ffHeadBlacklisted(n)) return 0;
    return 1;
}

int FFBoneNameIsNeck(const char *name) {
    char n[64];
    int len = FFBoneNorm(name, n, sizeof(n));
    if (len < 4 || len > 16) return 0;
    if (!ffEndsWith(n, "neck")) return 0;
    if (strstr(n, "necklace")) return 0;
    return 1;
}

int FFBoneNameIsChest(const char *name) {
    char n[64];
    int len = FFBoneNorm(name, n, sizeof(n));
    if (len < 4) return 0;
    if (strstr(n, "chest") || strstr(n, "upperchest")) {
        if (strstr(n, "chestbox") || strstr(n, "chestloot") ||
            strstr(n, "chestprop") || strstr(n, "chestvfx")) return 0;
        return 1;
    }
    // spine1/spine2/spine01/spine02 — the Unity chest bone aliases.
    if (strstr(n, "spine1") || strstr(n, "spine2") || strstr(n, "spine3"))
        return 1;
    return 0;
}

int FFBonePoseValid(int pose) {
    return (pose >= 0 && pose < POSE_COUNT);
}

int FFBonePoseIsDown(int pose) {
    switch (pose) {
        case POSE_CROUCHING:
        case POSE_CREEPING:
        case POSE_SITTING:
        case POSE_KNOCKDOWN:
            return 1;
        default:
            return 0;
    }
}

float FFBoneHeadHeightForPose(int pose) {
    switch (pose) {
        case POSE_CROUCHING: return HH_CROUCHING;
        case POSE_CREEPING:  return HH_CREEPING;
        case POSE_SITTING:   return HH_SITTING;
        case POSE_KNOCKDOWN: return HH_KNOCKDOWN;
        default:             return HH_STANDING;
    }
}

float FFBoneChestHeightForPose(int pose) {
    switch (pose) {
        case POSE_CROUCHING: return CH_CROUCHING;
        case POSE_CREEPING:  return CH_CREEPING;
        case POSE_SITTING:   return CH_SITTING;
        case POSE_KNOCKDOWN: return CH_KNOCKDOWN;
        default:             return CH_STANDING;
    }
}

#ifdef __cplusplus
}
#endif
