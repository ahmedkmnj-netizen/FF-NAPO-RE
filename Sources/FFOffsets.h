#pragma once
#include <stdint.h>

// ============================================================
// GAME OFFSETS — Free Fire v1.135.2 iOS
// Source: dump.cs (Il2CppDumper, metadata v31.1) + mkiw1464-debug/hshshhzhzhzbz
// ============================================================
// Verified against v1.132.1→v1.135.2 structural diffs. Anything NOT
// listed below with a VERIFIED/CHANGED tag is either STALE or
// unchanged-by-design (see the per-symbol notes in commit docs).

// --- Fixed IL2CPP offsets (unchanged) ---
#define OFF_STRING_LENGTH               0x10
#define OFF_STRING_CHARS                0x14
#define OFF_LIST_ITEMS                  0x10
#define OFF_LIST_COUNT                  0x18
#define OFF_ARRAY_DATA                  0x20
#define OFF_KLASS_STATIC_FIELDS         0xB8   // Il2CppClass.static_fields
#define OFF_OBJECT_KLASS                0x0
#define OFF_FIELDS_START                0x10

// --- Match / Game State ---
#define OFF_CURRENT_MATCH               0x90    // MatchGame.m_Match (HGLGCJPLLHH*)
#define OFF_ENTITY_DICT                 0xC8    // MatchGame.m_ReplicationEntitis (Dictionary*) CHANGED (was 0xC0)
#define OFF_MATCH_LREPLICATION          0xD0    // MatchGame.m_LReplicationEntitis (Dictionary*) NEW (was 0xC8)
#define OFF_LOCAL_PLAYER                0x00    // TODO: verify
#define OFF_MATCHGAME_CURRENT           0x8     // static MatchGame CurrentMatchGame (GameFacade statics)
#define OFF_UIMODELMATCH_STATIC         0x320   // static GameFacade m_UIModelMatch (was 0x318) CHANGED

// --- Player class fields (dump v1.135.2) ---
#define OFF_PLAYER_NAME                 0x510   // Player.OriginalNickName (String*) CHANGED (was 0x498)
#define OFF_PLAYER_PROFILE              0x2930  // PlayerNetwork.HGIMJIOODHC BaseProfileInfo CHANGED (was 0x24D0)
#define OFF_PROFILE_NICK                0x28    // BaseProfileInfo.NickName (server-synced) — unchanged
#define OFF_PLAYER_TEAM                 0x4AC   // Player.TeamModeID (uint) CHANGED (was 0x434)
#define OFF_PLAYER_TEAM_COLOR           0x898   // Player.TeamColorStr (string) CHANGED (was 0x818)
#define OFF_PLAYER_SPEED                0x5D8   // Player.Speed (float) CHANGED (was 0x560)
#define OFF_PLAYER_IS_BOT               0x518   // Player.IsClientBot (bool) CHANGED (was 0x4A0)
#define OFF_PLAYER_IS_KNOCKED           0x13C8  // Player.IsKnockedDownBleed (bool) CHANGED (was 0x1258)
#define OFF_PLAYER_ATTR                 0x7E8   // Player.PPDMHPONIEF (PlayerAttributes*) CHANGED (was 0x768)

// --- Roster key (dump v1.135.2) ---
// Player.JDDGEGLJPPD (HMGPJFPFGNN) — the same type as PlayerData.id
#define OFF_ROSTER_KEY                  0x480   // CHANGED (was 0x408)

// --- Bones: STALE in v1.135.2 (fields moved; see commit docs) ---
// All 10 ITransformNode fields now live at 0x718–0x768 (label-sharing
// semantics unknown — NOT mechanically mappable head/chest/neck).
// Do NOT trust these reads; refreshBones falls back to approx offsets.
#define OFF_BONE_HEAD                   0x6D0   // STALE v1.135.2
#define OFF_BONE_CHEST                  0x6E0   // STALE v1.135.2
#define OFF_BONE_BODY                   0x6D8   // STALE v1.135.2
#define OFF_BONE_NECK                   0x6E8   // STALE v1.135.2
#define OFF_NODE_TRANSFORM              0x10    // TransformNode.transform (managed Transform*)

// --- HP: Player.PPDMHPONIEF → PlayerAttributes* (dump-verified, unchanged) ---
#define OFF_HP_CURRENT                  0xE4    // PlayerAttributes.hp (int)
#define OFF_HP_MAX                      0xE8    // PlayerAttributes.maxHp (uint)
#define OFF_REP_HP                      0x00    // legacy in-process path only

// --- HP REAL source (unchanged): disassembled set_CurHP @file0x565e718 ---
#define OFF_PRI_POOL                    0x70    // Player.m_PRIDataPool (IPRIDataPool*)
#define OFF_PRI_ITEMS                   0x10    // IPRIDataPool.m_Datas (ReplicationData*)
#define OFF_REPL_DATA_GROUP             0x10    // ReplicationData.GroupID (EReplicationInfoGroup, 4 bytes)
#define OFF_REPL_DATA_VALUE             0x18    // ReplicationData.Value (8 bytes)
#define PRI_VAR_HP                      23
#define PRI_VAR_MAXHP                   24

// --- IsDead (unknown; unchanged) ---
#define OFF_IS_DEAD                     0x00    // TODO: verify

// --- Transform chain (engine fields STRIPPED from metadata — native via m_CachedPtr) ---
#define OFF_MANAGED_CACHED_PTR          0x10    // UnityEngine.Object.m_CachedPtr → native Transform

// --- UI / HUD chain (dump v1.135.2, verified) ---
#define OFF_UIBASE_INSTANCE             0x20    // UIBaseScene.Instance (statics) CHANGED (was 0x10)
#define OFF_UIGAME_PLAYERNAMES          0x2D0   // UIInGameScene.m_PlayerNames CHANGED (was 0x2A0)
#define OFF_UIGAME_CROSSHAIR            0x790   // UIInGameScene.m_CrossHairCtrl CHANGED (was 0x740)
#define OFF_UIGAME_FIRE                 0x7A8   // UIInGameScene.m_FireController CHANGED (was 0x758)
#define OFF_UIGAME_SIGHT                0x938   // UIInGameScene.m_SightCtrl CHANGED (was 0x8D8)
#define OFF_UIDIR_NAMEPLATE             0xD0    // UIOBPlayerNamePlateBaseController.m_PlayerData CHANGED (was 0xC8)
#define OFF_BUTTON_ISBUTTONDOWN         0xAA    // UIHudButtonBaseController.IsButtonDown CHANGED (was 0xA2)
#define OFF_FIRE_VIEW                   0xB8    // UIHudFireController.m_View CHANGED (was 0xB0)
#define OFF_FIRE_REGISTED               0xC0    // UIHudFireController.m_HasRegistedButton CHANGED (was 0xB8)
#define OFF_FIRE_DEFAULTPOS             0xC4    // UIHudFireController.m_DefaultPos CHANGED (was 0xBC)
#define OFF_SIGHT_BSIGHTING             0xC0    // UIHudSightController.m_bSighting CHANGED (was 0xB8)
#define OFF_SIGHT_WEAPONID              0xC8    // UIHudSightController.weaponID CHANGED (was 0xC0)
#define OFF_SIGHT_PENDING               0xCC    // UIHudSightController.m_PendingHideAfterSightClose CHANGED (was 0xC4)
#define OFF_CROSS_ISFIRING              0x1AA   // UIHudCrosshairsController.m_IsFiring CHANGED (was 0x18A)
#define OFF_CROSS_AIMTYPE               0x17C   // UIHudCrosshairsController.m_CurAimType CHANGED (was 0x15C)

// --- Camera (dump v1.135.2) ---
#define OFF_CAMERA_TRANSFORM            0x460   // Player.MainCameraTransform CHANGED (was 0x3E8)
#define OFF_MATCH_CAMERA_MANAGER        0xE0    // MatchGame.m_CameraControllerManager CHANGED (was 0xD8)
#define OFF_CAMMGR_CAMERA               0x20    // CameraControllerManager HAOKEMHFCMJ (Camera*) — unchanged
#define OFF_CAMMGR_CONTROLLERS          0x40    // CameraControllerManager HKBHJJJMPAO (CameraControllerBase[]) — unchanged
#define OFF_CCB_CAMERA_TRANSFORM        0x40    // CameraControllerBase KNJNLCHNCOO (Transform*) — unchanged
#define OFF_VIEW_MATRIX                 0x00    // computed, not read

// --- Entity base (unchanged) ---
#define OFF_ENTITY_INFO                 0x30    // Entity.m_EntityInfo (EntityInfo struct inline)
#define OFF_ENTITY_TRANSFORM            0x58    // Entity.m_CachedTransform (managed Transform*)
#define OFF_ENTITY_UNIQUE_ID            0x60    // Entity.m_UniqueID
#define OFF_ENTITY_RECYCLE              0x28    // Entity.m_Recycle (bool) — skip recycled

// --- Legacy (in-process path only) ---
#define OFF_GO_TRANSFORM                0x10    // legacy: node + 0x10 → Transform*
#define OFF_TRANSFORM_POS               0x58    // legacy: Entity.m_CachedTransform

// --- Aim (dump-verified Player fields, w2=23 set_CurHP etc.) ---
#define OFF_PLAYER_AIM_QUAT             0x1C94  // Player.m_CurrentAimRotation (Quaternion) CHANGED (was 0x1A8C)
#define OFF_PLAYER_ROTATE_DIR           0x24EC  // Player.m_CurrentRotateDirection (Vector3) CHANGED (was 0x20A4)
#define OFF_PLAYER_SETAIM_COUNT         0x890   // Player.CallSetAimRotationCount (uint) CHANGED (was 0x810)

// --- ESP Constants ---
#define ESP_MAX_DISTANCE                300.0f

// --- Match Status (unverified) ---
#define OFF_MATCH_STATUS                0x00    // TODO: verify

// --- RepData Max HP ---
#define OFF_REP_MAX_HP                  OFF_HP_MAX

// --- GameAssembly pattern (unchanged) ---
#define GAME_ASSEMBLY_SIG               "\xF0\x1B\x00\x00"

// --- Version ---
#define FF_VERSION                      "1.135.2"
#define METADATA_VERSION                31
