#import "FFManaged.h"
#import "FFCore.h"
#import "FFOffsets.h"
#import "FFMemory.h"
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <stdio.h>
#include <string.h>
#include <math.h>

// ============================================================
// IL2CPP managed bridge — implementation
// ============================================================
// See FFManaged.h for the why. Everything below is deliberately
// failure-tolerant: at every step a missing export / class / method
// returns NO and the caller keeps its memory-only fallback.

typedef void *(*fn_class_get_method_from_name)(void *klass, const char *name, int argc);

static void *sI2CHandle            = NULL;
static fn_class_get_method_from_name p_get_method = NULL;

static void *sTransformKlass = NULL;
static void *sPlayerKlass    = NULL;
static void *sFacadeKlass    = NULL;

static void *sGetPositionMI      = NULL;   // Transform.get_position()
static void *sSetAimRotMI        = NULL;   // Player.SetAimRotation(Quaternion,bool)
static void *sSetAimAssistMI     = NULL;   // Player.SetEAimAssitMode(EAimAssist)
static void *sCurModeSettingMI   = NULL;   // GameFacade.CurrentGameModeSetting()

static int   sInitState = 0;               // 0 = not tried, 1 = ok, -1 = failed
static char  sStatus[512] = "managed: not initialised";

static void ffmgr_attach(void) {
    // cheap when the thread is already attached; required the first time
    if (p_il2cpp_domain_get && p_il2cpp_thread_attach) {
        void *d = p_il2cpp_domain_get();
        if (d) p_il2cpp_thread_attach(d);
    }
}

static void *ffmgr_handle(void) {
    if (sI2CHandle) return sI2CHandle;
    static const char *kNames[] = { "UnityFramework", "GameAssembly",
                                    "libil2cpp", NULL };
    for (int i = 0; kNames[i]; i++) {
        sI2CHandle = dlopen(kNames[i], RTLD_NOW | RTLD_NOLOAD);
        if (sI2CHandle) return sI2CHandle;
    }
    uint32_t n = _dyld_image_count();
    for (uint32_t i = 0; i < n; i++) {
        const char *nm = _dyld_get_image_name(i);
        if (!nm) continue;
        if (strstr(nm, "UnityFramework") || strstr(nm, "GameAssembly") ||
            strstr(nm, "libil2cpp")) {
            sI2CHandle = (void *)_dyld_get_image_header(i);
            return sI2CHandle;
        }
    }
    return NULL;
}

// Find a class by (namespace, name) across every loaded assembly.
static void *ffmgr_class(const char *ns, const char *name) {
    if (!p_il2cpp_domain_get || !p_il2cpp_domain_get_assemblies ||
        !p_il2cpp_assembly_get_image || !p_il2cpp_class_from_name)
        return NULL;
    void *domain = p_il2cpp_domain_get();
    if (!domain) return NULL;
    uint32_t count = 0;
    void **asms = (void **)p_il2cpp_domain_get_assemblies(domain, &count);
    if (!asms) return NULL;
    for (uint32_t i = 0; i < count; i++) {
        void *img = p_il2cpp_assembly_get_image(asms[i]);
        if (!img) continue;
        void *k = p_il2cpp_class_from_name(img, ns, name);
        if (k) return k;
    }
    return NULL;
}

static void *ffmgr_method(void *klass, const char *name, int argc) {
    if (!klass || !p_get_method) return NULL;
    return p_get_method(klass, name, argc);
}

// Il2CppMethodInfo.methodPointer is the first member of the struct in
// libil2cpp (il2cpp-class-internals.h) for every runtime version that
// ships a metadata v27+ layout — this build is v31.
static void *ffmgr_body(void *methodInfo) {
    if (!methodInfo) return NULL;
    void *p = *(void **)methodInfo;
    return p;
}

BOOL FFMgrLooksLikeObject(uint64_t obj) {
    if (obj < 0x100000000ULL || obj > 0x800000000ULL) return NO;
    uint64_t klass = 0;
    if (![[FFMemory shared] read:obj to:&klass size:8]) return NO;
    return (klass > 0x100000000ULL && klass < 0x800000000ULL);
}

BOOL FFMgrInit(void) {
    if (sInitState == 1) return YES;
    if (sInitState == -1) return NO;
    sInitState = -1;

    ffmgr_handle();
    // The il2cpp exports may be global even when the image handle was
    // not found by name (dylib injected, RTLD_GLOBAL).
    p_get_method = (fn_class_get_method_from_name)dlsym(sI2CHandle ? sI2CHandle : RTLD_DEFAULT,
                                                        "il2cpp_class_get_method_from_name");
    if (!p_get_method)
        p_get_method = (fn_class_get_method_from_name)dlsym(RTLD_DEFAULT,
                                                            "il2cpp_class_get_method_from_name");
    if (!p_get_method) {
        // #232 — MISSING only proves ONE symbol is absent from
        // RTLD_DEFAULT. FFCore resolves the rest through a
        // UnityFramework/GameAssembly handle that this app (il2cpp
        // linked static into the main executable) does not have, so
        // the next build needs the full export inventory — which
        // symbols are reachable globally (1) and which from the main
        // image (2) — before anyone re-tries the managed bridge
        // (Transform.get_position is the only way to a bone's world
        // position while m_CachedPtr@0x10 reads zero).
        static const char *kSym[] = {
            "il2cpp_domain_get", "il2cpp_class_from_name",
            "il2cpp_class_get_method_from_name", "il2cpp_class_get_methods",
            "il2cpp_method_get_name", "il2cpp_class_get_field_from_name",
            "il2cpp_field_get_offset", "il2cpp_thread_attach", NULL };
        char inv[256]; int n = 0;
        const struct mach_header *mh0 = _dyld_get_image_header(0);
        for (int i = 0; kSym[i] && n < (int)sizeof(inv) - 40; i++) {
            int g = dlsym(RTLD_DEFAULT, kSym[i]) != NULL;
            int m = (mh0 && dlsym((void *)mh0, kSym[i]) != NULL);
            n += snprintf(inv + n, sizeof(inv) - n, "%s%s%d%d",
                          i ? " " : "", kSym[i] + 7, g, m);
        }
        snprintf(sStatus, sizeof(sStatus),
                 "managed: get_method MISSING | il2cpp sym[global main]=%s",
                 inv);
        return NO;
    }
    if (!p_il2cpp_class_from_name) {
        snprintf(sStatus, sizeof(sStatus), "managed: il2cpp core not initialised");
        return NO;
    }
    ffmgr_attach();

    sTransformKlass = ffmgr_class("UnityEngine", "Transform");
    sPlayerKlass    = ffmgr_class("COW.GamePlay", "Player");
    sFacadeKlass    = ffmgr_class("COW", "GameFacade");

    if (sTransformKlass) sGetPositionMI = ffmgr_method(sTransformKlass, "get_position", 0);
    if (sPlayerKlass) {
        sSetAimRotMI    = ffmgr_method(sPlayerKlass, "SetAimRotation", 2);
        sSetAimAssistMI = ffmgr_method(sPlayerKlass, "SetEAimAssitMode", 1);
    }
    if (sFacadeKlass) sCurModeSettingMI = ffmgr_method(sFacadeKlass, "CurrentGameModeSetting", 0);

    sInitState = 1;
    snprintf(sStatus, sizeof(sStatus),
             "managed: T=0x%llX P=0x%llX F=0x%llX pos=%d aim=%d assist=%d mode=%d",
             (unsigned long long)(uintptr_t)sTransformKlass,
             (unsigned long long)(uintptr_t)sPlayerKlass,
             (unsigned long long)(uintptr_t)sFacadeKlass,
             sGetPositionMI ? 1 : 0, sSetAimRotMI ? 1 : 0,
             sSetAimAssistMI ? 1 : 0, sCurModeSettingMI ? 1 : 0);
    return sGetPositionMI != NULL;
}

BOOL FFMgrReady(void) { return sGetPositionMI != NULL; }

NSString *FFMgrStatusString(void) {
    return [NSString stringWithUTF8String:sStatus];
}

// ---- Transform -------------------------------------------------------
BOOL FFMgrGetTransformPos(uint64_t transformObj, float out[3]) {
    if (!out || !transformObj) return NO;
    if (!FFMgrInit() || !sGetPositionMI) return NO;
    if (!FFMgrLooksLikeObject(transformObj)) return NO;
    // liveness: a destroyed UnityEngine.Object keeps the managed wrapper
    // but its native m_CachedPtr@0x10 is nulled — calling get_position
    // on it is exactly the case that can raise inside il2cpp.
    uint64_t cached = 0;
    if (![[FFMemory shared] read:transformObj + OFF_MANAGED_CACHED_PTR
                              to:&cached size:8]) return NO;
    if (cached < 0x100000000ULL || cached > 0x800000000ULL) return NO;

    typedef FFMgrV3 (*fn_t)(void *);
    fn_t f = (fn_t)ffmgr_body(sGetPositionMI);
    if (!f) return NO;
    ffmgr_attach();
    FFMgrV3 r = f((void *)transformObj);
    if (!isfinite(r.x) || !isfinite(r.y) || !isfinite(r.z)) return NO;
    if (fabsf(r.x) > 5000.f || fabsf(r.z) > 5000.f) return NO;
    if (r.y < -500.f || r.y > 5000.f) return NO;
    if (r.x == 0.f && r.y == 0.f && r.z == 0.f) return NO;
    out[0] = r.x; out[1] = r.y; out[2] = r.z;
    return YES;
}

// No managed call — raw native read. Kept as the last resort only; the
// native Transform wallet offset is NOT in the metadata (stripped), so
// this walks the documented Unity arm64 candidates and accepts the
// first triplet that a caller-side validator considers sane.
BOOL FFMgrGetTransformPosNative(uint64_t transformObj, float out[3]) {
    if (!out || !transformObj) return NO;
    // IMPORTANT (device log 12:02:09): in this build the object reachable
    // from Entity.m_CachedTransform / a bone node reads m_CachedPtr@+0x10
    // as ZERO, so the old "require a native wallet" gate rejected every
    // valid transform before trying anything. _posOffset (0x58) is the
    // field this codebase already learned at runtime for entity roots, so
    // it is tried FIRST and directly on the object we were given, then on
    // the +0x10 indirection, then on the wider Unity arm64 candidates.
    // Deliberately narrow: only +0x58 (the field this codebase already
    // learned for entity roots). Wide-guessing here would hand the aim an
    // arbitrary plausible float — the geometric scan in FFBoneSolver.mm is
    // the only place allowed to guess, because there a candidate must land
    // in the head-height band of two different entities before it is used.
    static const int kFirst[] = { 0x58 };
    uint64_t bases[2] = { transformObj, 0 };
    uint64_t inner = 0;
    if ([[FFMemory shared] read:transformObj + OFF_MANAGED_CACHED_PTR
                             to:&inner size:8] && inner > 0x100000000ULL &&
        inner < 0x800000000ULL)
        bases[1] = inner;
    for (int b = 0; b < 2; b++) {
        if (!bases[b]) continue;
        for (unsigned i = 0; i < sizeof(kFirst) / sizeof(kFirst[0]); i++) {
            float v[3] = { 0, 0, 0 };
            if (![[FFMemory shared] read:bases[b] + (uint64_t)kFirst[i] to:v size:12]) continue;
            if (!isfinite(v[0]) || !isfinite(v[1]) || !isfinite(v[2])) continue;
            if (fabsf(v[0]) > 5000.f || fabsf(v[2]) > 5000.f) continue;
            if (v[1] < -500.f || v[1] > 5000.f) continue;
            if (v[0] == 0.f && v[1] == 0.f && v[2] == 0.f) continue;
            out[0] = v[0]; out[1] = v[1]; out[2] = v[2];
            return YES;
        }
    }
    return NO;
}

// ---- Player ----------------------------------------------------------
BOOL FFMgrCallSetAimRotation(uint64_t playerObj, const float q[4], BOOL apply) {
    if (!playerObj || !q) return NO;
    FFMgrInit();
    if (!sSetAimRotMI) return NO;
    typedef void (*fn_t)(void *, FFMgrQuat, bool);
    fn_t f = (fn_t)ffmgr_body(sSetAimRotMI);
    if (!f) return NO;
    FFMgrQuat qq = { q[0], q[1], q[2], q[3] };
    ffmgr_attach();
    f((void *)playerObj, qq, apply ? true : false);
    return YES;
}

BOOL FFMgrCallSetAimAssistMode(uint64_t playerObj, int mode) {
    if (!playerObj) return NO;
    FFMgrInit();
    if (!sSetAimAssistMI) return NO;
    typedef void (*fn_t)(void *, int);
    fn_t f = (fn_t)ffmgr_body(sSetAimAssistMI);
    if (!f) return NO;
    ffmgr_attach();
    f((void *)playerObj, mode);
    return YES;
}

uint64_t FFMgrCurrentGameModeSetting(void) {
    FFMgrInit();
    if (!sCurModeSettingMI) return 0;
    typedef void *(*fn_t)(void);
    fn_t f = (fn_t)ffmgr_body(sCurModeSettingMI);
    if (!f) return 0;
    ffmgr_attach();
    return (uint64_t)(uintptr_t)f();
}
