# Audit offset — 2026-12-18 (đối chiếu từng dòng với `dump.cs`)

Tài liệu này ghi kết quả audit các offset của `Sources/FFOffsets.h` theo nhóm.
Bảng chính gồm **56 field-offset macro** được tra trực tiếp trong `dump.cs`
(IL2CPP, Free Fire **v1.135.2** iOS, `script.json` cùng build), kể cả field
**kế thừa từ base class** (tra theo cây base, không chỉ lớp khai báo). Các
field bổ sung được ghi ở bảng cấu trúc/offset phụ bên dưới; hằng số runtime
ABI (string/list/dictionary/array/IL2CPP header) và sentinel/tọa độ tính toán
được tách riêng, không giả nhận là field game trong dump.

Cách tra: `work/dump_index.py` dựng index `(class → base[], fields[(offset, type, name)])`;
`work/audit_md.py` in bảng và **tự so tên field** với macro — nếu tên field tại
offset đó không khớp ngữ nghĩa, script đánh dấu `NAME MISMATCH`.
Kết quả bảng chính: **56/56 field-offset macro = `ok`, 0 mismatch**.

## 1. Bảng chính

| macro | offset | dump.cs class | field (type) | verdict |
|---|---|---|---|---|
| `OFF_CURRENT_MATCH` | 0x90 | MatchGame | HGLGCJPLLHH `m_Match` | ok |
| `OFF_ENTITY_DICT` | 0xC8 | MatchGame | Dictionary<uint, ReplicationEntity> `m_ReplicationEntitis` | ok |
| `OFF_MATCH_LREPLICATION` | 0xD0 | MatchGame | Dictionary<uint, LReplicationEntity> `m_LReplicationEntitis` | ok |
| `OFF_MATCH_CAMERA_MANAGER` | 0xE0 | MatchGame | CameraControllerManager `m_CameraControllerManager` | ok |
| `OFF_UIMODELMATCH_STATIC` | 0x320 | GameFacade | UIModelMatch `m_UIModelMatch` | ok |
| `OFF_PLAYER_NAME` | 0x510 | Player | string `OriginalNickName` | ok |
| `OFF_PLAYER_PROFILE` | 0x2930 | PlayerNetwork | BaseProfileInfo `HGIMJIOODHC` | ok |
| `OFF_PROFILE_NICK` | 0x28 | BaseProfileInfo | string `NickName` | ok |
| `OFF_PLAYER_TEAM` | 0x4AC | Player | uint `TeamModeID` | ok |
| `OFF_PLAYER_TEAM_COLOR` | 0x898 | Player | string `TeamColorStr` | ok |
| `OFF_PLAYER_SPEED` | 0x5D8 | Player | float `Speed` | ok |
| `OFF_PLAYER_IS_BOT` | 0x518 | Player | bool `IsClientBot` | ok |
| `OFF_PLAYER_ATTR` | 0x7E8 | Player | PlayerAttributes `PPDMHPONIEF` | ok |
| `OFF_ROSTER_KEY` | 0x480 | Player | HMGPJFPFGNN `JDDGEGLJPPD` | ok |
| `OFF_PLAYER_CAMERA_TRANSFORM` | 0x460 | Player | Transform `MainCameraTransform` | ok |
| `OFF_PLAYER_AIM_QUAT` | 0x1C94 | Player | Quaternion `m_CurrentAimRotation` | ok |
| `OFF_PLAYER_ROTATE_DIR` | 0x24EC | Player | Vector3 `m_CurrentRotateDirection` | ok |
| `OFF_PLAYER_SETAIM_COUNT` | 0x890 | Player | uint `CallSetAimRotationCount` | ok |
| `OFF_PLAYER_IS_KNOCKED_BLEED` | 0x13C8 | Player | bool `IsKnockedDownBleed` | ok |
| `OFF_PLAYER_POSE` | 0x2A58 | PlayerNetwork | JKLBHBEFFAI `DHPGHCHDMGA` | ok (unlabeled field — verified by name/type only) |
| `OFF_PLAYER_MOVESTATE` | 0x2A54 | PlayerNetwork | Player.FMMPPDGAMIJ `NIMGKMOJNMB` | ok (unlabeled field — verified by name/type only) |
| `OFF_ENTITY_BONE_DICT` | 0x48 | Entity | Dictionary<string, ITransformNode> `m_cachedTransformNodeDic` | ok |
| `OFF_ENTITY_TRANSFORM` | 0x58 | Entity | Transform `m_CachedTransform` | ok |
| `OFF_ENTITY_UNIQUE_ID` | 0x60 | Entity | uint `m_UniqueID` | ok |
| `OFF_ENTITY_RECYCLE` | 0x28 | Entity | bool `m_Recycle` | ok |
| `OFF_ENTITY_INFO` | 0x30 | Entity | EntityInfo `m_EntityInfo` | ok |
| `OFF_NODE_TRANSFORM` | 0x10 | TransformNode | Transform `<transform>k__BackingField` | ok |
| `OFF_PRI_POOL` | 0x70 | ReplicationEntity | IPRIDataPool `m_PRIDataPool` | ok |
| `OFF_PRI_ITEMS` | 0x10 | ReplicationDataPool | ReplicationData[] `m_Datas` | ok |
| `OFF_REPL_DATA_GROUP` | 0x10 | ReplicationData | EReplicationInfoGroup `GroupID` | ok |
| `OFF_REPL_DATA_VALUE` | 0x18 | ReplicationData | ReplicationDataValueUnion `Value` | ok |
| `OFF_HP_CURRENT` | 0xE4 | PlayerAttributes | int `EKKFAJNAPCP` | ok (unlabeled field — verified by name/type only) |
| `OFF_HP_MAX` | 0xE8 | PlayerAttributes | uint `PEBJKFABFBD` | ok (unlabeled field — verified by name/type only) |
| `OFF_MANAGED_CACHED_PTR` | 0x10 | Object | IntPtr `m_CachedPtr` | ok |
| `OFF_UIBASE_INSTANCE` | 0x20 | UIBaseScene | UIBaseScene `Instance` | ok |
| `OFF_UIGAME_PLAYERNAMES` | 0x2D0 | UIInGameScene | Dictionary<HMGPJFPFGNN, UIBaseController> `m_PlayerNames` | ok |
| `OFF_UIGAME_CROSSHAIR` | 0x790 | UIInGameScene | UIHudCrosshairsController `m_CrossHairCtrl` | ok |
| `OFF_UIGAME_FIRE` | 0x7A8 | UIInGameScene | UIHudFireController `m_FireController` | ok |
| `OFF_UIGAME_SIGHT` | 0x938 | UIInGameScene | UIHudSightController `m_SightCtrl` | ok |
| `OFF_UIDIR_NAMEPLATE` | 0xD0 | UIOBPlayerNamePlateBaseController | PlayerData `m_PlayerData` | ok |
| `OFF_BUTTON_ISBUTTONDOWN` | 0xAA | UIHudButtonBaseController | bool `IsButtonDown` | ok |
| `OFF_FIRE_VIEW` | 0xB8 | UIHudFireController | UIHudFireView `m_View` | ok |
| `OFF_FIRE_REGISTED` | 0xC0 | UIHudFireController | bool `m_HasRegistedButton` | ok |
| `OFF_FIRE_DEFAULTPOS` | 0xC4 | UIHudFireController | Vector3 `m_DefaultPos` | ok |
| `OFF_SIGHT_BSIGHTING` | 0xC0 | UIHudSightController | bool `m_bSighting` | ok |
| `OFF_SIGHT_WEAPONID` | 0xC8 | UIHudSightController | uint `weaponID` | ok |
| `OFF_SIGHT_PENDING` | 0xCC | UIHudSightController | bool `m_PendingHideAfterSightClose` | ok |
| `OFF_CROSS_ISFIRING` | 0x1AA | UIHudCrosshairsController | bool `m_IsFiring` | ok |
| `OFF_CROSS_AIMTYPE` | 0x17C | UIHudCrosshairsController | int `m_CurAimType` | ok |
| `OFF_CAMMGR_CAMERA` | 0x20 | CameraControllerManager | Camera `HAOKEMHFCMJ` | ok (unlabeled field — verified by name/type only) |
| `OFF_CAMMGR_CONTROLLERS` | 0x40 | CameraControllerManager | CameraControllerBase[] `HKBHJJJMPAO` | ok (unlabeled field — verified by name/type only) |
| `OFF_CCB_CAMERA_TRANSFORM` | 0x40 | CameraControllerBase | Transform `KNJNLCHNCOO` | ok (unlabeled field — verified by name/type only) |
| `OFF_PLAYER_AVATARPROP` | 0x800 | Player | AvatarPropManager `NHHBBEIFIAH` | ok |
| `OFF_APM_PARENT_HEAD` | 0xB0 | AvatarPropManager | ITransformNode `m_ParentHead` | ok |
| `OFF_PLAYERDATA_ISDEAD` | 0x6C | PlayerData | bool `isDead` | ok |
| `OFF_PLAYERDATA_NICK` | 0x38 | PlayerData | string `nickname` | ok |

### Field phụ không nằm trong bảng chính

| macro | offset | dump.cs class.field | kiểu / ghi chú |
|---|---:|---|---|
| `OFF_PROFILE_REGION` | 0x18 | `BaseProfileInfo.Region` | string |
| `OFF_PLAYER_PREKNOCK_POSE` | 0x2938 | `PlayerNetwork.PreKnockDownState` | `JKLBHBEFFAI` |
| `OFF_PLAYER_FROZEN_KNOCKDOWN` | 0xE8 | `Player.IsFrozenKnockDown` | bool (không phải HP; HP max là `PlayerAttributes+0xE8`) |
| `OFF_HP_ALT_CURRENT` | 0xE0 | `PlayerAttributes.LNDOPKDPAEI` | int, fallback slot |
| `OFF_PLAYERDATA_USERID` | 0x28 | `PlayerData.userId` | ulong |
| `OFF_PRI_MAXVARCOUNT` | 0x18 | `ReplicationDataPool.m_MaxVarCount` | int; `m_Handlers` kế tiếp ở 0x20 |
| `OFF_PLAYER_IS_KNOCKED_BLEED` | 0x13C8 | `Player.IsKnockedDownBleed` | bool — bleeding-out, **không dùng làm tư thế** |

`OFF_PLAYER_IS_KNOCKED` (tên alias mơ hồ) đã bị xóa khỏi code; tư thế/knockdown
lấy từ enum `EPhysXPose`, không đọc cờ bleed như trạng thái nằm.

### Hằng số runtime / sentinel (không phải field game cần tra dump)

`OFF_STRING_LENGTH/CHARS`, `OFF_LIST_ITEMS/COUNT`, `OFF_DICT_COUNT/KEYS/VALUES`,
`OFF_ARRAY_DATA`, `OFF_OBJECT_KLASS`, `OFF_FIELDS_START`,
`OFF_KLASS_STATIC_FIELDS` là layout runtime IL2CPP dùng khi đi qua string,
container, array và metadata; `OFF_MATCHGAME_CURRENT @0x8` là
`GameFacade.CurrentMatchGame` (được tra trong dump); `OFF_LOCAL_PLAYER = 0`
chỉ là sentinel cho pointer được resolve theo tên; `OFF_VIEW_MATRIX = 0` là
sentinel vì ma trận được tính/probe, không đọc trực tiếp từ field đó.

## 2. Bốn offset "bone" đã bị xoá (đây là gốc của 4/5 lỗi)

Bản cũ đọc "xương đầu/thân/ngực/cổ" bằng 4 offset cố định trên `Player`.
Trong build này, 4 offset đó **không phải bone** — chúng là các field khác hẳn:

| removed macro | old offset | what dump.cs actually has there |
|---|---|---|
| `OFF_BONE_HEAD` | 0x6D0 | bool `PFAJCJCHMDM` |
| `OFF_BONE_CHEST` | 0x6E0 | EAimAssist `AEMKEONCNGA` |
| `OFF_BONE_BODY` | 0x6D8 | HashSet<int> `MJKODBGPJLM` |
| `OFF_BONE_NECK` | 0x6E8 | LLKDKHNLKLC `KANGNIAELKN` |

Hệ quả: `headPos` không bao giờ là đầu thật, mà là `worldPos + 1.6 m` (một hằng số
bù trừ). Vì vậy:

* Box ESP lệch và "trôi" khi địch nhảy / ngồi / nằm (bug 4, 5);
* Aimbot bám vào một điểm lơ lửng trên không → không bao giờ trúng đầu (bug 3).

Đường đọc đúng (đã dùng trong code mới; thứ tự fallback):

```
Player/Entity (+ OFF_ENTITY_BONE_DICT 0x48) → Dictionary<string, ITransformNode>
                                              → node.transform (OFF_NODE_TRANSFORM 0x10)
                                              → Transform.position
nếu dictionary chưa có Head: Player (+0x800) → AvatarPropManager.m_ParentHead (+0xB0)
Nếu cả hai không hợp lệ: pose-height table theo EPhysXPose, không đoán field index.
```

Đã xác nhận đường `AvatarPropManager.m_ParentHead` có trong `refreshBones:`.
Một lần rà lại đã xoá hẳn brute-force pointer hunt theo dải `0x718…0x25C0`:
những dải này không phải field offset đã đối chiếu bằng dump, và có thể chọn nhầm
node weapon/vehicle. Vì vậy không còn macro `OFF_BONE_SCAN_*` hay fallback đó.

`m_cachedTransformNodeDic` là `Dictionary<string, ITransformNode>`, nên tên xương
**chỉ tồn tại lúc runtime** (`Bip001 Head`, `Head_JNT`, …) — trong dump không có
literal nào. Vì thế `FFBone.mm` so tên theo tiền tố + danh sách đen
(`bighead`, `forehead`, `headsign`, `headgear`, `headwear`, `headphone`…), không
hardcode danh sách key.

## 3. Struct phụ đã xác minh (layout dùng để parse)

| struct | offset | field | ghi chú |
|---|---|---|---|
| `ReplicationDataPool` | 0x10 / 0x18 / 0x20 | `m_Datas[]`, `m_MaxVarCount`, `m_Handlers[]` | mảng `ReplicationData`, element là **struct** |
| `ReplicationData` | 0x10 / 0x18 | `GroupID` (`EReplicationInfoGroup`), `Value` (union, 8 byte) | payload nằm ở **16 bit thấp** |
| `PlayerAttributes` | 0xE4 / 0xE8 | `int` HP, `uint` MaxHP | đây là con số HUD của game vẽ |
| `BaseProfileInfo` | 0x28 | `NickName` (string) | lấy qua `PlayerNetwork.HGIMJIOODHC @0x2930` |
| `PlayerData` | 0x38 / 0x6C | `nickname`, `isDead` | nguồn "đã chết" đáng tin nhất |
| `AvatarPropManager` | 0xB0 / 0xC8 | `m_ParentHead`, `m_OwnerEntity` | xương đầu "ảo" gắn vào camera |
| `Entity` | 0x28 / 0x30 / 0x48 / 0x50 / 0x58 / 0x60 / 0x64 | `m_Recycle`, `m_EntityInfo`, bone dict, `m_CachedTransform`, `m_UniqueID`, … | |
| `EPhysXPose` | — | STANDING 0, CROUCHING 1, DASHING 2, CREEPING 3, **KNOCKDOWN 8**, SITTING 14, `COUNT 39` | tư thế thật của nhân vật |

### `EReplicationInfoGroup` (dump.cs dòng 497248)

```
0=INT8 1=UINT8 2=INT16 3=UINT16 4=INT32 5=UINT32 6=BOOL 7=FLOAT32 8=UINT64 9=INT64
```

HP đi qua group `UINT16` (3) với index `23 = HP`, `24 = MaxHP`
(`PRI_VAR_HP` / `PRI_VAR_MAXHP`). Bản cũ đọc union như `int32` → ra **65536**
(rác của 2 byte trên), đó chính là "thanh máu nửa vời" của xác chết (bug 2).

## 4. Những gì đã sửa so với bản gốc repo

| # | Trước | Sau | Vì sao |
|---|---|---|---|
| 1 | `OFF_BONE_HEAD 0x6D0` … `0x6E8` | xoá hẳn, dùng bone dict `0x48` + `AvatarPropManager.m_ParentHead` | 4 offset đó là `bool`/`HashSet<int>`/`EAimAssist`/class khác |
| 2 | `OFF_PRI_ITEMS` trỏ vào interface `IPRIDataPool` | `ReplicationDataPool.m_Datas @0x10` | audit interface cho kết quả sai (không có field) |
| 3 | `OFF_PLAYER_PROFILE` được coi là field của `Player` | `PlayerNetwork.0x2930` (`BaseProfileInfo`) | `Player : PlayerNetwork` → offset đúng nhưng phải tra ở lớp khai báo |
| 4 | HP đọc `RepData + OFF_HP_CURRENT` với `OFF_REP_HP = 0x00` | `PlayerAttributes.0xE4/0xE8` + var repl `UINT16` + `PlayerData.isDead` | `0x00` nghĩa là đọc chính object `Player` → rác |
| 5 | `knocked = IsKnockedDownBleed @0x13C8` | `knocked = (pose == 8)`; `0x13C8` chỉ dùng cho "đang chảy máu" | `0x13C8` là *bleeding out*, không phải *prone/crouch* |

## 5. Cảnh báo khi dùng lại

* `dump.cs` này là của **một build cụ thể**. Update game → phải chạy lại audit,
  đừng tin offset cũ (README của repo gốc cũng nói `auto_offset.py` đã bị bỏ vì
  đoán sai field trùng tên).
* Field không tên (`HGIMJIOODHC`, `PPDMHPONIEF`, `JKLBHBEFFAI`…) là tên bị
  obfuscate — xác minh bằng **kiểu dữ liệu + quan hệ** (ai đọc nó, nó trỏ tới đâu),
  không bằng tên.
* Khi tra offset của `Player`, luôn đi ngược cây base: `Player → PlayerNetwork →
  BaseNetworkObject → Entity → Object`. Bỏ bước này là nguồn gốc của gần như mọi
  "offset sai" trong repo.

## Kiểm tra cuối

Ngày 2026-12-18, `cd tools && make test` chạy thành công cả hai suite host;
đối chiếu macro trong source không có tham chiếu OFF/POSE/HP chưa định nghĩa.
Grep các API/offset path cũ và không dùng (`FFApproxHeadHeight`, `OFF_REP_HP`,
`OFF_BONE_SCAN_*`, `dropVP`) không còn kết quả trong `Sources/`. Đây chưa phải
build Theos/iOS hay test runtime trong trận.
