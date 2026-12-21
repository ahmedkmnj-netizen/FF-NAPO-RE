#import "FFManaged.h"
#import "FFCore.h"
#import "FFOffsets.h"
#import "FFMemory.h"
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach/vm_prot.h>
#include <stdio.h>
#include <string.h>
#include <math.h>
#include <setjmp.h>
#include <signal.h>
#include <pthread.h>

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

static char  sInjDetail[420] = "";          // #234 script one-shot detail (used by FFMgrStatusString below)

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
    if (sInjDetail[0]) {                     // #234 one-shot script detail
        static char sBuf[1024];
        snprintf(sBuf, sizeof(sBuf), "%s | %s", sStatus, sInjDetail);
        return [NSString stringWithUTF8String:sBuf];
    }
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

// ---- #234: script.json RVA — the game's own get_position_Injected -----
// script.json (dump of THIS binary) lists every compiled method with its
// name and Address (RVA). dlsym cannot reach il2cpp exports on this build
// (#232), but the CODE sits in the main image at a known offset and the
// managed Transform objects we hold are exactly what the icall expects:
//   void get_position_Injected(Transform_o* __this, Vector3* ret,
//                               const MethodInfo* method)
// guarded three ways: (1) the RVA must land inside an EXECUTABLE segment
// of a loaded image before anything is called; (2) a SIGSEGV/SIGBUS/
// SIGILL trampoline (owner-thread checked) turns any fault into a
// disabled source instead of a game crash; (3) m_CachedPtr liveness plus
// finite/range checks on the composed vector. The one-shot detail goes
// into sStatus so the log panel shows exactly what happened.

static void *sInjFn = NULL;
static int   sInjState = 0;        // 0 untried / 1 resolved / -1 dead
static int   sInjCalls = 0;        // attempts so far (trampoline window = 3)
static sigjmp_buf sInjJmp;
static pthread_t  sInjThread;

static void ffmgr_inj_fault(int sig)
{
    if (!pthread_equal(pthread_self(), sInjThread)) {
        /* not our probe thread — restore default and re-raise so the
           original fault keeps its normal behaviour */
        signal(sig, SIG_DFL);
        raise(sig);
        return;
    }
    siglongjmp(sInjJmp, 1);
}

static BOOL ffmgr_in_exec(uint64_t cand, const struct mach_header *mh,
                          uint32_t imgIdx)
{
    if (!mh || mh->magic != MH_MAGIC_64) return NO;
    const struct mach_header_64 *h64 = (const struct mach_header_64 *)mh;
    const uint8_t *lc = (const uint8_t *)(h64 + 1);
    const uint8_t *end = lc + h64->sizeofcmds;
    intptr_t slide = _dyld_get_image_vmaddr_slide(imgIdx);
    for (uint32_t i = 0; i < h64->ncmds &&
         lc + sizeof(struct load_command) <= end; i++) {
        const struct load_command *cmd = (const struct load_command *)lc;
        if (cmd->cmdsize < sizeof(struct load_command) ||
            lc + cmd->cmdsize > end) break;
        if (cmd->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *sg =
                (const struct segment_command_64 *)cmd;
            uint64_t start = sg->vmaddr + (uint64_t)slide;
            if (cand >= start && cand < start + sg->vmsize &&
                (sg->initprot & VM_PROT_EXECUTE)) {
                return YES;
            }
        }
        lc += cmd->cmdsize;
    }
    return NO;
}

/* first executable segment of an image — diagnostics only */
static BOOL ffmgr_first_exec(const struct mach_header *mh, uint32_t imgIdx,
                             uint64_t *outStart, uint64_t *outEnd)
{
    if (!mh || mh->magic != MH_MAGIC_64) return NO;
    const struct mach_header_64 *h64 = (const struct mach_header_64 *)mh;
    const uint8_t *lc = (const uint8_t *)(h64 + 1);
    const uint8_t *end = lc + h64->sizeofcmds;
    intptr_t slide = _dyld_get_image_vmaddr_slide(imgIdx);
    for (uint32_t i = 0; i < h64->ncmds &&
         lc + sizeof(struct load_command) <= end; i++) {
        const struct load_command *cmd = (const struct load_command *)lc;
        if (cmd->cmdsize < sizeof(struct load_command) ||
            lc + cmd->cmdsize > end) break;
        if (cmd->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *sg =
                (const struct segment_command_64 *)cmd;
            uint64_t start = sg->vmaddr + (uint64_t)slide;
            if ((sg->initprot & VM_PROT_EXECUTE) && sg->vmsize) {
                *outStart = start;
                *outEnd = start + sg->vmsize;
                return YES;
            }
        }
        lc += cmd->cmdsize;
    }
    return NO;
}

/* #236: locate addr in an image's segments (any prot) — fail diagnostics */
static BOOL ffmgr_locate(uint64_t addr, const struct mach_header *mh,
                         uint32_t imgIdx, int *segIdx, int *prot,
                         long long *delta)
{
    if (!mh || mh->magic != MH_MAGIC_64) return NO;
    const struct mach_header_64 *h64 = (const struct mach_header_64 *)mh;
    const uint8_t *lc = (const uint8_t *)(h64 + 1);
    const uint8_t *end = lc + h64->sizeofcmds;
    intptr_t slide = _dyld_get_image_vmaddr_slide(imgIdx);
    long long best = -1;
    int bestIdx = -1, bestProt = 0;
    int idx = 0;
    for (uint32_t i = 0; i < h64->ncmds &&
         lc + sizeof(struct load_command) <= end; i++) {
        const struct load_command *cmd = (const struct load_command *)lc;
        if (cmd->cmdsize < sizeof(struct load_command) ||
            lc + cmd->cmdsize > end) break;
        if (cmd->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *sg =
                (const struct segment_command_64 *)cmd;
            uint64_t start = sg->vmaddr + (uint64_t)slide;
            uint64_t e = start + sg->vmsize;
            if (addr >= start && addr < e) {
                *segIdx = idx; *prot = (int)sg->initprot; *delta = 0;
                return YES;
            }
            long long d = (long long)addr - (long long)e;         // below
            if (addr < start) d = (long long)addr - (long long)start; // above
            if (best < 0 || (d < 0 ? -d : d) < (best < 0 ? -best : best)) {
                best = d; bestIdx = idx; bestProt = (int)sg->initprot;
            }
            idx++;
        }
        lc += cmd->cmdsize;
    }
    if (bestIdx >= 0) { *segIdx = bestIdx; *prot = bestProt; *delta = best; return YES; }
    return NO;
}

/* #236: one-shot string hunt — identifies the image that carries the
   il2cpp code (its rodata holds the icall registration name). */
static uint64_t ffmgr_find_str(const char *needle, uint32_t imgIdx,
                               uint64_t *offOut)
{
    const struct mach_header *mh = _dyld_get_image_header(imgIdx);
    if (!mh || mh->magic != MH_MAGIC_64) return 0;
    const struct mach_header_64 *h64 = (const struct mach_header_64 *)mh;
    const uint8_t *lc = (const uint8_t *)(h64 + 1);
    const uint8_t *end = lc + h64->sizeofcmds;
    intptr_t slide = _dyld_get_image_vmaddr_slide(imgIdx);
    size_t len = strlen(needle);
    for (uint32_t i = 0; i < h64->ncmds &&
         lc + sizeof(struct load_command) <= end; i++) {
        const struct load_command *cmd = (const struct load_command *)lc;
        if (cmd->cmdsize < sizeof(struct load_command) ||
            lc + cmd->cmdsize > end) break;
        if (cmd->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *sg =
                (const struct segment_command_64 *)cmd;
            if ((sg->initprot & VM_PROT_READ) && sg->vmsize >= len &&
                sg->vmsize <= 512ULL * 1024 * 1024) {
                const char *p = (const char *)(sg->vmaddr + (uint64_t)slide);
                const char *e = p + sg->vmsize - len;
                for (; p <= e; p++) {
                    if (p[0] == needle[0] && memcmp(p, needle, len) == 0) {
                        *offOut = (uint64_t)p - (uint64_t)mh;
                        return (uint64_t)p;
                    }
                }
            }
        }
        lc += cmd->cmdsize;
    }
    return 0;
}

static BOOL ffmgr_resolve_inj(void)
{
    if (sInjFn) return YES;
    if (sInjState != 0) return NO;
    uint32_t raw = _dyld_image_count();
    uint32_t n = raw > 4096 ? 4096 : raw;   // #236: was 512 — still clamped
    uint64_t rva = FF_SCRIPT_GETPOS_INJ;
    /* dump.cs proves base 0: "RVA: 0x8D99E94 Offset: 0x8D99E94 VA: 0x8D99E94"
       → runtime = image_header + rva (file offset 0 == __TEXT start).
       pass2 (0x100000000 base) removed — premise disproven. */
    for (uint32_t i = 0; i < n; i++) {
        const struct mach_header *mh = _dyld_get_image_header(i);
        if (!mh) continue;
        uint64_t cand = (uint64_t)mh + rva;
        if (!ffmgr_in_exec(cand, mh, i)) continue;
        sInjFn = (void *)cand;
        sInjState = 1;
        uint32_t pro[4] = { 0, 0, 0, 0 };
        memcpy(pro, (const void *)cand, sizeof(pro));  // exec → readable
        const char *nm = _dyld_get_image_name(i);
        const char *bn = nm ? strrchr(nm, '/') : NULL;
        bn = bn ? bn + 1 : (nm ? nm : "?");
        snprintf(sInjDetail, sizeof(sInjDetail),
                 "script: rva=0x%llX ptr=0x%llX img=%u/%u(%s) "
                 "pro=%08x %08x %08x %08x",
                 (unsigned long long)rva, (unsigned long long)cand,
                 i, n, bn, pro[0], pro[1], pro[2], pro[3]);
        return YES;
    }
    /* ---- #236 fail diagnostics: big code images, cand containment,
            icall-name string hunt ---- */
    sInjState = -1;
    {
        /* top exec sizes */
        uint32_t big[3] = { 0xFFFFFFFF, 0xFFFFFFFF, 0xFFFFFFFF };
        uint64_t bigSz[3] = { 0, 0, 0 };
        for (uint32_t i = 0; i < n; i++) {
            const struct mach_header *mh = _dyld_get_image_header(i);
            uint64_t es = 0, ee = 0;
            if (!ffmgr_first_exec(mh, i, &es, &ee)) continue;
            uint64_t sz = ee - es;
            for (int b = 0; b < 3; b++) {
                if (sz > bigSz[b]) {
                    for (int m = 2; m > b; m--) { bigSz[m] = bigSz[m - 1]; big[m] = big[m - 1]; }
                    bigSz[b] = sz; big[b] = i;
                    break;
                }
            }
        }
        char bigs[140] = "";
        size_t off = 0;
        for (int b = 0; b < 3 && off < sizeof(bigs) - 40; b++) {
            if (big[b] == 0xFFFFFFFF) continue;
            const char *nm = _dyld_get_image_name(big[b]);
            const char *bn = nm ? strrchr(nm, '/') : NULL;
            bn = bn ? bn + 1 : (nm ? nm : "?");
            off += (size_t)snprintf(bigs + off, sizeof(bigs) - off,
                                    "%s%u:%s:%lluk",
                                    b ? ";" : "", big[b], bn,
                                    (unsigned long long)(bigSz[b] >> 10));
        }
        /* cand containment inside the biggest code image */
        char loc[96] = "cand@big:-";
        if (big[0] != 0xFFFFFFFF) {
            const struct mach_header *mhB = _dyld_get_image_header(big[0]);
            uint64_t candB = (uint64_t)mhB + rva;
            int si = -1, pr = 0; long long dl = 0;
            if (ffmgr_locate(candB, mhB, big[0], &si, &pr, &dl)) {
                snprintf(loc, sizeof(loc), "cand@big%u:seg%d prot=%d d=%+lld",
                         big[0], si, pr, dl);
            } else {
                snprintf(loc, sizeof(loc), "cand@big%u:noseg", big[0]);
            }
        }
        /* icall-name string hunt in code images (exec >= 4 MB) */
        char strd[96] = "str:-";
        const char *needle = "get_position_Injected";
        int scanned = 0;
        for (uint32_t i = 0; i < n && scanned < 6; i++) {
            const struct mach_header *mh = _dyld_get_image_header(i);
            uint64_t es = 0, ee = 0;
            if (!ffmgr_first_exec(mh, i, &es, &ee) || ee - es < 4ULL * 1024 * 1024)
                continue;
            scanned++;
            uint64_t soff = 0;
            uint64_t s = ffmgr_find_str(needle, i, &soff);
            if (s) {
                const char *nm = _dyld_get_image_name(i);
                const char *bn = nm ? strrchr(nm, '/') : NULL;
                bn = bn ? bn + 1 : (nm ? nm : "?");
                snprintf(strd, sizeof(strd), "str=0x%llX@i%u(%s) off=0x%llX",
                         (unsigned long long)s, i, bn,
                         (unsigned long long)soff);
                break;
            }
        }
        snprintf(sInjDetail, sizeof(sInjDetail),
                 "script: rva=0x%llX raw=%u big=[%s] %s %s",
                 (unsigned long long)rva, raw, bigs, loc, strd);
    }
    return NO;
}

BOOL FFMgrScriptTransformPos(uint64_t transformObj, float out[3])
{
    if (!out || !transformObj) return NO;
    /* #237 TERMINAL FINDING: NAPOESP is an EXTERNAL reader — FFMemory.mm
       attaches with task_for_pid and reads via vm_read_overwrite. The ~678
       dyld images enumerated below are OUR overlay's (WebCore/GeoServices/
       UIKitCore top the exec list), not the game's: script.json's RVA can
       never resolve in this address space, and executing the game's
       get_position_Injected from another task is impossible. Proven across
       #234–236 (no image carries the game's ~200 MB code; the icall string
       is absent). Far heads stay on the measured-carry/track path; feet are
       read fresh from the game. */
    if (sInjState == 0) {
        sInjState = -1;
        snprintf(sInjDetail, sizeof(sInjDetail),
                 "script: n/a external reader (task_for_pid) — in-process call impossible");
    }
    if (sInjState < 0) return NO;
    if (!ffmgr_resolve_inj()) return NO;

    /* liveness: a destroyed Unity object has m_CachedPtr == 0 */
    uint64_t cached = 0;
    if (![[FFMemory shared] read:transformObj + OFF_MANAGED_CACHED_PTR
                              to:&cached size:8]) return NO;
    if (cached < 0x100000000ULL || cached > 0x800000000ULL) return NO;
    if (!FFMgrLooksLikeObject(transformObj)) return NO;

    /* two self-theories — managed (declared signature) first, native
       (m_CachedPtr) as fallback; trampoline while unproven (first 3) */
    uint64_t selves[2] = { transformObj, cached };
    int nSelves = (sInjCalls < 3) ? 2 : 1;
    for (int s = 0; s < nSelves; s++) {
        FFMgrV3 r = { 0.f, 0.f, 0.f };
        int faulted = 0;
        if (sInjCalls < 3) {
            struct sigaction sa, oldv[3];
            memset(&sa, 0, sizeof(sa));
            sa.sa_handler = ffmgr_inj_fault;
            sigemptyset(&sa.sa_mask);
            sa.sa_flags = 0;
            sigaction(SIGSEGV, &sa, &oldv[0]);
            sigaction(SIGBUS, &sa, &oldv[1]);
            sigaction(SIGILL, &sa, &oldv[2]);
            sInjThread = pthread_self();
            if (sigsetjmp(sInjJmp, 1) == 0) {
                typedef void (*inj_fn)(void *self, void *ret, const void *mi);
                ((inj_fn)sInjFn)((void *)selves[s], &r, NULL);
            } else {
                faulted = 1;
            }
            sigaction(SIGSEGV, &oldv[0], NULL);
            sigaction(SIGBUS, &oldv[1], NULL);
            sigaction(SIGILL, &oldv[2], NULL);
            sInjCalls++;
        } else {
            typedef void (*inj_fn)(void *self, void *ret, const void *mi);
            ((inj_fn)sInjFn)((void *)selves[s], &r, NULL);
        }
        if (faulted) {
            snprintf(sInjDetail, sizeof(sInjDetail),
                     "script: FAULT self=%s n=%d",
                     s == 0 ? "managed" : "native", sInjCalls);
            if (s == nSelves - 1) { sInjState = -1; return NO; }
            continue;
        }
        if (!isfinite(r.x) || !isfinite(r.y) || !isfinite(r.z) ||
            fabsf(r.x) > 5000.f || fabsf(r.y) > 5000.f ||
            fabsf(r.z) > 5000.f) {
            if (s == nSelves - 1) {
                snprintf(sInjDetail, sizeof(sInjDetail),
                         "script: bad self=%s v=(%.1f,%.1f,%.1f)",
                         s == 0 ? "managed" : "native", r.x, r.y, r.z);
                return NO;
            }
            continue;
        }
        if (sInjCalls <= 2) {   // one-shot success line (first proven call)
            snprintf(sInjDetail, sizeof(sInjDetail),
                     "script: ok self=%s v=(%.1f,%.1f,%.1f)",
                     s == 0 ? "managed" : "native", r.x, r.y, r.z);
        }
        out[0] = r.x; out[1] = r.y; out[2] = r.z;
        return YES;
    }
    return NO;
}
