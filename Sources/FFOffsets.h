#pragma once
#include <stdint.h>

// ============================================================
// GAME OFFSETS — Free Fire v1.135.2 iOS
// Source: dump.cs (Il2CppDumper, metadata v31.1) — RE-AUDITED
// 2026-12-18 against the dump that ships in dump.7z (dump.cs +
// script.json). Every value below carries the exact class/field it
// resolves to in that dump; anything the dump could NOT confirm is
// marked UNVERIFIED with the probe that validates it at runtime.
// ============================================================
// AUDIT RESULT (see docs/OFFSET_AUDIT_2026-12-18.md):
//   correct as-is : 46 offsets
//   WRONG (fixed) : OFF_BONE_HEAD / CHEST / BODY / NECK  (all four were
//                   plain C# fields — bool/EAimAssist/HashSet — NOT
//                   ITransformNode; every bone read returned garbage)
//   re-owned      : OFF_PLAYER_PROFILE (0x2930 lives on PlayerNetwork,
//                   the runtime subclass — value unchanged, owner fixed)
//   new           : bone dictionary @Entity+0x48 (the real head source),
//                   physx pose @PlayerNetwork+0x2A58 (stance),
//                   AvatarPropManager head node, focal helpers.

// --- Fixed IL2CPP offsets (unchanged) ---
#define OFF_STRING_LENGTH               0x10
#define OFF_STRING_CHARS                0x14
#define OFF_LIST_ITEMS                  0x10    // List<T>._items
#define OFF_LIST_COUNT                  0x18    // List<T>._size
#define OFF_ARRAY_LENGTH                0x18    // Il2CppArray.max_length
#define OFF_ARRAY_DATA                  0x20    // Il2CppArray.data
#define OFF_KLASS_STATIC_FIELDS         0xB8    // Il2CppClass.static_fields
#define OFF_OBJECT_KLASS                0x0
#define OFF_FIELDS_START                0x10

// ============================================================
// Dictionary<TKey,TValue> — CORRECTED 2026-12-18 against the
// mscorlib in THIS dump (dump.cs, "public class Dictionary<TKey,
// TValue> // TypeDefIndex: 41353", line ~2006284). Field order is
//
//   _buckets  _entries  _count  _freeList  _freeCount  _version
//   _comparer _keys     _values _syncRoot
//
// → with the 0x10 IL2CPP object header:
//   0x10 _buckets   int[]
//   0x18 _entries   Entry<TKey,TValue>[]     ← the ONLY real array
//   0x20 _count     int
//   0x24 _freeList  0x28 _freeCount  0x2C _version  0x30 _comparer
//   0x38 _keys      Dictionary.KeyCollection   ← an OBJECT, not an array
//   0x40 _values    Dictionary.ValueCollection ← an OBJECT, not an array
//
// The previous table read _keys/_values as if they were the key/value
// arrays (`keys[i]`), which is wrong twice over: those fields hold
// KeyCollection/ValueCollection instances (each of which only stores
// `_dictionary` at +0x10) and they are lazily created — usually NULL
// until game code asks for .Keys/.Values. Every dictionary walk built
// on them silently found nothing (that is why the bone dictionary
// never produced a head node and the head always fell back to the pose
// height table).
//
// Walk the ENTRY ARRAY instead: same shape for every dictionary whose
// key and value are 8-byte aligned references — value at +0x10,
// stride 0x18 (Dictionary<uint,X>, Dictionary<string,X>).
// ============================================================
#define OFF_DICT_ENTRIES                0x18    // Dictionary._entries (Entry[])
#define OFF_DICT_COUNT                  0x20    // Dictionary._count
#define OFF_DICT_KEYS                   0x38    // Dictionary._keys   (KeyCollection OBJECT — do not index)
#define OFF_DICT_VALUES                 0x40    // Dictionary._values (ValueCollection OBJECT — do not index)
// Entry<TKey,TValue> = { int hashCode@0x00; int next@0x04; TKey key@0x08; TValue value@... }
#define OFF_DICT_ENTRY_KEY              0x08    // offset of key inside an Entry
#define OFF_DICT_ENTRY_VALUE            0x10    // value offset when key is a 4/8-byte scalar (uint, string, ref)
#define OFF_DICT_ENTRY_STRIDE           0x18    // Entry<uint,X> / Entry<string,X> / Entry<ref,X>
#define OFF_DICT_ENTRY_VALUE_KEY24      0x20    // value offset when key is a 0x18-byte struct
#define OFF_DICT_ENTRY_STRIDE_KEY24     0x28    // Entry<HMGPJFPFGNN,X> — 4+4+0x18+8, 8-byte aligned

// HMGPJFPFGNN (the roster/entity id struct) is 0x18 bytes:
//   uint@0x00 uint@0x04 byte@0x08 byte@0x09 pad ulong@0x10  (both
//   remaining "fields" at 0x00/0x18 in the dump are STATIC).
// Proof from the same dump: COW.PlayerData.id@0x10 is this struct and
// the next instance field (userId) is at PlayerData+0x28 → 0x18 bytes.
// Reading 0x28 bytes here (the old "40-byte key") pulled the following
// 0x10 bytes of a DIFFERENT object layout into every comparison, so an
// entity key could never equal a roster key byte-for-byte.
#define OFF_ROSTER_KEY_SIZE             0x18

// --- Match / Game State ---
#define OFF_CURRENT_MATCH               0x90    // MatchGame.m_Match (HGLGCJPLLHH*)
#define OFF_ENTITY_DICT                 0xC8    // MatchGame.m_ReplicationEntitis
#define OFF_MATCH_LREPLICATION          0xD0    // MatchGame.m_LReplicationEntitis
#define OFF_LOCAL_PLAYER                0x00    // resolved by name, not by offset
#define OFF_MATCHGAME_CURRENT           0x8     // GameFacade static CurrentMatchGame
#define OFF_UIMODELMATCH_STATIC         0x320   // GameFacade.m_UIModelMatch

// --- Player class fields (dump v1.135.2, Player @line 1336190) ---
#define OFF_PLAYER_NAME                 0x510   // Player.OriginalNickName (string)
#define OFF_PLAYER_PROFILE              0x2930  // PlayerNetwork.HGIMJIOODHC (BaseProfileInfo*)
                                                //   owner = PlayerNetwork : Player (runtime type)
#define OFF_PROFILE_NICK                0x28    // BaseProfileInfo.NickName (string)
#define OFF_PROFILE_REGION              0x18    // BaseProfileInfo.Region (string)
#define OFF_PLAYER_TEAM                 0x4AC   // Player.TeamModeID (uint)
#define OFF_PLAYER_TEAM_COLOR           0x898   // Player.TeamColorStr (string)
#define OFF_PLAYER_SPEED                0x5D8   // Player.Speed (float)
#define OFF_PLAYER_IS_BOT               0x518   // Player.IsClientBot (bool)
#define OFF_PLAYER_ATTR                 0x7E8   // Player.PPDMHPONIEF (PlayerAttributes*)
#define OFF_PLAYER_CAMERA_TRANSFORM     0x460   // Player.MainCameraTransform (Transform*)
#define OFF_ROSTER_KEY                  0x480   // Player.JDDGEGLJPPD (HMGPJFPFGNN)

// --- Death / knockdown flags ---
// 0x13C8 is Player.IsKnockedDownBleed — the BLEEDING-OUT flag, NOT a
// prone/crouch indicator. Using it as "prone" was why a standing
// bleeding enemy drew as prone and a prone enemy that was not bleeding
// drew as standing. Stance now comes from the physx pose below.
#define OFF_PLAYER_IS_KNOCKED_BLEED     0x13C8  // Player.IsKnockedDownBleed (bool)
#define OFF_PLAYER_FROZEN_KNOCKDOWN     0xE8    // Player.IsFrozenKnockDown (bool)

// --- PhysX pose (STANCE) — dump v1.135.2 ---
// PlayerNetwork.NIMGKMOJNMB @0x2A54 is Player.FMMPPDGAMIJ (movement
// state) and PlayerNetwork.DHPGHCHDMGA @0x2A58 is JKLBHBEFFAI — the
// enum that literally enumerates EPHYSXPOSE_STANDING/CROUCHING/
// CREEPING/KNOCKDOWN/SITTING. Both are read with a range gate
// (0..21 / 0..38) so a wrong field can never fake a stance.
#define OFF_PLAYER_MOVESTATE            0x2A54  // PlayerNetwork.NIMGKMOJNMB (FMMPPDGAMIJ)
#define OFF_PLAYER_POSE                 0x2A58  // PlayerNetwork.DHPGHCHDMGA (JKLBHBEFFAI)
#define OFF_PLAYER_PREKNOCK_POSE        0x2938  // PlayerNetwork.PreKnockDownState
#define OFF_PLAYER_FLIGHT_POSE          0x24A4  // Player.FlightMonoPose (JKLBHBEFFAI)
// 2026-12-18 — THE replicated posture. PlayerNetwork.m_ShadowState@0x2908
// points at PlayerNetwork.FNIOKOCMLBN : ShadowStateBase, the state the game
// actually renders remote avatars from (dump, 0x24..0xB8):
//   NKJJDGNCAMB@0x24 Vector3, ANAIGJIFOAK@0x30 Vector3,
//   NAOHCOCPGBI@0x3C Quaternion, EENNOFPPBCF@0x4C Quaternion,
//   BMBGKBKAGEL@0x5C / ANGAOLADDGK@0x6C Quaternion,
//   HHDLLIIBKFA@0x7C Player.FMMPPDGAMIJ (movement state),
//   IJICOAMBKOM@0x80 JKLBHBEFFAI          (POSE — STANDING..SITTING…)
// 0x2A58 (PlayerNetwork.DHPGHCHDMGA) reads 0 for every remote avatar, which
// is why the stance — and therefore the aim height — never changed.
#define OFF_PLAYER_SHADOW_STATE         0x2908
#define OFF_SHADOW_POSE                 0x80    // FNIOKOCMLBN.IJICOAMBKOM
#define OFF_SHADOW_MOVE                 0x7C    // FNIOKOCMLBN.HHDLLIIBKFA
#define OFF_SHADOW_POS                  0x24    // FNIOKOCMLBN.NKJJDGNCAMB
#define POSE_STANDING                   0
#define POSE_CROUCHING                  1
// #220 — EPHYSXPOSE_DASHING = 2 (dump.cs: STANDING 0 / CROUCHING 1 /
// DASHING 2 / CREEPING 3 …). The build-219 log ran DASHING bodies all
// match (`boneMapDiag … pose=2`) and the table answered with the
// STANDING 1.34 — the hand-off measures running heads at dy 1.28–1.30,
// so a sprinting enemy got a 4–6 cm high point on top of everything
// else that was wrong. Measured values (FFBoneLearnHeadHeight) still
// override this as soon as one clean read arrives.
#define POSE_DASHING                    2
#define POSE_CREEPING                   3
#define POSE_KNOCKDOWN                  8
#define POSE_SITTING                    14
#define POSE_COUNT                      39

// --- BONES: the REAL source (dump-verified) ---
// Entity.m_cachedTransformNodeDic @0x48 is
//     Dictionary<string, ITransformNode>
// i.e. every entity carries its own bone-name → node map, populated by
// the avatar system (the same map the game's own GetTransformNode(name)
// consults). Reading it gives "Head"/"Neck"/"Spine" by NAME — no offset
// guessing, and it tracks crouch/prone/jump automatically because it is
// the live Transform of the animated skeleton.
#define OFF_ENTITY_BONE_DICT            0x48    // Entity.m_cachedTransformNodeDic
#define OFF_NODE_TRANSFORM              0x10    // TransformNode.transform (managed Transform*)
                                                //   (TransformNode : ITransformNode — @0x10 verified)

// Secondary head source: the prop manager attach point for head props.
// AvatarPropManager.m_ParentHead is the same Head node the game uses to
// hang hats/masks on. Used only when the dictionary lookup fails.
#define OFF_PLAYER_AVATARPROP           0x800   // Player.NHHBBEIFIAH (AvatarPropManager*)
#define OFF_APM_PARENT_HEAD             0xB0    // AvatarPropManager.m_ParentHead (ITransformNode)

// Legacy names kept so old call sites still compile — they now point at
// the dictionary-based resolver instead of a field offset. Code that
// still reads a raw field through these MUST NOT exist (audited).
// #define OFF_BONE_HEAD  0x6D0   ← REMOVED: 0x6D0 is `bool PFAJCJCHMDM`
// #define OFF_BONE_CHEST 0x6E0   ← REMOVED: 0x6E0 is `EAimAssist AEMKEONCNGA`
// #define OFF_BONE_BODY  0x6D8   ← REMOVED: 0x6D8 is `HashSet<int> MJKODBGPJLM`
// #define OFF_BONE_NECK  0x6E8   ← REMOVED: 0x6E8 is `LLKDKHNLKLC KANGNIAELKN`

// --- HP ---
// PlayerAttributes.hp / maxHp. UNVERIFIED sub-field names (obfuscated);
// the code reads the 0xE0..0xF0 window and accepts a value only when
// 0 <= hp <= maxHp <= 20000, so a mis-mapped slot cannot produce a bar.
#define OFF_HP_CURRENT                  0xE4    // PlayerAttributes.EKKFAJNAPCP (int)
#define OFF_HP_MAX                      0xE8    // PlayerAttributes.PEBJKFABFBD (uint)
#define OFF_HP_ALT_CURRENT              0xE0    // PlayerAttributes.LNDOPKDPAEI (int) — probed fallback

// --- HP REAL source: replication pool ---
// ReplicationEntity.m_PRIDataPool @0x70 (IPRIDataPool) →
// ReplicationDataPool.m_Datas @0x10 (ReplicationData[]) →
// ReplicationData.GroupID @0x10, .Value @0x18 (union, 8 bytes).
// NOTE: MASK THE VALUE. The union's low 16 bits are the ushort payload;
// reading it as a full int is what turned 100 into 65536 / kept a dead
// player's stale value alive.
#define OFF_PRI_POOL                    0x70    // ReplicationEntity.m_PRIDataPool
#define OFF_PRI_ITEMS                   0x10    // ReplicationDataPool.m_Datas
#define OFF_PRI_MAXVARCOUNT             0x18    // ReplicationDataPool.m_MaxVarCount
#define OFF_REPL_DATA_GROUP             0x10    // ReplicationData.GroupID
#define OFF_REPL_DATA_VALUE             0x18    // ReplicationData.Value
// 2026-12-18 (log 16:04:42): the replication pool's LIVE hp/max slots are
// var 0 / var 1 — v0 tracked real damage (167 -> 48 -> 196 -> 200) while
// v1 stayed 200 (max), and the old 23/24 pair read a constant 0. The
// off-by-23 index is the whole "thanh máu nửa cây / cạn thanh" report.
#define PRI_VAR_HP                      0
#define PRI_VAR_MAXHP                   1

// 2026-12-18: Player caches 11 ITransformNode pointers right before the
// root Transform (dump: COW.GamePlay.Player -> NAOBLNFAEJC 0x2580 …
// KLKFBKEJOCK 0x25C0, DEMCFCGEGFM Transform 0x25C8). Used as the bone
// fallback when Entity+0x48 (m_cachedTransformNodeDic) is NULL.
// 2026-12-18 — bone source that is ALWAYS populated for a live avatar:
//   Player.DIGDEDABKMB @0xB8  : UMAData        (dump line 1336200)
//   UMAData.skeleton         @0x138 : UMASkeleton
//   UMASkeleton.boneHashDataLookup @0x28 : Dictionary<int, BoneData>
//   BoneData.boneTransform   @0x10 : Transform
//   BoneData.umaTransform    @0x18 : UMATransform
//   UMATransform.name        @0x38 : string   <-- the only place the
//   build still exposes bone NAMES, so head/neck/chest can be matched
//   by name even when Entity+0x48 is NULL (which it is, every match).
#define OFF_PLAYER_UMADATA              0xB8
#define OFF_UMADATA_SKELETON            0x138
#define OFF_UMASKELETON_LOOKUP          0x28
#define OFF_BONEDATA_TRANSFORM          0x10
#define OFF_BONEDATA_UMATRANSFORM       0x18
#define OFF_UMATRANSFORM_NAME           0x38

#define OFF_PLAYER_BONE_NODE0           0x2580
#define OFF_PLAYER_BONE_NODE_COUNT      11
#define OFF_PLAYER_BONE_ROOT_TRANSFORM  0x25C8

// --- #164: named bone-node cache on Player (dump v1.135.2) ---------------
// The FFEX source (v1.132.1, Offsets.h) reads Head/Chest/Body/Neck/
// Shoulder/Leg ITransformNode* directly from Player — its old group was
// 0x6D0..0x700. In THIS dump the equivalent run is 19× ITransformNode
// (0x718..0x778, 0x788..0x7B0) + 1× Transform (0x780, leg/root) sitting
// right before PlayerAttributes@0x7E8 — the same slot FFEX documented
// (old attr 0x768 → new 0x7E8). Which slot is the HEAD is not named in
// the dump, so refreshHeadFor picks the HIGHEST node inside the body
// envelope (two-pass: standing then crouch/down).
#define OFF_PLAYER_NODE_GROUP0          0x718
#define OFF_PLAYER_NODE_GROUP_COUNT     20   // 0x718..0x7B0, stride 8

// Player.EODMMLFFFEK : Player.JOACEPLLDFP @0x16B8 — the instance behind
// Player.GetTransformNode(name) (dump1337350/1332564). Its field +0x10
// is Dictionary<string, Player.ADMNGLOGIDL> — the game's own runtime
// bone-name cache; each value has Transform @0x10 (same layout as
// TransformNode). Filled by the game for hit/prop resolution on REMOTES
// even when Entity+0x48 / UMAData / AvatarPropManager are all NULL.
#define OFF_PLAYER_BONE_HELPER          0x16B8
#define OFF_BONE_HELPER_DICT            0x10

// Knockdown flag (dump1337212): Player.IsKnockedDownBleed — a real bool,
// old FFEX offset 0x1258 → current 0x13C8. OR-ed into p.knocked as an
// independent signal next to the EPhysXPose posture.
#define OFF_PLAYER_KNOCKED_BLEED        0x13C8

// --- Transform chain (engine fields STRIPPED from metadata — native via m_CachedPtr) ---
#define OFF_MANAGED_CACHED_PTR          0x10    // UnityEngine.Object.m_CachedPtr → native Transform
// script.json method RVAs (dump of THIS binary — dump.cs: RVA=Offset=VA,
// base 0 → runtime would be image_header + rva IN THE GAME'S TASK).
// #232 dlsym misses + #234–236 exec-seg failures are ONE cause: NAPOESP is
// an EXTERNAL reader (task_for_pid + vm_read, FFMemory.mm) — the game's
// code is not mapped here, so RVAs never resolve and no in-process call is
// possible. Kept for the record; FFMgrScriptTransformPos fast-fails (#237).
#define FF_SCRIPT_GETPOS_INJ           148479636ULL  // 0x8D99E94 — get_position_Injected(Transform_o*, Vector3*, MethodInfo*)
#define FF_SCRIPT_GETPOS               148479536ULL  // 0x8D99E30 — get_position(Transform_o*, MethodInfo*)

// --- UI / HUD chain (dump v1.135.2, verified) ---
#define OFF_UIBASE_INSTANCE             0x20    // UIBaseScene.Instance (static)
#define OFF_UIGAME_PLAYERNAMES          0x2D0   // UIInGameScene.m_PlayerNames
#define OFF_UIGAME_CROSSHAIR            0x790   // UIInGameScene.m_CrossHairCtrl
#define OFF_UIGAME_FIRE                 0x7A8   // UIInGameScene.m_FireController
#define OFF_UIGAME_SIGHT                0x938   // UIInGameScene.m_SightCtrl
#define OFF_UIDIR_NAMEPLATE             0xD0    // UIOBPlayerNamePlateBaseController.m_PlayerData
#define OFF_BUTTON_ISBUTTONDOWN         0xAA    // UIHudButtonBaseController.IsButtonDown
#define OFF_FIRE_VIEW                   0xB8    // UIHudFireController.m_View
#define OFF_FIRE_REGISTED               0xC0    // UIHudFireController.m_HasRegistedButton
#define OFF_FIRE_DEFAULTPOS             0xC4    // UIHudFireController.m_DefaultPos
#define OFF_SIGHT_BSIGHTING             0xC0    // UIHudSightController.m_bSighting
#define OFF_SIGHT_WEAPONID              0xC8    // UIHudSightController.weaponID
#define OFF_SIGHT_PENDING               0xCC    // UIHudSightController.m_PendingHideAfterSightClose
#define OFF_CROSS_ISFIRING              0x1AA   // UIHudCrosshairsController.m_IsFiring
#define OFF_CROSS_AIMTYPE               0x17C   // UIHudCrosshairsController.m_CurAimType
#define OFF_PLAYERDATA_ISDEAD           0x6C    // PlayerData.isDead (bool)
#define OFF_PLAYERDATA_NICK             0x38    // PlayerData.nickname (string)
#define OFF_PLAYERDATA_USERID           0x28    // PlayerData.userId (ulong)

// --- Camera ---
#define OFF_MATCH_CAMERA_MANAGER        0xE0    // MatchGame.m_CameraControllerManager
#define OFF_CAMMGR_CAMERA               0x20    // CameraControllerManager.HAOKEMHFCMJ (Camera*)
#define OFF_CAMMGR_CONTROLLERS          0x40    // CameraControllerManager.HKBHJJJMPAO (CameraControllerBase[])
#define OFF_CCB_CAMERA_TRANSFORM        0x40    // CameraControllerBase.KNJNLCHNCOO (Transform*)
#define OFF_VIEW_MATRIX                 0x00    // computed, not read

// --- Entity base (Entity @line 1596107) ---
#define OFF_ENTITY_INFO                 0x30    // Entity.m_EntityInfo
#define OFF_ENTITY_TRANSFORM            0x58    // Entity.m_CachedTransform
#define OFF_ENTITY_UNIQUE_ID            0x60    // Entity.m_UniqueID (uint)
#define OFF_ENTITY_RECYCLE              0x28    // Entity.m_Recycle (bool)

// --- Aim (dump-verified Player fields) ---
#define OFF_PLAYER_AIM_QUAT             0x1C94  // Player.m_CurrentAimRotation (Quaternion)
#define OFF_PLAYER_ROTATE_DIR           0x24EC  // Player.m_CurrentRotateDirection (Vector3)
#define OFF_PLAYER_SETAIM_COUNT         0x890   // Player.CallSetAimRotationCount (uint)

// --- Stance-dependent stand-in head heights (metres above the feet) ---
// ONLY used when no bone can be read. The bone wins whenever it exists.
//
// #194 — 1.62 was a guess and it was 28 cm too high. Since #190 the real
// head is readable and every standing measurement lands on 1.34:
//   Tougn1M1 1.34 / Nam673x55 1.39 1.41 1.43 1.44 / Dipp… 1.10 (crouch)
//   ☛☛☛☛☚ 0.80 (prone)   refĩnacasino 1.38   ꧁༺TrưởℕᎶ 1.28
// Those numbers ARE eye height on this build's rigs, so the fallback now
// matches what the game actually does instead of aiming over helmets.
#define HH_STANDING                     1.34f
#define HH_CROUCHING                    1.10f
#define HH_DASHING                      1.30f   // #220: measured run dy 1.28–1.30 (hand-off v35)
#define HH_CREEPING                     0.75f
#define HH_SITTING                      0.95f
// #200 — 0.45 was a guess about a body lying flat. On this build a
// knocked-down player is KNEELING/SEATED-UP, and the device logs measure
// it directly in three independent ways:
//   posePos: Tougn1M1@8k … dy=1.00 … DOWN      (20:17:57, 20:17:59,
//   posePos: hoànglêvưown … dy=1.00 … DOWN        20:18:14, 20:18:29)
//   eye: y=33.83 src=bone h=1.00 (fallback 1.34)   ← local eye = head
//   20:17:46 lock: tgtHeadH=0.45 … err=12.4deg     ← what 0.45 did
// 0.45 aimed 55 cm under the head on every downed enemy.
#define HH_KNOCKDOWN                    1.00f
#define CH_STANDING                     1.30f
#define CH_CROUCHING                    0.85f
#define CH_CREEPING                     0.55f
#define CH_SITTING                      0.75f
#define CH_KNOCKDOWN                    0.72f   // #200: 0.28 below the 1.00 head, same as standing 1.34/1.30 split

// --- ESP Constants ---
#define ESP_MAX_DISTANCE                300.0f

// --- GameAssembly pattern (unchanged) ---
#define GAME_ASSEMBLY_SIG               "\xF0\x1B\x00\x00"

// --- Version ---
#define FF_VERSION                      "1.135.2"
#define METADATA_VERSION                31

// ============================================================
// 2026-12-19 — AIM / GAME-ASSIST / FEATURE OFFSETS
// Every value below was read straight out of the v1.135.2 dump that
// ships in dump.7z (line numbers quoted so the next re-audit is a diff,
// not a guess).
// ============================================================

// --- MatchGame ----------------------------------------------------------
// dump 376622: MatchGame.m_GameModeSetting @0x98 (GameModeSetting)
#define OFF_MATCH_GAMEMODESETTING       0x98

// --- GameModeSetting (dump 337432, internal class, COW) -----------------
// The per-match rule set the game itself consults. It is REPLACED when a
// new match starts, so anything written here is re-asserted by the cheat
// every couple of seconds (FFAimCoreAssistOff / FFFeaturesTick).
#define OFF_GMSET_BAN_AIMASSIST         0xC8    // dump 337506 bool BanAimAssist
#define OFF_GMSET_AUTOFIRE_AVAILABLE    0xCF    // dump 337512 bool AutoFireAvailable
#define OFF_GMSEC_TRAP_RESCUE_MS        0x680   // dump 337863 int  TrapRescureTimeMS
#define OFF_GMSEC_RESCUE_RATIO          0x10EC  // dump 338559 float RescueAssistTimeRatio

// --- Player: aim assist (dump 1336528 / 1336537) ------------------------
#define OFF_PLAYER_AIMASSIST            0x6B8   // PAANDJMBFPK m_AimAssist (interface)
#define OFF_PLAYER_AIMASSIST_MODE       0x6E0   // EAimAssist AEMKEONCNGA (0=AllOn 1=OffOnSighting 2=AllOff)

// --- #230 — HITBOX HEAD SOURCE (dump.cs Player fields @1336190) ---------
// The bone dict / pose chains cannot give a live head on this build
// (#166-#173: non-root skeleton entries are static bind pose), but a
// shooter's HITBOXES must be live — the engine refreshes their world
// AABBs from the animated skeleton every physics step. These are the
// dump's own collider fields on Player:
#define OFF_PLAYER_HITBOX_SINGLE       0xBD8   // CapsuleCollider BNEBOGAOHLN @0xBD8
#define OFF_PLAYER_HITBOX_LIST         0xC00   // List<CapsuleCollider> BMEAMHAFOJP @0xC00
#define OFF_PLAYER_COLLIDER_A          0xBB8   // JNHPMNJDKEN NKMDDEENOEG (bounds wrapper)
#define OFF_PLAYER_COLLIDER_B          0xF18   // JNHPMNJDKEN (second wrapper)
// #257 — DanceGroupHitbox (dump.cs 1337059 + 1495229): Player+0x10D8
// PEKMILBONFD : DanceGroupHitbox (MonoBehaviour). Two CapsuleColliders;
// the class's own get_HeadCollider() proves ONE of them is the HEAD
// capsule, and DanceGroupHitbox.Update() re-places both on the animated
// skeleton EVERY FRAME — the game's own headshot capsule.
#define OFF_PLAYER_DANCE_HB            0x10D8  // DanceGroupHitbox PEKMILBONFD
#define OFF_DANCE_CAP_A                0x28    // IMDNCALKGBP CapsuleCollider
#define OFF_DANCE_CAP_B                0x30    // AAAEIOPIKLM CapsuleCollider
// JNHPMNJDKEN (dump 1490124) in-class Vector3 cluster, 12 B apart:
#define OFF_JNH_V0                     0x28    // IOOEGEGOKKM
#define OFF_JNH_V1                     0x34    // FNGPECCEDNC
#define OFF_JNH_V2                     0x40    // DMHAABEHJFF
#define OFF_JNH_V3                     0x4C    // DBLKHBPJNBJ
// #238 — JNHPMNJDKEN part tag + last Vector3 slot (dump 1490124):
#define OFF_JNH_PART                   0x64    // EPKKBKAKNIP: 0 Default, 1 Head, 2 Body
#define OFF_JNH_V4                     0x74    // IDLCMKAOCBK
#define OFF_PLAYER_COLLIDER_C          0xBC8   // JNHPMNJDKEN GFNAKGHOBJL (third wrapper)
#define OFF_PLAYER_COLLIDER_D          0xF20   // JNHPMNJDKEN BDIDJEBPDHD (fourth wrapper)
// ===================================================================
// #261 — VERIFIED TRANSFORM/BONE OFFSETS (user-supplied external
// config, 2026-12-22). Every entry cross-checks against offsets this
// project proved ON DEVICE independently: 0x1C94 aim quat, 0x510 nick,
// 0xD8 local player, 0x148 player dict, 0x18/0x20/0x10 dict walk,
// 0x10 node hops. The body-part NODE pointers + the transform-matrix
// layout are the game's own bone-matrix read path.
// ===================================================================
#define OFF_PLAYER_HEAD_NODE           0x720   // headNode (GetHeadTF alias)
#define OFF_PLAYER_HIP_NODE            0x728   // hipNode
#define OFF_PLAYER_LSHOULDER_NODE      0x730   // leftShoulderNode
#define OFF_PLAYER_RSHOULDER_NODE      0x738   // rightShoulderNode
#define OFF_PLAYER_LANKLE_NODE         0x758   // leftAnkleNode
#define OFF_PLAYER_RANKLE_NODE         0x760   // rightAnkleNode
#define OFF_PLAYER_LTOE_NODE           0x768   // leftToeNode
#define OFF_PLAYER_RTOE_NODE           0x770   // rightToeNode
#define OFF_PLAYER_RHAND_NODE          0x798   // rightHandNode
#define OFF_PLAYER_LHAND_NODE          0x7A0   // leftHandNode
#define OFF_PLAYER_RELBOW_NODE         0x7A8   // rightElbowNode
#define OFF_PLAYER_LELBOW_NODE         0x7B0   // leftElbowNode
#define OFF_XFORM_MATRIX               0x38    // native transform: cached world pos / matrix
#define OFF_XFORM_INDEX                0x40    // transformIndex into the matrix buffer
#define OFF_XFORM_MATRIX_LIST          0x18    // matrixList (shared buffer base)
#define OFF_XFORM_MATRIX_INDICES       0x20    // matrixIndices
#define EAIMASSIST_ALL_ON               0
#define EAIMASSIST_OFF_ON_SIGHTING      1
#define EAIMASSIST_ALL_OFF              2

// --- PlayerAttributes (dump 1500694, Attr = Player+0x7E8) ---------------
#define OFF_ATTR_CAN_AIMASSIST_STROP    0xBC    // bool  CanAimassistOnStrop
#define OFF_ATTR_RELOAD_NO_CONSUME      0x110   // bool  ReloadNoConsumeAmmoclip
#define OFF_ATTR_SHOOT_NORELOAD         0x111   // bool  ShootNoReload
#define OFF_ATTR_WEAPON_RELOAD_SCALE    0x17C   // float BuffWeaponReloadScale
#define OFF_ATTR_WEAPON_MOVESPEED_SCALE 0x180   // float BuffWeaponMoveSpeedScale
#define OFF_ATTR_INFINITE_HEALER        0x2B4   // bool  Eighth_GP_InfiniteHealer
#define OFF_ATTR_FALLING_SPEED_SCALE    0x2C4   // float FallingSpeedUpScale
#define OFF_ATTR_RUNSPEED_SCALE         0x2C8   // float RunSpeedUpScale
#define OFF_ATTR_FORCE_RUN_DASH_SPEED   0x3D0   // float ForceSetRunAndDashSpeed
#define OFF_ATTR_REVIVE_CARD_DISCOUNT   0x3F0   // int   ReviveCardDiscount

// --- IL2CPP managed entry points (resolved at runtime by FFManaged.mm) --
// Transform.get_position        RVA 0x8D99E5C  (UnityEngine.Transform)
// Player.SetAimRotation         RVA 0x5D...    (COW.GamePlay.Player, 2 args)
// Player.SetEAimAssitMode       RVA 0x5D...    (EAimAssist, 1 arg)
// GameFacade.CurrentGameModeSetting RVA 0x5DAC940 (static, COW.GameFacade)
// These are NOT offsets inside an object — they are method bodies reached
// through il2cpp_class_get_method_from_name + Il2CppMethodInfo.methodPointer.
#define OFF_TRANSFORM_POS_METHOD_RVA    0x8D99E5C
#define OFF_CURRENT_MODESET_METHOD_RVA  0x5DAC940

// --- Bone rig names (script.json StringLiteral_* table) -----------------
// Free Fire's UMA rig, NOT Unity's default "Bip001 Head" rig:
//   bone_Root bone_Hips bone_Pelvis bone_Spine bone_Spine01 bone_Spine1
//   bone_Neck bone_Head bone_LeftClav bone_RightClav bone_LeftArm ...
// The head lookup is therefore "bone_Head" → normalised "bonehead".
#define FF_BONE_HEAD_NAME               "bone_Head"
#define FF_BONE_NECK_NAME               "bone_Neck"
#define FF_BONE_CHEST_NAME              "bone_Spine01"

// ============================================================
// 2026-12-22 — SYMBOL-VERIFIED BONE NODE FIELDS (BoneOffsets.md,
// dump.cs Player :1336190 — getter→field mapping verified against
// UnityFramework symbols, "KHÔNG ĐOÁN").
// Every entry is a `protected ITransformNode` on Player whose getter
// name was recovered from the binary:
//   get_HeadBoneTransform() reads AEBHJNEMBIC @0xA98  (rig: bone_Head)
//   GetHeadTF()             reads HMLALBOMDAL @0x720  (alias, fast path)
//   get_NeckBone()          reads KLKFBKEJOCK @0x25C0 (rig: bone_Neck)
//   GetChestPos(bool)       reads KNJOKBDGPMN @0x730  (chest node)
//   get_HipsBoneTransform() reads DNHGJONNPIJ @0xAA0  (rig: bone_Hips)
//   RootTF()/get_RootTransform() read AAPGFKBKNCI @0x748 (rig: bone_Root)
// Node layout (TransformNode / ADMNGLOGIDL / GCommon.TransformNode —
// all dump-verified): <transform>k__BackingField @+0x10 → managed
// UnityEngine.Transform → m_CachedPtr @+0x10 → native Transform.
// These replace every guessed "bone head offset": the old scans
// (#163-#173, sHeadNodeOff, node-group sweeps) never had the map and
// could only latch geometry, not identity.
#define OFF_PLAYER_HEADNODE_GETTER      0xA98  // AEBHJNEMBIC get_HeadBoneTransform → bone_Head
#define OFF_PLAYER_HEADNODE_GETHEADTF   0x720  // HMLALBOMDAL GetHeadTF (same head, alias field)
#define OFF_PLAYER_NECKNODE_GETTER      0x25C0 // KLKFBKEJOCK get_NeckBone → bone_Neck
#define OFF_PLAYER_CHESTNODE_GETTER     0x730  // KNJOKBDGPMN GetChestPos(bool) reads it
#define OFF_PLAYER_SHOULDERNODE_GETTER  0xA88  // CNLGKDEADPG get_ShoulderBoneTransform → bone_Spine1
#define OFF_PLAYER_SPINENODE_GETTER     0xA80  // LJIGGAOOHDF get_SpineBoneTransform → bone_Spine
#define OFF_PLAYER_HIPSNODE_GETTER      0xAA0  // DNHGJONNPIJ get_HipsBoneTransform → bone_Hips
#define OFF_PLAYER_ROOTNODE_ROOTTF      0x748  // AAPGFKBKNCI RootTF() → bone_Root
#define OFF_PLAYER_ROOTNODE_BONEROOT    0x750  // DPLNKFDAHPP get_BoneRootTransform
#define OFF_PLAYER_ANIMATOR             0x1AB0 // (runtime map, BoneOffsets.md §5)

// ============================================================
// #272 — DIAGNOSTIC GATE.
// Build-271 device log (21:00-21:01): the aim locks real heads
// (err 0.3-2.8 deg, kills landed on 4+ enemies) and the boneFK Tier-B
// proof works (P4 sN99 a99/m99). The probes that got us here were then
// ~85 % of all log lines and a real CPU cost (NSString formatting +
// logHandler dispatch per line, on the same queues the 60 Hz aim
// rides). Default NO = the compiler STRIPS every gated call from the
// binary (user: "xoa bo cac code logic thua"). Flip YES only while
// investigating a regression.
// ============================================================
static inline int FFDiagVerbose(void) { return 0; }   // 0 = diagnostics stripped (#272)
