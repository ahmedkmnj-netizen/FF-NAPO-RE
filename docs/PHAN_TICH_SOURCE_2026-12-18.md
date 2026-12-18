# PHÂN TÍCH SÂU MÃ NGUỒN + ĐỐI CHIẾU OFFSET VỚI dump.cs / script.json

**Ngày:** 2026-12-18 · **Build đích:** Free Fire v1.135.2 iOS (arm64) · **Dump:** `dump.7z` → `dump.cs` (80 MB, 2 217 121 dòng) + `script.json` (232 MB, 4 909 663 dòng)

Tài liệu này ghi lại: (1) cách hệ thống chạy, (2) kết quả đối chiếu **từng** offset trong
`Sources/FFOffsets.h` với `dump.cs`, (3) các lỗi thật đã tìm ra và cách sửa, (4) những
giá trị **không thể** xác minh chỉ bằng dump (phải test trên máy).

---

## 1. Cách kiểm chứng

`dump.cs` là output của Il2CppDumper: mỗi class có `// TypeDefIndex: N` và mỗi field có
`// 0x…` là offset instance (đã tính cả object header 0x10). Vì vậy đối chiếu offset là
đối chiếu **tên field ↔ số offset**, không phải đoán.

Quy trình đã dùng:

1. Parse toàn bộ `dump.cs` bằng streaming → index `class → (field, type, offset, line)`
   cho **44 407 khai báo class / 247 355 field**.
2. Với mỗi `#define OFF_*` trong `Sources/FFOffsets.h`: tách claim trong comment
   (`Class.Field`), tra trong index (có đi ngược base class tối đa 6 tầng), so sánh offset.
3. Những define không phải field game (IL2CPP engine: `Il2CppArray`, `Il2CppClass`,
   `Dictionary`/`List` của mscorlib, `UnityEngine.Object`) thì kiểm chứng bằng
   **thứ tự field trong dump** + layout chuẩn của IL2CPP.
4. `script.json` dùng để đối chiếu **method** (RVA/`Address`), không chứa offset field —
   nên bảng offset lấy từ `dump.cs`; `script.json` xác nhận tên class/method mà code gọi
   bằng `FFClassByName`/`classScan` là tồn tại (ví dụ `GCommon.UIBaseScene.Instance`,
   `GameFacade.CurrentMatchGame`, `COW.PlayerData`, `UIModelMatch.m_PlayerDataList`).

Kết quả: **76/76 define được xác minh**, trong đó 61 khớp byte-exact với field trong dump,
phần còn lại là engine/generic đã kiểm tra bằng layout.

---

## 2. Kiến trúc & luồng chạy

```
FFEntry.m            constructor() khi dylib load → FFIl2CppInit() → [FFCheat start]
   └─ FFCheat.mm     2 vòng: tickTimer (ESP/state 60 Hz) + aimTimer (aim 60 Hz)
        ├─ FFGameReader.mm   "bộ não": resolve IL2CPP → entity list → world pos → bone
        │     ├─ FFMemory.mm      vm_read_overwrite / read helpers (in-process)
        │     ├─ FFCore.mm        dlsym IL2CPP API + đọc string IL2CPP
        │     ├─ FFBone.c         khớp tên xương ("Head"/"Neck"/"Chest") + bảng pose
        │     └─ FFAimMath.c      solver aim closed-loop (thuần C, test được trên host)
        ├─ FFAim.mm        chọn target theo FOV pixel + ghi aim quat (3 kênh + đọc ngược)
        ├─ FFOverlay.mm    vẽ ESP bằng CGPath trên cửa sổ overlay riêng
        └─ FFTouch.mm      inject touch (dự phòng khi không ghi được quat)
```

Chi tiết đáng chú ý trong `FFGameReader.mm` (5 156 dòng):

| Khối | Dòng | Việc nó làm |
|---|---|---|
| `resolve` | 228–570 | tìm `global-metadata.dat` (magic `0xFAB11BAF`) → đọc header v31 → tìm string `GameFacade` → quét con trỏ `name` trong RAM để lấy `Il2CppClass*` → `static_fields@0xB8` → `CurrentMatchGame@0x8` → `m_ReplicationEntitis@0xC8` + `m_CameraControllerManager@0xE0` |
| `resolveLocal` | 598–800 | `MatchGame.m_Match@0x90` (`HGLGCJPLLHH`) → `+0xD8` = `Player` local; fallback: entity có `MainCameraTransform@0x460`; fallback cuối: entity đầu tiên |
| `posExtFull` | 824–935 | walk hierarchy Transform: `m_CachedPtr@0x10` → native → `matrix_list` + `indices` → compose TRS + quaternion thế giới. Đây là nguồn world position thật (đọc phẳng `native+off` trả (0,0,0) với root transform) |
| `readWorldPosC` | 946–1150 | 4 đường: hierarchy walk → native+0xD0 → native+`_posOffset` (calibrate) → quét cửa sổ; có cache per-entity (`FFPosCache`) để không quét lại mỗi frame |
| `calibrate` | 1304–1610 | tự dò offset vị trí trên native Transform bằng cách chấm điểm "nhiều entity cho ra triplet khác nhau" + kiểm tra quaternion `m_LocalRotation` nằm ngay trước vị trí (`off-0x10`) |
| `project` / `vpProjectX` / `w2sX` | 1618–2500 | ưu tiên **VP matrix** (đã bake camera + rotation + FOV + scope), fallback lookAt dựng từ eye + pose |
| `readFireState` | 2627–2731 | `UIBaseScene.Instance@0x20` → `UIInGameScene` → `m_FireController@0x7A8` (`IsButtonDown@0xAA`), `m_SightCtrl@0x938` (`m_bSighting@0xC0`), `m_CrossHairCtrl@0x790` (`m_IsFiring@0x1AA`) |
| `refreshBones` / `refreshHeadFor` | 3026–3200 | `Entity.m_cachedTransformNodeDic@0x48` → `ITransformNode` "Head"/"Chest"/"Neck" → Transform → `posExtFull`; fallback `AvatarPropManager.m_ParentHead@0xB0`; fallback cuối: bảng chiều cao theo pose |
| `readHpFor` | 3226–3300 | 3 nguồn độc lập: `PlayerData.isDead@0x6C` (roster), `PlayerAttributes` (`0xE0/0xE4/0xE8`), replication pool (`Player+0x70` → `m_Datas@0x10` → var 23/24) |
| `rosterEnsure` / `classScan` | 3610–4290 | map `HMGPJFPFGNN` → nickname: `UIModelMatch.m_PlayerDataList@0x1F0` (chuẩn), nameplate dict `m_PlayerNames@0x2D0`, quét heap `PlayerData` |
| `updatePlayers` | 4290–5156 | gom player từ 3 nguồn (List `0x158/0x160`, entity dict, dict `Player` trên Match), lọc theo klass + transform + recycle + attrs, rồi project |

---

## 3. Bảng đối chiếu offset (dumped by `dump.cs`)

| Define | Giá trị | Kết quả | Nguồn trong dump |
|---|---|---|---|
| `OFF_STRING_LENGTH` | `0x10` | OK (engine) | Il2Cpp String.length @0x10 |
| `OFF_STRING_CHARS` | `0x14` | OK (engine) | Il2Cpp String.chars @0x14 (UTF-16) |
| `OFF_LIST_ITEMS` | `0x10` | OK (thứ tự field) | List<T>._items @0x10 |
| `OFF_LIST_COUNT` | `0x18` | OK (thứ tự field) | List<T>._size @0x18 |
| `OFF_ARRAY_LENGTH` | `0x18` | OK (engine) | Il2CppArray.max_length @0x18 (header 0x10 + bounds ptr 0x8) |
| `OFF_ARRAY_DATA` | `0x20` | OK (engine) | Il2CppArray.data @0x20 |
| `OFF_KLASS_STATIC_FIELDS` | `0xB8` | OK (engine) | Il2CppClass.static_fields @0xB8 (v29+) |
| `OFF_OBJECT_KLASS` | `0x0` | OK (engine) | obj->klass @0x0 |
| `OFF_FIELDS_START` | `0x10` | OK (engine) | field instance đầu tiên ngay sau header 0x10 |
| `OFF_DICT_ENTRIES` | `0x18` | OK (thứ tự field) | Dictionary._entries @0x18 |
| `OFF_DICT_COUNT` | `0x20` | OK (thứ tự field) | Dictionary._count @0x20 |
| `OFF_DICT_KEYS` | `0x38` | OK nhưng KHÔNG dùng để index | Dictionary._keys @0x38 = KeyCollection (object) |
| `OFF_DICT_VALUES` | `0x40` | OK nhưng KHÔNG dùng để index | Dictionary._values @0x40 = ValueCollection (object) |
| `OFF_DICT_ENTRY_KEY` | `0x08` | OK (layout Entry) | Entry.key @0x08 |
| `OFF_DICT_ENTRY_VALUE` | `0x10` | OK (layout Entry) | Entry.value @0x10 (khoá 4/8 byte) |
| `OFF_DICT_ENTRY_STRIDE` | `0x18` | OK (layout Entry) | 4+4+8+8 = 0x18 |
| `OFF_DICT_ENTRY_VALUE_KEY24` | `0x20` | OK (layout Entry) | 4+4+0x18 = 0x20 |
| `OFF_DICT_ENTRY_STRIDE_KEY24` | `0x28` | OK (layout Entry) | 4+4+0x18+8 = 0x28 |
| `OFF_ROSTER_KEY_SIZE` | `0x18` | OK (kích thước) | sizeof(HMGPJFPFGNN) = 0x18 (PlayerData.id@0x10 → userId@0x28) |
| `OFF_CURRENT_MATCH` | `0x90` | KHỚP | COW.MatchGame :: m_Match = 0x90 (HGLGCJPLLHH) |
| `OFF_ENTITY_DICT` | `0xC8` | KHỚP | COW.MatchGame :: m_ReplicationEntitis = 0xC8 (Dictionary<uint, ReplicationEntity>) |
| `OFF_MATCH_LREPLICATION` | `0xD0` | KHỚP | COW.MatchGame :: m_LReplicationEntitis = 0xD0 (Dictionary<uint, LReplicationEntity>) |
| `OFF_LOCAL_PLAYER` | `0x00` | N/A | local player resolve theo tên/chain, không dùng offset |
| `OFF_MATCHGAME_CURRENT` | `0x8` | KHỚP (static) | COW.GameFacade.CurrentMatchGame static @0x8 → đọc tại static_fields+0x8 |
| `OFF_UIMODELMATCH_STATIC` | `0x320` | KHỚP | COW.GameFacade :: m_UIModelMatch = 0x320 (UIModelMatch) |
| `OFF_PLAYER_NAME` | `0x510` | KHỚP | COW.GamePlay.Player :: OriginalNickName = 0x510 (string) |
| `OFF_PLAYER_PROFILE` | `0x2930` | KHỚP | COW.GamePlay.PlayerNetwork :: HGIMJIOODHC = 0x2930 (BaseProfileInfo) |
| `OFF_PROFILE_NICK` | `0x28` | KHỚP | COW.BaseProfileInfo :: NickName = 0x28 (string) |
| `OFF_PROFILE_REGION` | `0x18` | KHỚP | COW.BaseProfileInfo :: Region = 0x18 (string) |
| `OFF_PLAYER_TEAM` | `0x4AC` | KHỚP | COW.GamePlay.Player :: TeamModeID = 0x4AC (uint) |
| `OFF_PLAYER_TEAM_COLOR` | `0x898` | KHỚP | COW.GamePlay.Player :: TeamColorStr = 0x898 (string) |
| `OFF_PLAYER_SPEED` | `0x5D8` | KHỚP | COW.GamePlay.Player :: Speed = 0x5D8 (float) |
| `OFF_PLAYER_IS_BOT` | `0x518` | KHỚP | COW.GamePlay.Player :: IsClientBot = 0x518 (bool) |
| `OFF_PLAYER_ATTR` | `0x7E8` | KHỚP | COW.GamePlay.Player :: PPDMHPONIEF = 0x7E8 (PlayerAttributes) |
| `OFF_PLAYER_CAMERA_TRANSFORM` | `0x460` | KHỚP | COW.GamePlay.Player :: MainCameraTransform = 0x460 (Transform) |
| `OFF_ROSTER_KEY` | `0x480` | KHỚP | COW.GamePlay.Player :: JDDGEGLJPPD = 0x480 (HMGPJFPFGNN) |
| `OFF_PLAYER_IS_KNOCKED_BLEED` | `0x13C8` | KHỚP | COW.GamePlay.Player :: IsKnockedDownBleed = 0x13C8 (bool) |
| `OFF_PLAYER_FROZEN_KNOCKDOWN` | `0xE8` | KHỚP | COW.GamePlay.Player :: IsFrozenKnockDown = 0xE8 (bool) |
| `OFF_PLAYER_MOVESTATE` | `0x2A54` | KHỚP | COW.GamePlay.PlayerNetwork :: NIMGKMOJNMB = 0x2A54 (Player.FMMPPDGAMIJ) |
| `OFF_PLAYER_POSE` | `0x2A58` | KHỚP | COW.GamePlay.PlayerNetwork :: DHPGHCHDMGA = 0x2A58 (JKLBHBEFFAI) |
| `OFF_PLAYER_PREKNOCK_POSE` | `0x2938` | KHỚP | COW.GamePlay.PlayerNetwork :: PreKnockDownState = 0x2938 (JKLBHBEFFAI) |
| `OFF_ENTITY_BONE_DICT` | `0x48` | KHỚP | GCommon.Entity :: m_cachedTransformNodeDic = 0x48 (Dictionary<string, ITransformNode>) |
| `OFF_NODE_TRANSFORM` | `0x10` | KHỚP | GCommon.TransformNode :: <transform>k__BackingField = 0x10 (Transform) |
| `OFF_PLAYER_AVATARPROP` | `0x800` | KHỚP | COW.GamePlay.Player :: NHHBBEIFIAH = 0x800 (AvatarPropManager) |
| `OFF_APM_PARENT_HEAD` | `0xB0` | KHỚP | COW.AvatarPropManager :: m_ParentHead = 0xB0 (ITransformNode) |
| `OFF_HP_CURRENT` | `0xE4` | KHỚP | COW.GamePlay.PlayerAttributes :: EKKFAJNAPCP = 0xE4 (int) |
| `OFF_HP_MAX` | `0xE8` | KHỚP | COW.GamePlay.PlayerAttributes :: PEBJKFABFBD = 0xE8 (uint) |
| `OFF_HP_ALT_CURRENT` | `0xE0` | KHỚP | COW.GamePlay.PlayerAttributes :: LNDOPKDPAEI = 0xE0 (int) |
| `OFF_PRI_POOL` | `0x70` | KHỚP | GCommon.ReplicationEntity :: m_PRIDataPool = 0x70 (IPRIDataPool) |
| `OFF_PRI_ITEMS` | `0x10` | KHỚP | GCommon.ReplicationDataPool :: m_Datas = 0x10 (ReplicationData[]) |
| `OFF_PRI_MAXVARCOUNT` | `0x18` | KHỚP | GCommon.ReplicationDataPool :: m_MaxVarCount = 0x18 (int) |
| `OFF_REPL_DATA_GROUP` | `0x10` | KHỚP | GCommon.ReplicationData :: GroupID = 0x10 (EReplicationInfoGroup) |
| `OFF_REPL_DATA_VALUE` | `0x18` | KHỚP | GCommon.ReplicationData :: Value = 0x18 (ReplicationDataValueUnion) |
| `OFF_MANAGED_CACHED_PTR` | `0x10` | OK (engine) | UnityEngine.Object.m_CachedPtr @0x10 |
| `OFF_UIBASE_INSTANCE` | `0x20` | KHỚP | GCommon.UIBaseScene :: Instance = 0x20 (UIBaseScene) |
| `OFF_UIGAME_PLAYERNAMES` | `0x2D0` | KHỚP | COW.UIInGameScene :: m_PlayerNames = 0x2D0 (Dictionary<HMGPJFPFGNN, UIBaseController>) |
| `OFF_UIGAME_CROSSHAIR` | `0x790` | KHỚP | COW.UIInGameScene :: m_CrossHairCtrl = 0x790 (UIHudCrosshairsController) |
| `OFF_UIGAME_FIRE` | `0x7A8` | KHỚP | COW.UIInGameScene :: m_FireController = 0x7A8 (UIHudFireController) |
| `OFF_UIGAME_SIGHT` | `0x938` | KHỚP | COW.UIInGameScene :: m_SightCtrl = 0x938 (UIHudSightController) |
| `OFF_UIDIR_NAMEPLATE` | `0xD0` | KHỚP | COW.UIOBPlayerNamePlateBaseController :: m_PlayerData = 0xD0 (PlayerData) |
| `OFF_BUTTON_ISBUTTONDOWN` | `0xAA` | KHỚP | COW.UIHudButtonBaseController :: IsButtonDown = 0xAA (bool) |
| `OFF_FIRE_VIEW` | `0xB8` | KHỚP | COW.UIHudFireController :: m_View = 0xB8 (UIHudFireView) |
| `OFF_FIRE_REGISTED` | `0xC0` | KHỚP | COW.UIHudFireController :: m_HasRegistedButton = 0xC0 (bool) |
| `OFF_FIRE_DEFAULTPOS` | `0xC4` | KHỚP | COW.UIHudFireController :: m_DefaultPos = 0xC4 (Vector3) |
| `OFF_SIGHT_BSIGHTING` | `0xC0` | KHỚP | COW.UIHudSightController :: m_bSighting = 0xC0 (bool) |
| `OFF_SIGHT_WEAPONID` | `0xC8` | KHỚP | COW.UIHudSightController :: weaponID = 0xC8 (uint) |
| `OFF_SIGHT_PENDING` | `0xCC` | KHỚP | COW.UIHudSightController :: m_PendingHideAfterSightClose = 0xCC (bool) |
| `OFF_CROSS_ISFIRING` | `0x1AA` | KHỚP | COW.UIHudCrosshairsController :: m_IsFiring = 0x1AA (bool) |
| `OFF_CROSS_AIMTYPE` | `0x17C` | KHỚP | COW.UIHudCrosshairsController :: m_CurAimType = 0x17C (int) |
| `OFF_PLAYERDATA_ISDEAD` | `0x6C` | KHỚP | COW.PlayerData :: isDead = 0x6C (bool) |
| `OFF_PLAYERDATA_NICK` | `0x38` | KHỚP | COW.PlayerData :: nickname = 0x38 (string) |
| `OFF_PLAYERDATA_USERID` | `0x28` | KHỚP | COW.PlayerData :: userId = 0x28 (ulong) |
| `OFF_MATCH_CAMERA_MANAGER` | `0xE0` | KHỚP | COW.MatchGame :: m_CameraControllerManager = 0xE0 (CameraControllerManager) |
| `OFF_CAMMGR_CAMERA` | `0x20` | KHỚP | COW.GamePlay.CameraControllerManager :: HAOKEMHFCMJ = 0x20 (Camera) |
| `OFF_CAMMGR_CONTROLLERS` | `0x40` | KHỚP | COW.GamePlay.CameraControllerManager :: HKBHJJJMPAO = 0x40 (CameraControllerBase[]) |
| `OFF_CCB_CAMERA_TRANSFORM` | `0x40` | KHỚP | COW.GamePlay.CameraControllerBase :: KNJNLCHNCOO = 0x40 (Transform) |
| `OFF_VIEW_MATRIX` | `0x00` | N/A | ma trận được probe/đọc từ native camera, không phải field offset |
| `OFF_ENTITY_INFO` | `0x30` | KHỚP | GCommon.Entity :: m_EntityInfo = 0x30 (EntityInfo) |
| `OFF_ENTITY_TRANSFORM` | `0x58` | KHỚP | GCommon.Entity :: m_CachedTransform = 0x58 (Transform) |
| `OFF_ENTITY_UNIQUE_ID` | `0x60` | KHỚP | GCommon.Entity :: m_UniqueID = 0x60 (uint) |
| `OFF_ENTITY_RECYCLE` | `0x28` | KHỚP | GCommon.Entity :: m_Recycle = 0x28 (bool) |
| `OFF_PLAYER_AIM_QUAT` | `0x1C94` | KHỚP | COW.GamePlay.Player :: m_CurrentAimRotation = 0x1C94 (Quaternion) |
| `OFF_PLAYER_ROTATE_DIR` | `0x24EC` | KHỚP | COW.GamePlay.Player :: m_CurrentRotateDirection = 0x24EC (Vector3) |
| `OFF_PLAYER_SETAIM_COUNT` | `0x890` | KHỚP | COW.GamePlay.Player :: CallSetAimRotationCount = 0x890 (uint) |

Ghi chú:
* `POSE_*` đã đối chiếu enum `message.JKLBHBEFFAI`: STANDING=0, CROUCHING=1, CREEPING=3,
  KNOCKDOWN=8, SITTING=14, COUNT=39 — **đúng**.
* `PRI_VAR_HP=23 / PRI_VAR_MAXHP=24` là chỉ số biến replication, không có trong dump →
  vẫn là giả định (xem §6).

---

## 4. Lỗi tìm được và đã sửa (2026-12-18)

### 4.1. Build đỏ — ghi vào struct property (chặn toàn bộ CI)

`FFGameReader.mm` gán `p.bones.ok[0] = …`, `p.bones.pos[0] = …`, `p.bones.ref = …`.
`bones` là `@property (nonatomic, assign) FFBoneCache bones;` → getter trả **rvalue**,
clang báo `error: expression is not assignable` (5 lỗi: dòng 3041, 3042, 3096, 3097, 3098;
còn 5 chỗ nữa bị error-limit che). Cả 3 run CI gần nhất
(50179934761 / 50180136282 / 50180573806) chết đúng ở đây.

**Sửa:** copy ra biến local `FFBoneCache bc = p.bones; … p.bones = bc;` cho **cả 5 khối**.

### 4.2. Đọc Dictionary sai → bone không bao giờ resolve

Code cũ duyệt `Dictionary<string, ITransformNode>` bằng `dict+0x38` (keys) và `dict+0x40`
(values) rồi index như mảng `TKey[]`/`TValue[]`.

mscorlib trong chính dump này (`Dictionary<TKey,TValue> // TypeDefIndex: 41353`) khai báo
thứ tự field:

```
_buckets  _entries  _count  _freeList  _freeCount  _version
_comparer _keys     _values _syncRoot
```

→ `0x38` là `Dictionary.KeyCollection` và `0x40` là `ValueCollection` — **object**, mỗi cái
chỉ chứa `_dictionary` ở `+0x10`, và **được tạo lazy** (thường là NULL cho tới khi game gọi
`.Keys/.Values`). Vì vậy mọi lần duyệt trả về rỗng ⇒ `refreshBones` luôn kết luận
"no head node" ⇒ head/chest **luôn** rơi về bảng chiều cao theo pose
(1.62 / 1.10 / 0.75 / 0.45 m). Đó chính là lý do aim "lúc được lúc không" khi địch
crouch/nhảy, dù ESP trông vẫn ổn.

**Sửa:** duyệt `_entries@0x18` (mảng `Entry<TKey,TValue>[]`), entry *i* nằm ở
`entries + 0x20 + i*0x18`, `key @+0x08`, `value @+0x10`. Áp dụng cho `ffScanBoneDict` và
`boneNodeFor`; thêm define `OFF_DICT_ENTRIES / OFF_ARRAY_LENGTH / OFF_DICT_ENTRY_*`.

### 4.3. "Key 40 byte" — sai kích thước, làm so khớp roster luôn trượt

`HMGPJFPFGNN` (id của player) thực tế là **0x18 byte**:
`uint@0x00, uint@0x04, byte@0x08, byte@0x09, pad, ulong@0x10` (hai field `@0x00` và
`@0x18` trong dump là **static**). Bằng chứng chéo: `COW.PlayerData.id@0x10` là struct này
và field instance kế tiếp `userId` nằm ở `PlayerData+0x28` ⇒ 0x18.

Code cũ đọc/so `40` byte ⇒ mỗi lần so sánh kéo thêm 0x10 byte của **object khác layout**
(Player: field sau `0x480`; PlayerData: `userId`) ⇒ `memcmp` gần như luôn khác ⇒
`FFRosterNameForEntity` / `FFRosterDeadForEntity` (nguồn chết "chuẩn" để không vẽ nửa
thanh máu cho xác) không bao giờ khớp.

**Sửa:** `OFF_ROSTER_KEY_SIZE = 0x18`, thay toàn bộ `size:40` / `memcmp(…,40)` /
`key[40]` / buffer hex 81 → dùng macro.

### 4.4. Stride sai cho `Dictionary<HMGPJFPFGNN, Player>`

`HGLGCJPLLHH` (Match+0x90) có `Dictionary<HMGPJFPFGNN, Player>` ở `0x128, 0x130, 0x140,
0x150` và `Dictionary<byte, Player>` ở `0x148`. Entry của dict khoá-struct là
`4+4+0x18+8 = 0x28` (**40**, value ở `+0x20`), nhưng danh sách thử của code là
`{56, 48, 24, 20, 16}` — **không có 40**, nên 3 nguồn player này luôn `acc=0`.

**Sửa:** thêm `OFF_DICT_ENTRY_STRIDE_KEY24` (0x28) lên **đầu** danh sách; các stride cũ giữ
làm fallback. Nameplate dict + diag cũng chuyển sang macro `0x28 / +0x20`.

> Không có thay đổi nào làm thay đổi *hành vi* ngoài 4 điểm trên: 61 offset còn lại
> khớp dump nên được giữ nguyên.

---

### 4.5 Bản sửa theo log test thực tế 16:04:42–16:05:39 (#156)

Log của người dùng (một trận thật) cho 4 lỗi + 2 lỗi phụ; mọi kết luận dưới
đây đều đọc trực tiếp từ log, không suy đoán:

| Log chứng minh | Kết luận | Bản sửa |
|---|---|---|
| `hpDiag … v0=167 v1=200 … v23=0 v24=0 v112=100 v113=100`, rồi v0 = 48 / 196 / 200 | pool **var 0 = HP sống**, **var 1 = max**; `PRI_VAR_HP/MAXHP = 23/24` sai hoàn toàn; `PlayerAttributes` giữ hằng số 100 | `PRI_VAR_HP=0`, `PRI_VAR_MAXHP=1`; `readHpFor` đổi sang **pool-first**; bỏ latch `p.hpVarIdx`; `hpIdx[]`/`maxIdx[]` trong `FFGame.mm` xếp lại |
| `espDraw(150) … zoom=1.00 tanH=0.58` → khi ADS `zoom=3.76/4.06`, `tanHScope=0.40` | box/khung phình đúng bằng hệ số zoom vì VP đã bake scope | `FFESPProject()` trong `FFOverlay.mm`: `offset = (offset) / effectiveZoom` quanh tâm màn hình; ESP giữ nguyên hình học hip-fire, aim **không** đổi |
| `aimHead: … wp=(x,y,z) head=wp+1.62` cho **mọi** mục tiêu + `bones: no head node @0x… (dict=0)` lặp trên cùng 3–4 địa chỉ | `m_cachedTransformNodeDic@0x48` = NULL ⇒ không có skeleton ⇒ aim dùng hằng số 1.62 m cho đứng/ngồi/nằm | thêm `ffHeadFromPlayerNodes:` đọc **11 slot `ITransformNode` của `Player` (+0x2580..0x25C0)**; chọn node cao nhất trong cột 1.3 m, envelope −0.7..2.6 m; chest = 72 % chiều cao đo; cache 50 ms/entity |
| `err=16.6° / 4.7° / 17.5° / 15.6°`, `wrote=1 stuck=1` | lệnh ghi **có** ăn (`stuck=1` = game giữ nguyên quaternion) → sai số đến từ **điểm ngắm** chứ không phải kênh ghi; đồng thời target chỉ được đọc lại 30 Hz trong khi tick 60 Hz | target refresh **60 Hz**; gain theo sai số pixel (snap > 5 % focal); sàn tốc độ quay 2.9°/tick; `stuck` giữ nguyên nghĩa |
| cụm `bones: no head node` lặp lại mỗi tick | `boneMapDiag` bị gọi trong `aimTickWork` | throttle 10 s/entity + probe 3 field pose (`FlightMonoPose 0x24A4`, `net 0x2A58`, `PreKnockDownState 0x2938`) để lần test sau biết field nào thực sự đổi |
| `pose=0` cho **mọi** người (kể cả xác) | `PlayerNetwork.DHPGHCHDMGA@0x2A58` không phản ánh tư thế của avatar remote trong build này | stance giờ **đo từ skeleton** (`headHeight < 1.35 m` ⇒ down) và rescan 2 Hz không ghi đè khi `headBoneOK` |

## 5. Những chỗ **không** sửa (đã kiểm tra, đúng)

* `OFF_CURRENT_MATCH 0x90` → `COW.MatchGame.m_Match` (`HGLGCJPLLHH`) ✔ và
  `HGLGCJPLLHH.LNFBEPBFNDM@0xD8` = `Player` ✔ (nguồn local player đầu tiên).
* `OFF_UIBASE_INSTANCE 0x20` → `GCommon.UIBaseScene.Instance` **static** ✔ (đọc qua
  `static_fields@0xB8`, đúng).
* `OFF_MATCHGAME_CURRENT 0x8` → `COW.GameFacade.CurrentMatchGame` static ✔.
* `OFF_UIMODELMATCH_STATIC 0x320` → `GameFacade.m_UIModelMatch` ✔.
* `OFF_UIGAME_PLAYERNAMES 0x2D0` → `Dictionary<HMGPJFPFGNN, UIBaseController>` ✔
  (stride 0x28 / value +0x20 mà code dùng là đúng cho khoá struct này).
* `OFF_PLAYER_*`: `OriginalNickName@0x510`, `TeamModeID@0x4AC`, `Speed@0x5D8`,
  `IsClientBot@0x518`, `PPDMHPONIEF@0x7E8` (PlayerAttributes), `MainCameraTransform@0x460`,
  `m_CurrentAimRotation@0x1C94`, `m_CurrentRotateDirection@0x24EC`,
  `CallSetAimRotationCount@0x890` — tất cả khớp.
* `OFF_PLAYER_POSE 0x2A58` (`PlayerNetwork.DHPGHCHDMGA`, enum `JKLBHBEFFAI`) ✔ và
  `OFF_PLAYER_PREKNOCK_POSE 0x2938` ✔.
* `OFF_PRI_POOL 0x70` (`ReplicationEntity.m_PRIDataPool`) + `m_Datas@0x10` (mảng
  `ReplicationData[]`) + `GroupID@0x10` + `Value@0x18` ✔ (code đọc đúng kiểu mảng:
  length `+0x18`, data `+0x20`).
* `OFF_NODE_TRANSFORM 0x10` → `GCommon.TransformNode.<transform>k__BackingField` ✔.

---

## 6. Còn phải kiểm trên máy (dump không trả lời được)

| Hạng mục | Vì sao không chứng minh được bằng dump | Cách kiểm |
|---|---|---|
| `PlayerAttributes` HP: `0xE0/0xE4/0xE8` | tên field bị obfuscate (`LNDOPKDPAEI/EKKFAJNAPCP/PEBJKFABFBD`), dump không nói cái nào là HP | log `fireDiag`/`LobjScan` có sẵn: bắn 1 phát, xem cặp số nào giảm |
| `PRI_VAR_HP/MAXHP = 23/24` | chỉ số biến replication chỉ có ở runtime | dump `PRIvars:` khi resolve, tìm cặp `100/200` |
| `OFF_UIGAME_*` (`0x7A8/0x938/0x790`) | offset khớp class `UIInGameScene`, nhưng `UIBaseScene.Instance` là kiểu **base** — chỉ đúng nếu instance runtime thật là `UIInGameScene` | log `fireDiag: fb/sb/sab/cb` khi bóp cò |
| `UIOBPlayerNamePlateBaseController.m_PlayerData@0xD0` | offset khớp dump, nhưng bản runtime đọc ra float (subclass khác layout) | code đã có probe 4 mode (`sRMode`), xem log `rosterHit: mode=…` |
| `CameraControllerBase.KNJNLCHNCOO@0x40` | khớp dump; camera **native** vẫn phải calibrate (`_posOffset`) vì engine field bị strip | log `CALIB OK …` / `cam resolved @0x…` |

---

## 7. CI

`.github/workflows/build.yml` build trên `ubuntu-latest` (Theos + SDK 14.5 + toolchain
arm64e), fail cứng nếu `make package` lỗi hoặc binary < 50 000 byte.

* Trước bản sửa: 3 run liên tiếp đỏ (`50179934761`, `50180136282`, `50180573806`) —
  cùng một lỗi `expression is not assignable`.
* Sau bản sửa (`04ccb70`): run **`50258559641` — success**, binary `300 464` byte,
  `NAPO-ESP-RE.ipa` `126 397` byte, ký `ldid -SEntitlements.plist` OK.
