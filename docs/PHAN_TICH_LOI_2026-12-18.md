# Phân tích lỗi & bản sửa — 2026-12-18

Tài liệu này giải thích **vì sao** 5 lỗi người dùng báo xảy ra, mỗi lỗi gắn với
đúng dòng code cũ (sai) và dòng code mới (sửa), kèm cách kiểm chứng trên máy
thật qua log. Bảng audit offset nằm ở `docs/OFFSET_AUDIT_2026-12-18.md`.

> Nguyên tắc chung rút ra sau khi audit: bản gốc **không** đọc xương thật. Nó
> lấy `worldPos + hằng số 1.6 m` rồi gọi đó là "đầu". Bốn trong năm lỗi (1, 3,
> 4, 5) chỉ là hệ quả khác nhau của đúng một sai lầm đó, cộng thêm một vòng lặp
> xác thực ma trận view-projection (VP) tự tham chiếu làm ESP chập chờn.

---

## Bảng tổng hợp

| # | Triệu chứng | Nguyên nhân gốc | Sửa ở đâu |
|---|---|---|---|
| 1 | ESP (kể cả ESP custom) khi bật scope: lúc được lúc không | Xác thực VP **vòng tròn** (`VP` được kiểm bằng cách so với `project()`, mà `project()` lại dùng chính `VP`) + blacklist VP 60 giây sau một streak lỗi ⇒ VP scoped hợp lệ bị từ chối lặp lại; đồng thời hệ số zoom bị nhân **hai lần** ở hai nhánh khác nhau | `beginFrameVP`, `w2sX:`, `project()`, `aimRadiusPxForFov:` |
| 2 | Thanh máu trên xác chết hiện ~50% thay vì rỗng | Đọc `Value` của `ReplicationData` (union 8 byte) như `int32` ⇒ đọc luôn 2 byte rác phía trên ⇒ **65536**; không dùng `PlayerData.isDead`; lúc chết game reset HP về mức của trạng thái gục | `readHpFor:`, `FFOverlay` (`corpse`) |
| 3 | Aimbot không bắn vào đầu, crosshair của game tự kéo xuống thân | Aim point không phải đầu thật; và giải **tuyệt đối** từ `eye → target` giả định tâm quay = mắt camera — trong TPS tâm quay nằm sau/vai nhân vật nên sai số hệ thống kéo crosshair về thân | `FFAimStepScreen` (vòng kín theo pixel), `FFCheat.mm` `aimTickWork` |
| 4 | Ngắm lệch sau khi nhảy; địch cao hơn → bắn dưới, địch thấp hơn → bắn trên, tỉ lệ với chênh cao | Chính là dấu hiệu của **sai điểm nguồn (pivot/eye)**: sai số góc ≈ Δh / d. Cộng thêm dấu pitch cố định | mắt camera thật + xương đầu local + vòng kín |
| 5 | Địch ngồi/nằm thì aimbot bỏ qua đầu | Bù trừ chiều cao là hằng số 1.6 m cho mọi tư thế; cổng FOV và điểm khoá dùng cùng điểm sai đó | xương sống thật + bảng `HH_*` theo `EPhysXPose` |

---

## 1. ESP chập chờn khi bật scope

### Cơ chế lỗi cũ

`w2sX:` có ba nguồn toạ độ: ma trận VP, `project()` có nhân `_adsZ`, và
`project()` dựng mắt từ aim quaternion. Ba nguồn cho ba kết quả khác nhau khi
đang ngắm, nên chỉ cần đổi nguồn là toàn bộ ESP nhảy.

Tệ hơn, `beginFrameVP` kiểm tra ma trận bằng cách so điểm chiếu với `project()`.
`project()` lại nhân `_adsZ` — hệ số này chỉ được cập nhật ở tần số 4 Hz qua
phát hiện cạnh ADS. Vậy là:

```
VP hợp lệ → so với project() (đã nhân zoom) → "lệch" → đánh dấu stale
        → chuyển sang project() (có zoom) → 4 Hz sau _adsZ đổi
        → "lệch" theo chiều ngược lại → dropVP
        → VP bị đưa vào blacklist ⇒ từ đó về sau chỉ còn nhánh dự phòng
```

Đó chính là "lúc được lúc không": người dùng bật/tắt scope làm trạng thái kẹt ở
hai phía của vòng lặp. ESP custom cũng dùng chung `w2sX:` nên chết theo.

### Bản sửa

`Sources/FFGameReader.mm` — `beginFrameVP`:

* Bỏ hoàn toàn so sánh vòng tròn và `dropVP`. Ma trận được kiểm bằng **tính chất
  nội tại**: 4 phần tử cột 1 có dạng `(a,0,0,0)`,`(0,b,0,0)`,`(0,0,c,0)`,`(tx,ty,tz,1)`;
  tỉ lệ tiêu cự `r1 = b/a` phải nằm trong `[1.0, 12]`; translation hữu hạn.
  → không phụ thuộc bất kỳ hàm nào khác.
* Khi ma trận hỏng: **giữ ma trận tốt cuối cùng thêm 400 ms** (`_vpGoodAt`), sau
  1.5 s mới thử dò lại. Thử lại **không** phạt gì — không có blacklist.

`w2sX:` còn đúng một nguồn:

```
_vpOK && !_vpStale  →  dùng VP
ngược lại           →  project() (mắt từ pose walk / xương đầu)
```

`project()` không còn nhân `_adsZ`; hệ số zoom chỉ còn ở `effectiveZoom`
(suy ra từ `r1 / tan(nửa FOV hông)`, tức là **đo** từ ma trận chứ không phải
chốt cứng theo cạnh ADS).

Cuối cùng, vòng FOV của aimbot trong overlay và bán kính dùng để quyết định
"mục tiêu nằm trong FOV" giờ gọi **cùng một hàm** `aimRadiusPxForFov:` — trước
đây vòng vẽ dùng một ước lượng 90°×`_adsZ`, còn bộ khoá dùng cùng ước lượng nhưng
với `_adsZ` khác giá trị, nên vòng vẽ và vùng khoá lệch nhau khi scoped.

### Kiểm chứng

Log `VP matrix @…` xuất hiện **một lần** rồi im; nếu có
`VP: matrix lost for 1.5 s → re-probing` thì ngay sau đó phải thấy lại
`VP matrix`. Không còn dòng `VP dropped (…) → lookAt fallback` treo vĩnh viễn.

---

## 2. Thanh máu trên xác chết hiện ~50%

### Cơ chế lỗi cũ

```c
// cũ
uint64_t repData = FFRead64(player + OFF_REP_HP);   // OFF_REP_HP == 0x00 (!)
p.hp = (int)FFRead32(repData + OFF_HP_CURRENT);
```

`OFF_REP_HP` bằng `0x00`, nên `repData` chính là **con trỏ Player**, và
`+0xE4` là một field bất kỳ. Còn ở nhánh replication, `ReplicationData.Value` là
**union 8 byte** nhưng payload chỉ là 16 bit thấp (group `UINT16`), đọc cả 8 byte
như `int32` cho ra `65536` — lớn hơn `maxHp` nên thanh máu bị kẹp ở giữa.

Cuối cùng, khi người chơi chết, game **reset `PlayerAttributes` về mức máu của
trạng thái gục** (100/200 ở chế độ sinh tồn). Vì vậy xác chết vẫn còn ~50% máu
"sống" trong struct, và không có cờ nào ngoài `PlayerData.isDead` nói rằng nó
đã chết.

### Bản sửa

`readHpFor:` (mới, ~15 Hz) hợp nhất ba nguồn và **kiểm tra tính hợp lý bằng số**:

| nguồn | cách đọc | điều kiện hợp lệ |
|---|---|---|
| A. roster | `FFRosterDeadForEntity` (`PlayerData.isDead @0x6C`) | bất kỳ khác 0 |
| B. HUD | `Player+0x7E8 → hp@0xE4 / maxHp@0xE8` | `0 ≤ hp ≤ max ≤ 20000` |
| C. replication | `Pool.m_Datas[i].Value & 0xFFFF` | `0 ≤ x ≤ 20000` |
| tư thế | `PoseFor:` → `EPhysXPose` | `pose == 8 (KNOCKDOWN)` ⇒ đang gục |

```
charDead = rosterDead || (hp == 0 && maxHp > 0) || knocked
hp       = (attr ok) ? attr : pool ; nếu vẫn không đọc được → giữ giá trị cũ
maxHp    = attr max, nếu không có → pool max, nếu không → giá trị cũ
```

`FFOverlay.mm`: `BOOL corpse = p.charDead || dead;` → `b.dead = YES`,
`b.hpPct = 0`. Nghĩa là **xác chết luôn vẽ thanh rỗng**, không phụ thuộc con số
trong struct. Trạng thái gục (`knocked`) vẫn được vẽ (người vẫn còn trên màn
hình) nhưng thanh máu rỗng — đúng như yêu cầu "xác thì phải rỗng".

Điểm quan trọng: `p.alive` (dùng cho aim/ESP lọc) **không** bị hạ bởi `knocked`,
vì địch đang bò vẫn là mục tiêu hợp lệ; chỉ `rosterDead` hoặc `hp==0 && max>0`
mới loại.

### Kiểm chứng

6 dòng `hpCross: attr=… pool=… → hp=…/… pose=… dead=…` đầu tiên. Nếu `attr=-1`
liên tục nghĩa là `Player+0x7E8` chưa sẵn (entity remote chưa có attributes) —
khi đó nhánh pool phải có số. Nếu `dead=0` mà trên màn hình là xác → `isDead`
chưa đọc được, xem `FFRosterDeadForEntity`.

---

## 3 + 4. Aimbot bắn lệch, bị crosshair của game kéo xuống thân, trôi sau khi nhảy

Ba triệu chứng, một gốc: **giải tuyệt đối bằng quaternion**.

### Vì sao giải tuyệt đối sai

Code cũ tính hướng `eye → head` rồi dựng thẳng quaternion đích. Nhưng trong
game bắn TPS, phép quay aim **không** quay quanh mắt camera: nó quay quanh gốc
của rig (sau lưng, cao hơn vai ~0.2–0.4 m). Gọi `P` là tâm quay thật và `E` là
mắt, thì hướng đúng là `(T − P)` chứ không phải `(T − E)`. Sai số góc:

```
Δθ ≈ |E − P| · sin(φ) / |T − P|
```

* Khi cả hai đứng trên mặt đất, `|E−P|` gần như thẳng đứng và `φ` nhỏ → sai số
  nhỏ, aim "gần trúng" (đó là lý do lỗi không lộ ra lúc nào cũng thấy).
* Khi địch **cao hơn** → `sin(φ)` theo chiều ngược → phải bắn **dưới** đích.
  Khi địch **thấp hơn** → bắn **trên** đích. Sai số **tỉ lệ với chênh cao** —
  đúng nguyên văn mô tả của người dùng (lỗi 4).
* Sau khi **nhảy**, `|E−P|` đổi cả hướng lẫn độ lớn mỗi frame, mà quaternion được
  tính lại từ một `E` chỉ cập nhật ~30 Hz ⇒ aim trôi rồi bám lại (lỗi 4).

Ngoài ra một bước nhảy lớn bị **aim-assist của game** kéo ngược về thân: game
có snap dọc cột sống khi bắn, và một cú nhảy 5–10° trong 1 frame là đúng loại
chuyển động mà bộ lọc của nó coi là "giật" và kéo lại. Đó là hiện tượng "crosshair
của FF không cho kéo lên đầu" (lỗi 3).

### Bản sửa: vòng kín trong không gian màn hình

Thay vì đoán tâm quay, ta **đo** kết quả: chiếu chính điểm đầu của địch ra màn
hình bằng `w2sX:` rồi so với tâm crosshair. Sai số pixel này đã bao hàm **mọi**
sai lệch pivot / FOV / FOV động / zoom, nên nó không cần biết pivot ở đâu.

```
FFAimStepScreen(cur, tx, ty, cx, cy, fx, fy, gain, maxStepRad, signYaw, signPitch, out)
   dx = tx − cx ; dy = ty − cy
   |dx|,|dy| < deadbandPixel  → coi như đã trúng (không rung)
   angYaw   = −gain · atan(dx / fx)      (dấu do signYaw quyết định)
   angPitch = +gain · atan(dy / fy)      (dấu do signPitch quyết định)
   kẹp |ang| ≤ maxStepRad                (mặc định theo aimMaxTurnRate · dt)
   out = RotY(cur, angYaw) · RotX(cur, angPitch)
```

Vì sao hội tụ: mỗi tick sai số **giảm theo cấp số nhân** với hệ số `(1−gain)`
(đo được, không phải giả định), nên chỉ cần vòng lặp đo đúng dấu là nó tự bò về
điểm đầu dù pivot sai bao nhiêu. Khi sai số < ngưỡng, một bước **snap** (deadband)
xoá nốt vài pixel cuối — chống hiện tượng "dừng lại cách đích 2–3 px".

Ba chi tiết chống lỗi cũ:

1. **Tự chữa dấu**: nếu sai số pixel **tăng** liên tiếp trong khi ta đang ra lệnh
   giảm, đảo dấu (yaw và/hoặc pitch) — log
   `aim: residual growing → flipped aim convention`.
2. **Kẹp tốc độ quay** (`aimMaxTurnRate`) để bộ chống giật của game không kéo
   ngược; `aimSnapDeg` là deadband.
3. **Đường tuyệt đối chỉ còn là khởi động nguội** (chưa có ma trận VP trong
   ~1 frame đầu) — và nó dùng **mắt camera thật** (`camEye:`) hoặc xương đầu
   local, không dùng `worldPos + 1.6`.

Song song, `aimTickWork` giờ lấy **cùng một điểm** cho cả ba việc: cổng FOV,
kiểm tra khoá dính, và điểm ngắm — `p.headPos` (xương sống). Trước đây cổng FOV
dùng `worldPos + headH` còn điểm ngắm dùng `headPos`, nên một địch ngồi có thể
lọt cổng rồi bị ngắm ở chỗ khác.

### Kiểm chứng

Dòng `aim(150) lock: … err=…deg … wrote=… stuck=…` :

* `err` phải **giảm đơn điệu** trong ~10 tick khi `wrote=1`;
* `stuck=0` liên tục ⇒ game ghi đè quaternion → kiểm `aimRotateDirFallback`
  (đã bật mặc định) và `aimBumpCount`;
* `src=camPose` khi đứng, `src=headPos` khi pose walk hỏng;
* `offScr=1` nghĩa là điểm đầu chiếu ra ngoài màn hình — bình thường khi mục
  tiêu ở rìa; aim sẽ không step (tránh NaN).

---

## 5. Địch ngồi / nằm thì bỏ qua đầu

### Cơ chế lỗi cũ

`headH = FFApproxHeadHeight(knocked)`: một hàm nhận **bool** `knocked` và trả về
1.6 hoặc 1.1 — không hề biết `CROUCHING`, `CREEPING`, `SITTING`. Với `knocked`
lấy từ `0x13C8` (`IsKnockedDownBleed`) thì địch **nằm bò** (`CREEPING`) vẫn bị
coi là đứng ⇒ điểm "đầu" nằm trên không 0.8 m ⇒ ngoài cổng FOV hoặc aim vào
khoảng không.

### Bản sửa

1. Tư thế lấy từ `PlayerNetwork.DHPGHCHDMGA @0x2A58` (`JKLBHBEFFAI` — enum
   `EPhysXPose`, 39 giá trị). `FFBonePoseValid` chỉ nhận `0..38`.
2. Đường chính là **xương thật**: `Entity.m_cachedTransformNodeDic @0x48` →
   tên khớp `FFBoneNameIsHead` → `node.transform @0x10` → `Transform.position`.
   Cache theo entity (30 s) với fast-path chỉ đọc transform mỗi frame.
3. Khi không đọc được xương, bù trừ **theo tư thế** chứ không phải hằng số:

| tư thế | đầu (m) | ngực (m) |
|---|---|---|
| STANDING (0) | 1.62 | 1.30 |
| CROUCHING (1) | 1.10 | 0.85 |
| CREEPING (3) | 0.75 | 0.55 |
| SITTING (14) | 0.95 | 0.75 |
| KNOCKDOWN (8) | 0.45 | 0.30 |

4. Điểm ngắm theo `cfg.aimBone`: `0=head` (xương đầu), `1=chest`, `2=neck`
   (nếu không có neck thì lùi về head), `3=body` — tất cả đọc từ xương, không
   từ `worldPos`.

### Kiểm chứng

Log `bones: dict@0x… keys=[…] head=0x… chest=0x… neck=0x…` — nếu `keys` toàn
tên lạ, `FFBoneNameIsHead` không khớp: xem lại danh sách đen/allowlist trong
`Sources/FFBone.mm` (có unit test `tools/test_bone_names.c`). Quy trình resolve
là bone dictionary theo tên; nếu không có `Head` thì dùng `AvatarPropManager.m_ParentHead`
(đã xác nhận được triển khai tại `refreshBones:`); nếu cả hai thất bại thì dùng
pose-height table. Đã bỏ hẳn pointer hunt qua các dải field không được dump xác nhận.
Nếu log báo `bones: no head node …(pose fallback 1.10m)` thì bảng tư thế đang được
dùng — đúng như thiết kế, không phải điểm xương thật.

---

## Những gì đã xoá / không được khôi phục

| Thứ | Lý do |
|---|---|
| `OFF_BONE_HEAD/CHEST/BODY/NECK` (0x6D0–0x6E8) | 4 offset đó là `bool`, `HashSet<int>`, `EAimAssist`, class khác |
| `dropVP` + blacklist VP | gây vòng lặp accept → stale → drop (nguồn gốc lỗi 1) |
| Hệ số `_adsZ` trong `project()` / `lookAt` | nhân zoom hai lần, hai nguồn toạ độ lệch nhau |
| Đọc `Value` của `ReplicationData` như `int32` | union 8 byte, payload chỉ 16 bit thấp |
| `knocked = IsKnockedDownBleed @0x13C8` | đó là cờ chảy máu, không phải tư thế |

## Cấu trúc file sau khi sửa

| file | vai trò |
|---|---|
| `Sources/FFOffsets.h` | toàn bộ offset, mỗi dòng có chú thích `Class.field @offset` |
| `Sources/FFBone.h/.mm` | nhận dạng tên xương, tư thế → chiều cao (thuần C, có unit test) |
| `Sources/FFAimMath.h/.c` | quaternion + `FFAimStepScreen` vòng kín (thuần C, có unit test) |
| `Sources/FFGameReader.mm` | đọc entity, xương, tư thế, HP, camera, VP |
| `Sources/FFCheat.mm` | `aimTickWork` — chọn mục tiêu + step vòng kín |
| `Sources/FFOverlay.mm` | vẽ box/thanh máu/dấu đầu/vòng FOV |
| `tools/test_bone_names.c`, `tools/test_aim_math.c` | test chạy trên host (`make -C tools test`) |

Cách build lại: `make package` (Theos). Test phần toán học không cần Theos:
`cd tools && make test`.

## Trạng thái kiểm chứng cuối (2026-12-18)

- `cd tools && make test`: **all aim-math tests passed**, **all bone-name tests passed**.
- Cân bằng dấu ngoặc `{}`, `()`, `[]` trên 7 file nguồn đã sửa: **0 lệch**.
- Rà soát macro tham chiếu so với định nghĩa: **không có macro offset/pose/HP chưa định nghĩa**.
- Grep các tên đường cũ (`FFApproxHeadHeight`, `OFF_REP_HP`, `OFF_BONE_SCAN_*`, `dropVP`…): **không còn trong `Sources/`**.
- Bảng audit: **56/56 field-offset macro chính khớp dump.cs, 0 mismatch**; offset phụ và hằng số ABI/sentinel được tách riêng trong `OFFSET_AUDIT_2026-12-18.md`.

Đây là kiểm chứng host cho module C thuần và cấu trúc nguồn, không thay cho build
Theos/iOS hoặc xác nhận trong trận. Khi chạy thiết bị, xem log `bones: …` để biết
bone thật hay pose fallback, `hpCross: …` để so nguồn HP và `aim(150) lock: …`
để theo dõi residual/ghi aim. Chưa có xác nhận runtime từ thiết bị trong phiên này.
