#import "FFGame.h"
#import <UIKit/UIKit.h>
#import "FFCore.h"
#import "FFMemory.h"
#import "FFOffsets.h"
#import "FFBone.h"
#import "FFGameReader.h"
#include <math.h>
#include <string.h>

// Decode a ReplicationData element by EReplicationInfoGroup (dump.cs 497248):
// 0=INT8 1=UINT8 2=INT16 3=UINT16 4=INT32 5=UINT32 6=BOOL 7=FLOAT32 8=UINT64 9=INT64
static int32_t FFRepI(FFMemory *mem, uint64_t elem) {
    if (!elem || elem < 0x100000000ULL || elem >= 0x800000000ULL) return 0;
    int32_t g = 0; uint64_t v = 0;
    [mem read:elem + OFF_REPL_DATA_GROUP to:&g size:4];
    [mem read:elem + OFF_REPL_DATA_VALUE to:&v size:8];
    switch (g) {
        case 0: return (int32_t)(int8_t)(v & 0xFF);
        case 1: return (int32_t)(uint8_t)(v & 0xFF);
        case 2: return (int32_t)(int16_t)(v & 0xFFFF);
        case 3: return (int32_t)(uint16_t)(v & 0xFFFF);
        case 4: return (int32_t)(v & 0xFFFFFFFF);
        case 5: return (int32_t)(v & 0xFFFFFFFF);
        case 6: return (v & 1) ? 1 : 0;
        case 7: { float f = 0; memcpy(&f, &v, 4); return (int32_t)(f + 0.5f); }
        default: return (int32_t)(v & 0xFFFFFFFF);
    }
}

@implementation FFPlayer
// #109: placeholder / class-style strings are NOT real nicknames — reject
// them from the primary read and the alt scan (mirrors FFGameReader).
static BOOL FFNameFake(NSString *s) {
    if (!s.length) return NO;
    if ([s caseInsensitiveCompare:@"PlayerNetwork"] == NSOrderedSame) return YES;
    if ([s caseInsensitiveCompare:@"Player"] == NSOrderedSame) return YES;
    if ([s rangeOfString:@"Training"
                 options:NSCaseInsensitiveSearch].location != NSNotFound) return YES;
    if ([s rangeOfString:@"Player_"].location != NSNotFound) return YES;
    return NO;
}

- (void)updateFromAddress:(uint64_t)addr {
    self.address = addr;
    self.hpVarIdx = -1;          // #100: which PRI var held HP (found below)
    self.priPool = 0; self.priItems = 0;
    if (addr == 0) { self.alive = NO; return; }
    FFMemory *mem = [FFMemory shared];

    // Name — #110: BaseProfileInfo.NickName (0x2930→0x28) is the
    // server-synced account nickname the nametag shows; remote players'
    // OriginalNickName@0x510 reads 1-char junk ("_", ":", "Q" — nameDiag
    // pinned it). 0x510 stays as fallback (it works for LOCAL).
    NSString *name = nil;
    // #112: roster nickname FIRST — UIBaseScene.Instance nameplate dict
    // → PlayerData.nickname@0x38, linked by the HMGPJFPFGNN key at
    // Player+0x480. profile@0x2930 is unpopulated on remotes (nameDiag
    // `prof=.`) and every direct string field probes 1-char junk.
    name = FFRosterNameForEntity(addr);
    static BOOL sEKDone = NO;   // #120: one-shot entity-vs-roster key diag
    if (!sEKDone) {
        NSString *kd = FFRosterKeyDiag(addr);
        if (kd) {
            sEKDone = YES;
            NSString *line = [NSString stringWithFormat:@"rosterKey: %@", kd];
            void (^h)(NSString *) = [FFGameReader shared].logHandler;
            if (h) h(line); else NSLog(@"[FF] %@", line);
        }
    }
    if (FFNameFake(name) || name.length < 2 || name.length > 24) name = nil;
    uint64_t prof = 0, pn = 0;
    if (!name && [mem read:addr + OFF_PLAYER_PROFILE to:&prof size:8] &&
        prof > 0x100000000ULL && prof < 0x800000000ULL &&
        [mem read:prof + OFF_PROFILE_NICK to:&pn size:8] &&
        pn > 0x100000000ULL && pn < 0x800000000ULL)
        name = [mem readIL2CPPString:pn];
    if (FFNameFake(name) || name.length < 2 || name.length > 24) name = nil;
    // #112: addr+0x10 is Object.m_CachedPtr (NATIVE — nameDiag go=(nonm)
    // proved its bytes never hold m_GameObject). Player's OWN GameObject
    // fields are dump-verified: EEFMMCLGEPM@0x328, EMOINDFBEDA@0x358,
    // JIGBACJPILF@0x380. Prefab-style names (contain "_") rejected.
    if (!name) {
        static const int goOffs[3] = {0x328, 0x358, 0x380};
        for (int g = 0; g < 3 && !name; g++) {
            uint64_t go = 0;
            if (![mem read:addr + (uint64_t)goOffs[g] to:&go size:8] ||
                go < 0x100000000ULL || go > 0x800000000ULL) continue;
            static const int nmOffs[9] = {0x40, 0x48, 0x50, 0x58, 0x60,
                                         0x68, 0x70, 0x78, 0x80};
            for (int i = 0; i < 9 && !name; i++) {
                uint64_t sp = 0;
                if (![mem read:go + (uint64_t)nmOffs[i] to:&sp size:8] ||
                    sp < 0x100000000ULL || sp > 0x800000000ULL) continue;
                NSString *gs = [mem readIL2CPPString:sp];
                if (gs.length >= 2 && gs.length <= 24 && !FFNameFake(gs) &&
                    [gs rangeOfString:@"_"].location == NSNotFound)
                    name = gs;
            }
        }
    }
    if (!name) {
        uint64_t namePtr = 0;
        if ([mem readPtr:addr + OFF_PLAYER_NAME to:&namePtr] && namePtr)
            name = [mem readIL2CPPString:namePtr];
        // #109: "PlayerNetwork"/"Player"/class-style at 0x510 are
        // placeholders — fall through to the alt offsets.
        if (FFNameFake(name)) name = nil;
    }
    if (name.length < 2) {
        static const int altOffs[4] = {0x508, 0x598, 0x4D8, 0x4E0};
        NSString *best = nil;
        int bestOff = 0;
        for (int i = 0; i < 4; i++) {
            uint64_t p = 0;
            if (![mem readPtr:addr + (uint64_t)altOffs[i] to:&p] || !p) continue;
            if (p < 0x100000000ULL || p > 0x800000000ULL) continue;
            NSString *s = [mem readIL2CPPString:p];
            if (s.length < 2 || s.length > 20) continue;
            if (FFNameFake(s)) continue;   // #109 junk ≠ nick
            if ([s rangeOfString:@"_"].location != NSNotFound) continue;
            if ([s hasPrefix:@"TXT"] || [s hasPrefix:@"UI"] || [s hasPrefix:@"txt"]) continue;
            if (!best || s.length > best.length) { best = s; bestOff = altOffs[i]; }
        }
        if (best) {
            static BOOL sNameTryLogged = NO;
            if (!sNameTryLogged) {
                sNameTryLogged = YES;
                NSString *c[5]; int co[5] = {0x510, 0x508, 0x598, 0x4D8, 0x4E0};
                for (int i = 0; i < 5; i++) {
                    uint64_t p = 0; c[i] = @"-";
                    if ([mem readPtr:addr + (uint64_t)co[i] to:&p] && p > 0x100000000ULL)
                        c[i] = [mem readIL2CPPString:p] ?: @"(nil)";
                }
                NSString *line = [NSString stringWithFormat:
                    @"nameTry: 510=%@ 508=%@ 598=%@ 4D8=%@ 4E0=%@ → off0x%X",
                    c[0], c[1], c[2], c[3], c[4], bestOff];
                void (^h)(NSString *) = [FFGameReader shared].logHandler;
                if (h) h(line); else NSLog(@"[FF] %@", line);
            }
            name = best;
        }
    }
    // #110: final junk guard — 1-char strings ("_", ":", "Q") are never
    // displayable nicknames; blank beats wrong.
    if (name.length < 2 || name.length > 24) name = nil;
    self.name = name;

    int32_t team = 0;
    [mem read:addr + OFF_PLAYER_TEAM to:&team size:4];
    self.team = team;

    // HP — PRIMARY: PRI pool (set_CurHP @file0x565e718: w2=0x17=23, mask
    // 0xffff → var23 UINT16 hp; dump 23:g3=UINT16 confirms; max=var24).
    // FALLBACK: PlayerAttributes 0xE4/0xE8 (reads 0 in lobby).
    int32_t hp = 0, maxHp = 0;
    BOOL hpFromPool = NO;
    uint64_t pool = 0, items = 0;
    [mem read:addr + OFF_PRI_POOL to:&pool size:8];
    if (pool > 0x100000000ULL && pool < 0x800000000ULL)
        [mem read:pool + OFF_PRI_ITEMS to:&items size:8];
    if (items > 0x100000000ULL && items < 0x800000000ULL) {
        int32_t alen = 0;
        [mem read:items + 0x18 to:&alen size:4];
        if (alen >= 140 && alen <= 300) {
            // #96: varID0/1 = Fl0rk get_CurHP/get_MaxHP (dump shows
            // 0:g3=200 1:g3=200 = FF full HP200/200, drops on damage).
            // The old 23-first order picked constant-100 stats → always-full
            // bars. var0/1 first, old candidates as fallback.
            self.priPool = pool; self.priItems = items;   // #100 frame-refresh cache
            // 2026-12-18: PRI_VAR_HP/MAXHP are now 0/1 (log-proven), the
            // legacy duplicate index is kept only as the last resort.
            static const int hpIdx[6]  = {PRI_VAR_HP, 113, 136, 112, 50, 23};
            static const int maxIdx[7] = {PRI_VAR_MAXHP, 1, 112, 113, 137, 138, 52};
            for (int i = 0; i < 6 && hp == 0; i++) {
                if (hpIdx[i] >= alen) continue;
                uint64_t e = 0;
                [mem read:items + 0x20 + (uint64_t)hpIdx[i] * 8 to:&e size:8];
                int32_t v = FFRepI(mem, e);
                if (v >= 1 && v <= 20000) { hp = v; self.hpVarIdx = hpIdx[i]; }
            }
            for (int i = 0; i < 7 && maxHp == 0; i++) {
                if (maxIdx[i] >= alen) continue;
                uint64_t e = 0;
                [mem read:items + 0x20 + (uint64_t)maxIdx[i] * 8 to:&e size:8];
                int32_t v = FFRepI(mem, e);
                if (v >= hp && v <= 20000) maxHp = v;
            }
            if (hp >= 1 && hp <= 20000) {
                if (maxHp < hp) maxHp = hp;   // max not replicated → assume full
                hpFromPool = YES;
            }
        }
    }
    if (!hpFromPool) {
        // Fallback: PlayerAttributes* @+0x7E8 → hp int@0xE4, maxHp uint@0xE8
        uint64_t attr = 0;
        [mem readPtr:addr + OFF_PLAYER_ATTR to:&attr];
        hp = 0; maxHp = 0;
        if (attr > 0x100000000ULL && attr < 0x800000000ULL) {
            [mem read:attr + OFF_HP_CURRENT to:&hp size:4];
            uint32_t m = 0;
            [mem read:attr + OFF_HP_MAX to:&m size:4];
            maxHp = (int32_t)m;
            if (hp < 0 || hp > 20000 || maxHp < 1 || maxHp > 20000 ||
                hp > maxHp + 500) {
                hp = 0; maxHp = 0;
            }
        }
    }
    self.hp = hp;
    self.maxHp = maxHp;
    // Unknown hp (no pool / no attr read: hp=0,max=0) ≠ dead — training
    // targets and pool-less entities would all vanish (run79 dead=1 on
    // every w=1 world-accept). Dead only when a pool reports hp<=0.
    self.alive = (hp > 0) || (maxHp <= 0);

    // Recycled entity (Entity.m_Recycle @0x28) → treat as dead/gone
    uint8_t recycle = 0;
    [mem readU8:addr + OFF_ENTITY_RECYCLE to:&recycle];
    if (recycle) self.alive = NO;

    uint8_t flags = 0;
    [mem readU8:addr + OFF_PLAYER_IS_BOT to:&flags];
    self.visible = (flags == 0);
    // Knockdown is a pose (EPhysXPose), not IsKnockedDownBleed @0x13C8.
    // FFGameReader replaces this neutral default with poseFor:.
    self.knocked = NO;

    // Positions are filled by FFGameReader (chain:
    // Entity.m_CachedTransform@0x58 → m_CachedPtr@0x10 → native → calibrated offset).
}
@end

@implementation FFGame {
    void *_matchKlass;
    void *_playerKlass;
    void *_localKlass;
    CGSize _screen;
}

+ (instancetype)shared {
    static FFGame *inst;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ inst = [self new]; });
    return inst;
}

- (instancetype)init {
    if (self = [super init]) {
        _screen = [UIScreen mainScreen].bounds.size;
        _players = @[];
    }
    return self;
}

// ============================================================
// RESOLVE: tìm class + static fields qua IL2CPP API
// ============================================================
- (BOOL)resolve {
    if (!FFIl2CppInit()) return NO;
    
    // Find key classes
    _matchKlass = FFClassByName("MatchGame");
    _playerKlass = FFClassByName("Player");
    _localKlass = FFClassByName("EMKJHAJNPDH");  // obfuscated LocalPlayer class
    
    if (!_matchKlass) {
        // Try alternative names
        _matchKlass = FFClassByName("GameManager");
    }
    
    NSLog(@"[FFGame] MatchGame: %p, Player: %p, Local: %p",
          _matchKlass, _playerKlass, _localKlass);
    
    // Resolve static field → match instance
    if (_matchKlass) {
        _matchInstance = FFGetStaticField(_matchKlass, "m_Match");
        if (!_matchInstance)
            _matchInstance = FFGetStaticField(_matchKlass, "instance");
        if (!_matchInstance)
            _matchInstance = FFGetStaticField(_matchKlass, "Instance");
    }
    
    // Resolve local player from static field
    if (_localKlass) {
        _localPlayer = FFGetStaticField(_localKlass, "PDBGEOANOEP");
        if (!_localPlayer)
            _localPlayer = FFGetStaticField(_localKlass, "localPlayer");
    }
    
    NSLog(@"[FFGame] match=%llx local=%llx", _matchInstance, _localPlayer);
    
    return _matchInstance != 0;
}

// ============================================================
// UPDATE: đọc players mỗi frame
// ============================================================
- (void)update {
    if (!_matchInstance) return;
    
    NSMutableArray *result = [NSMutableArray array];
    
    // Get entity dictionary from match (Dictionary<uint, ReplicationEntity>)
    // layout: entries ptr @ dict+0x18, count @ dict+0x20 (header 0x10)
    uint64_t dict = FFRead64(_matchInstance + OFF_ENTITY_DICT);
    if (!dict) return;
    
    int count = (int)FFRead32(dict + 0x20);
    uint64_t items = FFRead64(dict + 0x18);
    
    if (!items || count <= 0 || count > 128) {
        // Try List layout (legacy fallback)
        count = (int)FFRead32(dict + OFF_LIST_COUNT);
        items = FFRead64(dict + OFF_LIST_ITEMS);
        if (!items || count <= 0 || count > 128) return;
    }
    
    for (int i = 0; i < count; i++) {
        uint64_t entity = FFRead64(items + OFF_ARRAY_DATA + i * 8);
        if (!entity) continue;
        
        // Entity → Player object
        uint64_t player = FFRead64(entity + 0x10);  // typical wrapper offset
        if (!player) player = entity;  // maybe direct
        
        FFPlayer *p = [FFPlayer new];
        p.address = player;
        p.index = i;
        
        // Read name
        uint64_t namePtr = FFRead64(player + OFF_PLAYER_NAME);
        p.name = FFReadString(namePtr) ?: @"?";
        
        // Read team
        p.team = (int)FFRead32(player + OFF_PLAYER_TEAM);
        
        // ---- HP (2026-12-18) -------------------------------------------
        // PlayerAttributes (@0x7E8 → hp@0xE4 / maxHp@0xE8) is the value
        // the game's own HUD draws. The old code read a "RepData" pointer
        // at the legacy zero-offset read (= 0x00!) and then indexed it with the attribute
        // offsets — i.e. it dereferenced the Player object itself and
        // reported nonsense HP. The replication-var path (tolerant of
        // remote players with no attributes) lives in FFGameReader.
        {
            int32_t hp = 0;
            uint32_t mhp = 0;
            uint64_t attr = FFRead64(player + OFF_PLAYER_ATTR);
            if (attr > 0x100000000ULL && attr < 0x800000000ULL) {
                hp = (int32_t)FFRead32(attr + OFF_HP_CURRENT);
                mhp = FFRead32(attr + OFF_HP_MAX);
            }
            if (hp < 0 || hp > 20000 || mhp < 1 || mhp > 20000 || hp > (int32_t)mhp) {
                hp = 0; mhp = 0;
            }
            p.hp = hp;
            p.maxHp = (int32_t)mhp;
            p.alive = (hp > 0) || (mhp == 0);
        }

        // ---- posture (2026-12-18) --------------------------------------
        // 0x13C8 is IsKnockedDownBleed (bleeding out), NOT "prone". The
        // stance comes from the physx pose enum.
        {
            // #196 — THE STANCE BUG. The raw field (OFF_PLAYER_POSE) reads
            // 0 for EVERY remote avatar in this build, and 0 is a VALID
            // pose (STANDING) — so this 2 Hz rescan was silently resetting
            // the shadow-derived crouch/prone/knockdown stance back to
            // "standing" twice every second. Result: `tgtHeadH` pinned to
            // the standing constant and the crosshair sat 20–90 cm above a
            // crawling or crouching enemy. `poseFor:` already knows the
            // truth (PlayerNetwork.m_ShadowState@0x2908 → pose@+0x80), so
            // ask it instead of reading the dead field by hand.
            int pose = -1;
            if (player > 0x100000000ULL && player < 0x800000000ULL)
                pose = [[FFGameReader shared] poseFor:player];
            p.pose = FFBonePoseValid(pose) ? pose : -1;
            // 2026-12-18: the pose enum reads 0 (STANDING) for every
            // remote avatar in this build, so the MEASURED stance from the
            // live skeleton (refreshHeadFor) must survive this 2 Hz rescan
            // instead of being overwritten with "standing" every scan.
            if (!p.headBoneOK)
                p.stanceDown = (p.pose >= 0) ? (FFBonePoseIsDown(p.pose) ? YES : NO) : NO;
            p.knocked = (p.pose == POSE_KNOCKDOWN);
            p.charDead = (!p.alive || p.knocked);
            // #191: do NOT clobber a MEASURED head height. This rescan
            // runs at 2 Hz and used to overwrite the real 1.2–1.5 m head
            // (Player+0x710) with the 1.62 m pose constant every time,
            // which is why the aim log kept reporting `tgtHeadH=1.62`
            // while `src=headPos` was already the live head.
            if (!p.headBoneOK)
                p.headHeight = FFBoneHeadHeightForPose(p.pose);
            if (!p.alive) p.hp = 0;
        }

        // ---- positions --------------------------------------------------
        // worldPos / headPos / chestPos are filled by FFGameReader from
        // Entity.m_CachedTransform + the live skeleton; the old code read
        // Player+0x6D0 (a bool in this build) as a "head node" and then
        // two legacy transform offsets, so headPos was never the head.
        //
        // Distance to the local avatar, when both are known.
        if (_localPlayer) {
            _localTeam = (int)FFRead32(_localPlayer + OFF_PLAYER_TEAM);
        }

        float dx = p.worldPos.x - _localPos.x;
        float dy = p.worldPos.y - _localPos.y;
        float dz = p.worldPos.z - _localPos.z;
        p.distance = sqrtf(dx*dx + dy*dy + dz*dz);
        
        // Project to screen
        p.headScreen = [self worldToScreen:p.headPos];
        p.feetScreen = [self worldToScreen:p.worldPos];
        p.center = CGPointMake((p.headScreen.x + p.feetScreen.x) / 2,
                               (p.headScreen.y + p.feetScreen.y) / 2);
        p.screenHeight = fabs(p.headScreen.y - p.feetScreen.y);
        
        [result addObject:p];
    }
    
    self.players = result;
}

// ============================================================
// WORLD → SCREEN (view matrix projection)
// ============================================================
- (CGPoint)worldToScreen:(FFVector3)pos {
    // Read view matrix from camera
    // For now, use simple projection (placeholder — needs camera matrix)
    float clipX = pos.x * _viewMatrix.m[0][0] + pos.y * _viewMatrix.m[0][1] +
                  pos.z * _viewMatrix.m[0][2] + _viewMatrix.m[0][3];
    float clipY = pos.x * _viewMatrix.m[1][0] + pos.y * _viewMatrix.m[1][1] +
                  pos.z * _viewMatrix.m[1][2] + _viewMatrix.m[1][3];
    float clipW = pos.x * _viewMatrix.m[3][0] + pos.y * _viewMatrix.m[3][1] +
                  pos.z * _viewMatrix.m[3][2] + _viewMatrix.m[3][3];
    
    if (clipW < 0.001f) return CGPointMake(-1, -1);
    
    float ndcX = clipX / clipW;
    float ndcY = clipY / clipW;
    
    return CGPointMake((ndcX + 1.0f) * 0.5f * _screen.width,
                       (1.0f - ndcY) * 0.5f * _screen.height);
}

@end
