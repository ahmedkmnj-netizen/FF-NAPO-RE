# PHÂN TÍCH SÂU — 2026-12-19

Tài liệu này là kết quả đọc **toàn bộ** hai mã nguồn + đối chiếu **trực tiếp** với
`dump.cs` (80 MB) và `script.json` (232 MB) trong `dump.7z`.

```
Nguồn đối chiếu:  dump.cs     — 1.135.2, metadata v31.1 (17/12/2026)
                  script.json — StringLiteral table + method metadata
Nguồn code:       jsjsjwieje658-spec/FF-NAPO-RE        (NAPOESP.app, đọc/ghi memory)
                  mkiw1464-debug/hshshhzhzhzhzbz       (FFEX.framework, inject dylib)
```

---

## 0. TL;DR — ba lỗi gốc, không phải một

| # | Triệu chứng người dùng báo | Nguyên nhân gốc (đã xác minh bằng dump) | Sửa |
|---|---|---|---|
| 1 | "aim không tìm vị trí thật của đầu địch, cứ aim về một chỗ khác" | `headPos` **luôn** = `worldPos + 1.62 m`. Không có nguồn bone nào đọc được → aim có **input là hằng số**, math đúng nhưng dữ liệu sai. | `FFBoneSolver` — đọc đúng dictionary bone của game, key `bone_Head` |
| 2 | "offset bone head không tìm thấy" | Tên bone của Free Fire **không phải** rig Unity chuẩn (`Bip001 Head`) mà là rig UMA: `bone_Head`, `bone_Neck`, `bone_Spine01` (bằng chứng: `script.json` → `StringLiteral_bone_Head`, `StringLiteral_bone_Neck`, …). Matcher cũ viết cho rig Unity nên **không bao giờ** khớp. | chuẩn hoá lại matcher + `FFBoneChestScore` |
| 3 | "tâm game bắt vào người rồi thì aimbot không lên đầu nữa" | Aim assist của chính game (`Player.m_AimAssist @0x6B8`, `EAimAssist`) khoá tâm vào **collider thân**. Mỗi frame game tự suy lại hướng nhìn từ target đó, nên mọi giá trị ghi từ ngoài vào đều bị ghi đè hoặc bị "kéo" về thân. | `FFAimCore` — tắt aim assist bằng **cờ của chính game** (`GameModeSetting.BanAimAssist @0xC8`) + `Player.SetEAimAssitMode(AllOff)` |

---

## 1. Kiến trúc repo FF-NAPO-RE (đọc sâu)

### 1.1 Luồng chạy thật

```
FFEntry.m  (constructor)
  └─ FFMemory.attachToPID(findFreeFirePID())        ← task_for_pid + vm_read/vm_write
  └─ FFGameReader.resolve()                          ← metadata scan (classScan)
       ├─ beginFrameVP()  → VP matrix 16 float       (ESP dùng để project)
       ├─ updatePlayers() → NSArray<FFPlayer*>       (2 Hz: HP, roster, alive)
       └─ refreshFrame()  → pos/HP từng frame
  └─ FFCheat.tick()      33 ms  → ESP draw
  └─ FFCheat.aimTick()   16 ms  → aimTickWork()  (queue riêng)
```

**Điểm quan trọng nhất về kiến trúc** — và nó quyết định toàn bộ cách sửa:

> `NAPOESP.app` chạy **NGOÀI** tiến trình Free Fire (`task_for_pid` + `vm_read`).
> `FFCore.mm` có sẵn API IL2CPP (`il2cpp_domain_get`, `il2cpp_class_from_name`, …)
> nhưng các hàm đó **chỉ gọi được khi code nằm TRONG process**
> (tức là khi build theo kiểu dylib như repo `hshshhzhzhzbz`).
> Từ app ngoài, mọi thứ chỉ có thể là **đọc/ghi memory + suy luận offset**.

Vì thế mọi bản sửa "gọi hàm của game" đều vô nghĩa với app ngoài — trừ khi code
được viết để **tự bật khi phát hiện đang chạy in-process**. Đó chính là cách
`FFManaged` được viết trong bản này: có `dlsym` thì dùng, không có thì im lặng
trả `NO` và rơi về đường memory thuần.

### 1.2 Vì sao bone chưa bao giờ đọc được (chuỗi 20 lần sửa trước)

`docs/DEEP_ANALYSIS.md` + 12 file `FIX_*.md` ghi lại 173 vòng sửa. Đọc lại thì
thấy một mẫu lặp: **mỗi lần lại thử một nguồn "vị trí đã bake" khác**, và cả 5
nguồn đều rỗng/null trên avatar remote:

| Nguồn đã thử | Kết quả trên máy |
|---|---|
| `Entity+0x48 m_cachedTransformNodeDic` | `dict=0` cho **mọi** avatar remote |
| `UMAData+0x138 → skeleton` | `uma=0` |
| `AvatarPropManager+0xB0 m_ParentHead` | `node=0` |
| `Player+0x2580..0x25C0` (9 × ITransformNode) | có pointer, nhưng toạ độ đọc ra **trùng root/0** |
| matrix tree / `posExtFull` | luôn trả về **avatar root** (dy = 0.00 cho mọi bone) |
| native wallet `Transform+0xNN` | zeros / identity |

Kết luận đúng mà tài liệu #173 đã đi tới: *"skeleton has no world positions"* —
**đúng** cho hướng tiếp cận "đọc vị trí đã tính sẵn", **sai** cho hướng tiếp cận
"đọc node rồi tự tính vị trí".

### 1.3 Cái dump thật sự chỉ ra

```
dump.cs:1337350   protected Player.JOACEPLLDFP EODMMLFFFEK;      // Player+0x16B8
dump.cs:1332564   public class JOACEPLLDFP
                      private Dictionary<string, Player.ADMNGLOGIDL> OBLMHDPLIMA;  // +0x10
dump.cs:1332529   public class ADMNGLOGIDL : ITransformNode
                      private Transform <HPPOGHMAJMN>k__BackingField;               // +0x10
                      private List<Transform> IMHLELEJFHA;                          // +0x18
```

Đây là **cache bone theo TÊN của chính game** — cùng dictionary mà
`Player.GetTransformNode(string)` (dump.cs:1346025) duyệt.

Và tên khoá là gì? `script.json`, bảng `StringLiteral`:

```
StringLiteral_bone_Root      = "bone_Root"
StringLiteral_bone_Hips      = "bone_Hips"
StringLiteral_bone_Pelvis    = "bone_Pelvis"
StringLiteral_bone_Spine     = "bone_Spine"
StringLiteral_bone_Spine01   = "bone_Spine01"
StringLiteral_bone_Neck      = "bone_Neck"
StringLiteral_bone_Head      = "bone_Head"        ← ĐÂY
StringLiteral_bone_LeftClav / bone_RightClav / bone_LeftArm / bone_RightForeArm …
```

Ngoài ra `dump.cs:1346032` còn có `GetTransformNode(Dictionary<string,
Action<Player.ADMNGLOGIDL>>)` và trong string table có
`"@UIAvatarWindow CalcChatBubblePos(): bone_Head not Found!!!"` và
`"BigHeadComponent no find bone_Head gameobject in entity"` → xác nhận lần 2:
game tự lookup **`bone_Head`** trên entity.

Vậy: node head **đọc được bằng memory thuần** (chỉ là con trỏ), chỉ có **vị trí
thế giới** của nó mới là bài toán khó.

---

## 2. Bản sửa bone — hai đường, tự chọn

### 2.1 Đường A (in-process / dylib): gọi `get_position()`

```
dump.cs:2125879  public class Transform : Component
dump.cs:2125909      public Vector3 get_position() { }   // RVA 0x8D99E5C
```

`FFManaged.mm` resolve method này bằng `il2cpp_class_get_method_from_name`
(class `UnityEngine.Transform`, 0 args) và lấy thân hàm qua
`Il2CppMethodInfo.methodPointer` — **member đầu tiên** của struct trong mọi bản
libil2cpp, nên không phụ thuộc layout version.

Trước khi gọi, có cổng an toàn: `UnityEngine.Object.m_CachedPtr @ +0x10` phải là
con trỏ hợp lệ (object đã bị destroy thì field này = 0) → không bao giờ gọi
managed trên một node chết.

Chuỗi lấy head:

```
Player+0x16B8 → +0x10 (Dictionary<string, ADMNGLOGIDL>)
   → entry stride 0x18, key@0x08 (String), value@0x10
   → string == "bone_Head" (chuẩn hoá "bonehead")
   → ADMNGLOGIDL+0x10 = UnityEngine.Transform*
   → Transform.get_position()  = TOẠ ĐỘ ĐẦU THẬT, có animation
```

Dictionary được duyệt đúng theo layout thật (`_entries@0x18`, `_count@0x20`,
`Entry = {hash@0, next@4, key@8, value@0x10}`) — không dùng `_keys@0x38 /
_values@0x40` (đó là **object** `KeyCollection`/`ValueCollection`, thường NULL).

### 2.2 Đường B (external / app ngoài): tự compose từ hierarchy

Unity **không** cache world position cho transform con. Nó compose:

```
world_i = world_parent + R_parent * (localPos_i * localScale_i)
R_i     = R_parent * localRot_i
```

nên `FFBoneComposeWorld()` (`Sources/FFBoneSolver.mm`, mục "NATIVE TRS CHAIN
COMPOSER") làm đúng việc đó:

1. **học offset** (không đoán, kiểm chứng bằng hành vi):
   * `localPosition` của **root** = world position của root → offset nào cho
     triplet ≈ `rootWorld` đã biết thì đó là offset thật;
   * `localRotation` = quaternion đơn vị (|q| ≈ 1);
   * `localScale` = (1,1,1) với rig avatar;
   * `parent` = offset mà đi theo nó từ một bone sẽ **kết thúc đúng tại root**
     trong ≤ 40 bước.
2. **đi ngược** bone → root để lấy chain, rồi **compose xuôi** root → bone.
3. **kiểm chứng kết quả**: phải nằm trong cột thân (cao 0.6…2.4 m so với chân,
   lệch ngang ≤ 1.2 m). Sai → bỏ, dùng fallback.

Bước 3 là mấu chốt: nó biến "đoán offset" thành bài toán **tự kiểm chứng**, nên
một offset sai không thể âm thầm đẩy aim xuống đất như các bản trước.

### 2.3 Thứ tự nguồn trong `refreshHeadFor` (mới)

```
0. FFBoneSolver  (Player+0x16B8 dict → get_position | TRS compose)   ← MỚI
1. p.headNode   (node đã resolve, ffBoneWorld cũ)
2. sHeadNodeOff (auto-scan cũ)
3. UMA skeleton (name-keyed)
4. Player node slots 0x2580.. / 0x718..
5. pose table  (1.62 / 1.10 / 0.75 …)   ← cuối cùng, không còn là mặc định
```

Log mới (mỗi entity, 15 s/lần, đổi nguồn là log ngay):

```
HEAD[1] <tên> key=bone_Head h=1.58m keys=94 node=0x2B4C0000
```

`HEAD[1]` = dictionary `Player+0x16B8`; `HEAD[2]` = `Entity+0x48`;
`HEAD[3]` = UMA skeleton. Nếu không thấy dòng này thì log
`bones[..]`/`headNode reject` cũ sẽ nói vì sao.

---

## 3. Bản sửa AIM — "tâm bắt vào người rồi thôi lên đầu"

### 3.1 Aim assist của game nằm ở đâu (dump)

```
dump.cs:1336528   public PAANDJMBFPK m_AimAssist;        // Player+0x6B8
dump.cs:1336537   private EAimAssist AEMKEONCNGA;        // Player+0x6E0
dump.cs:439315    public enum EAimAssist { AllOn=0, OffOnSighting=1, AllOff=2 }
dump.cs:1340346   public void SetEAimAssitMode(EAimAssist)      // (typo của game)
dump.cs:1491221   internal interface PAANDJMBFPK
                     Quaternion KIFPFIOEHCD(Quaternion, Quaternion, weapon, out bool)
                     ↑ hàm này TRẢ VỀ hướng đã bị assist bẻ lại
dump.cs:337432    internal class GameModeSetting
dump.cs:337506        public readonly bool BanAimAssist;   // +0xC8
dump.cs:376622    MatchGame.m_GameModeSetting;              // +0x98
dump.cs:374842    public static GameModeSetting GameFacade.CurrentGameModeSetting()
```

`KIFPFIOEHCD(cur, want, weapon, out changed)` chính là chỗ game bẻ hướng aim —
và nó bẻ về **target mà assist đang giữ** (collider thân). Vì vậy:
* ghi đè quaternion mỗi tick → bị bẻ lại mỗi tick;
* càng bắn lâu, tâm càng "dính" thân.

### 3.2 Cách tắt đúng (không patch code, không hook)

`FFAimCoreAssistOff()` làm 3 việc, lặp lại mỗi 2 s (vì `GameModeSetting` được
thay khi vào trận / đổi chế độ):

1. `GameModeSetting.BanAimAssist @ +0xC8 = 1` — cờ mà **chính game** đọc trước
   khi chạy assist.
2. `Player.SetEAimAssitMode(EAimAssist.AllOff)` — qua IL2CPP (nếu in-process).
3. `Player+0x6E0 (AEMKEONCNGA) = 2` — ghi trực tiếp, dùng được cả khi external.

Hết assist → tâm không bị "bắt" vào thân nữa, và vòng lặp camera sẵn có
(`camRotDriveYaw`) mới có thể kéo tâm lên đầu.

### 3.3 Kênh aim (mới)

```
channel 1  Player.SetAimRotation(q, true)   → qua IL2CPP (in-process)
channel 2  ghi m_CurrentAimRotation @0x1C94 + bump CallSetAimRotationCount @0x890
channel 3  camera yaw/pitch loop (đã có, giữ nguyên)
```

Quaternion dựng theo đúng convention Unity (`Euler(pitch, yaw, 0)`, YXZ,
pitch dương = nhìn xuống):

```
yaw   = atan2(dx, dz)
pitch = -atan2(dy, |dxz|)
q = (cos(hy)·sin(hp), sin(hy)·cos(hp), −sin(hy)·sin(hp), cos(hy)·cos(hp))
```

### 3.4 Silent aim (mới)

`FFAimCoreAimAt(..., silent=YES, firing)`:
* chỉ ghi khi trigger đang bấm;
* lưu quaternion gốc trước khi ghi (`m_CurrentAimRotation`);
* `FFAimCoreEndTick()` trả lại giá trị gốc sau ~50 ms.

Nghĩa là: **hướng đạn = đầu địch**, còn **hướng nhìn (tâm) không xoay** — đúng
semantics silent aim mà FFEX mô tả (FFEX chỉ `return` khi `aimSilent` bật, tức
là tắt aim; bản này làm thật).

---

## 4. Port 5 chức năng từ repo dylib (`hshshhzhzhzbz`)

### 4.1 Cơ chế của bản dylib

`FFEXCheat.m` (1.132.1) ghi **thẳng float vào `PlayerAttributes`**:

```c
// FFEX gốc
if (speedRun)   write(lp + 0x560,  speed * 2);         // Player.Speed
if (fastMedkit) write(attr + 0x17C, 5.0f);
if (fastFire)   write(attr + 0x15C, 3.0f);
if (aimSilent)  return;                                 // (thực ra là TẮT aim)
```

Vấn đề: `0x15C` / `0x17C` của `PlayerAttributes` **không phải** fire-time và
medkit-time — trong dump hiện tại chúng là `DamageAdditionScale` và
`BuffWeaponReloadScale`. Nên bản port **giữ nguyên tinh thần** (ghi field
`PlayerAttributes` của local player) nhưng **nhắm đúng field mà TÊN nói đúng
việc**, và ép qua `Player+0x7E8` (offset `PlayerAttributes` của 1.135.2).

### 4.2 Bảng port (dump-verified)

| Chức năng | Field thật (dump) | Offset | Ghi |
|---|---|---|---|
| Speed x2 | `PlayerAttributes.RunSpeedUpScale` | `Attr+0x2C8` | `mult` (1.0–4.0) |
|  | `Player.Speed` | `Player+0x5D8` | `base × mult`, chặn ≤ 30 |
| Fast fire | `PlayerAttributes.ShootNoReload` | `Attr+0x111` | `1` |
|  | `PlayerAttributes.ReloadNoConsumeAmmoclip` | `Attr+0x110` | `1` |
|  | `PlayerAttributes.BuffWeaponReloadScale` | `Attr+0x17C` | `0.05` |
| Fast medkit | `PlayerAttributes.Eighth_GP_InfiniteHealer` | `Attr+0x2B4` | `1` |
| Fast revive | `GameModeSetting.RescueAssistTimeRatio` | `GMS+0x10EC` | `1.0` |
|  | `GameModeSetting.TrapRescureTimeMS` | `GMS+0x680` | `0` |

```
Attr = Player.PPDMHPONIEF (PlayerAttributes*)  @ Player+0x7E8   (dump 1336570)
GMS  = MatchGame.m_GameModeSetting             @ MatchGame+0x98 (dump 376622)
```

Mọi write đều **snapshot trước – restore sau** (`FFFeatures.mm`): tắt toggle là
giá trị gốc được trả lại, không rò sang trận sau.

`FFFeaturesTick` chạy 10 Hz trên ESP tick (đây là config value, không phải
per-frame state).

### 4.3 Mức độ tin cậy (nói thẳng)

| Field | Tin cậy | Ghi chú |
|---|---|---|
| `RunSpeedUpScale`, `ShootNoReload`, `ReloadNoConsumeAmmoclip`, `BuffWeaponReloadScale`, `InfiniteHealer` | **CAO** — tên + kiểu + vị trí khớp dump, là cờ multiplier mà gameplay đọc mỗi frame | cần test trên máy để xác nhận tốc độ chạy thật |
| `BanAimAssist`, `AutoFireAvailable` | **CAO** | `readonly` chỉ ở mức C#, memory vẫn ghi được |
| `RescueAssistTimeRatio`, `TrapRescureTimeMS` | **TRUNG BÌNH** — đúng field, nhưng ngữ nghĩa "ratio" chưa được kiểm chứng hành vi | nếu revive không nhanh hơn, đó là field này, hãy log giá trị trước/sau |

Log kiểm tra:

```
features: speed=1 ff=1 med=0 rev=0 bits=0xFF attr=0x2B4xxxxx gms=0x2B8xxxxx
aimCore: assistOff=1 (mode setting 0x2B8xxxxx, wrote=0x7)
```

`wrote=0x7` = đã ghi được cả 3 kênh (mode setting bit1, SetAimAssitMode bit2,
field 0x6E0 bit4).

---

## 5. Bảng offset mới (đã thêm vào `Sources/FFOffsets.h`)

| Define | Giá trị | Nguồn trong dump |
|---|---|---|
| `OFF_MATCH_GAMEMODESETTING` | `0x98` | 376622 `MatchGame.m_GameModeSetting` |
| `OFF_GMSET_BAN_AIMASSIST` | `0xC8` | 337506 |
| `OFF_GMSET_AUTOFIRE_AVAILABLE` | `0xCF` | 337512 |
| `OFF_GMSEC_TRAP_RESCUE_MS` | `0x680` | 337863 |
| `OFF_GMSEC_RESCUE_RATIO` | `0x10EC` | 338559 |
| `OFF_PLAYER_AIMASSIST` | `0x6B8` | 1336528 |
| `OFF_PLAYER_AIMASSIST_MODE` | `0x6E0` | 1336537 |
| `OFF_ATTR_RELOAD_NO_CONSUME` | `0x110` | `PlayerAttributes` |
| `OFF_ATTR_SHOOT_NORELOAD` | `0x111` | |
| `OFF_ATTR_WEAPON_RELOAD_SCALE` | `0x17C` | |
| `OFF_ATTR_INFINITE_HEALER` | `0x2B4` | |
| `OFF_ATTR_RUNSPEED_SCALE` | `0x2C8` | |
| `OFF_ATTR_FALLING_SPEED_SCALE` | `0x2C4` | |
| `OFF_PLAYER_BONE_HELPER` | `0x16B8` | 1337350 |
| `OFF_BONE_HELPER_DICT` | `0x10` | 1332570 |
| `OFF_NODE_TRANSFORM` | `0x10` | 1332533 (`ADMNGLOGIDL.get_transform`) |

Kiểm tra chéo: `PlayerAttributes` bắt đầu bằng `APHCKJEAOHA @0x20` (back-ref tới
Player), `PPDMHPONIEF @0x7E8` đúng như bản cũ ghi `0x768` + 0x80 do lớp
`PlayerNetwork` mọc thêm field → **mọi offset cũ lệch đúng 0x80**, khớp với
`Speed 0x560 → 0x5D8`, `IsKnocked 0x1258 → 0x13C8`, `attr 0x768 → 0x7E8`.

---

## 6. File đã thêm / sửa

```
MỚI  Sources/FFManaged.h/.mm       cầu IL2CPP: get_position, SetAimRotation,
                                   SetEAimAssitMode, CurrentGameModeSetting
MỚI  Sources/FFBoneSolver.h/.mm    bone theo TÊN + TRS chain composer
MỚI  Sources/FFAimCore.h/.mm       tắt aim assist game + 3 kênh aim + silent aim
MỚI  Sources/FFFeatures.h/.mm      speed x2 / fast fire / fast medkit / fast revive
SỬA  Sources/FFBone.mm             rig UMA (bone_Head) + ChestScore
SỬA  Sources/FFGameReader.mm       refreshHeadFor: nguồn #0 = FFBoneSolver
SỬA  Sources/FFCheat.mm            aimTickWork: FFAimCore; tick: FFFeatures
SỬA  Sources/FFOffsets.h           +17 offset mới (có line number trong dump)
SỬA  Sources/FFConfig.h/.mm        5 setting mới (aimManagedWrite/aimSilent/
                                   aimKillGameAssist/fastFire/fastMedkit/fastRevive)
SỬA  Sources/FFMenu.mm             toggle mới + slider Speed x
SỬA  Makefile                      +4 file nguồn
```

---

## 7. Cần test trên máy (theo thứ tự)

1. **Bone có thật chưa?**
   Bật ESP, vào trận, xem log. Cần thấy `HEAD[1] … key=bone_Head h=1.5x`.
   * Không thấy → gửi log dòng `bones[..]` + `keys=...` (in ra tên bone thật của
     build máy bạn) → chỉ cần đổi 1 dòng trong `FFBone.mm`.
   * Thấy `HEAD[0]`/không thấy gì → dictionary chưa được fill ở frame đó, thử
     bật "Deep" (chưa có) hoặc gửi log `FFBoneKeysOfEntity`.

2. **Aim có lên đầu không?**
   Bật `Kill Game Assist` + `Aim via Game API`. Log phải có
   `aimCore: assistOff=1 … wrote=0x7`.
   Nếu `wrote=0x1` → chỉ ghi được mode setting (bình thường khi chạy external,
   vì `SetEAimAssitMode` cần in-process).

3. **MISC**: bật từng cái, xem `features: … bits=0x..`. `bits` phải có bit tương
   ứng mới là ghi được.

4. Nếu aim vẫn "dừng ở thân": gửi log `aimHead:` (mỗi 2 s) — nó in `head=` và
   `wp=` để biết `headPos` có bám đầu hay vẫn là `wp+1.62`.
