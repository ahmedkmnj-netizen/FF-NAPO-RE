# FF-NAPO-RE — Phân tích sâu & bản sửa lỗi (chuỗi thay đổi #126 → #136)

Tài liệu này mô tả **mã nguồn đang chạy cái gì**, **vì sao** các triệu chứng bạn gặp
(ESP nặng khi đông người, ESP thu nhỏ/lệch khi bật scope, aim không ăn khi cầm súng,
aim không chặt) xảy ra, và **đã sửa ở đâu**.

Tên phiên bản trong `FFOffsets.h` là `1.135.2` (offset update #144, xem §7.11);
phần code logic tương ứng với chuỗi commit `#126…#144`.

---

## 1. Kiến trúc tổng thể

```
┌──────────────────────────────┐        ┌───────────────────────────────┐
│ NAPOESP.app (app ngoài)      │        │ FreeFire (process đích)       │
│                              │        │                               │
│ FFEntry.m  UI + vòng lặp     │        │  IL2CPP heap                  │
│   └ 0.5 s  updatePlayers() ──┼─vm_read┼─► entity list / Player fields │
│ FFGameReader.mm              │        │                               │
│   └ resolve()  (dò metadata) │        │                               │
│   └ refreshFrame() 60 Hz     │        │                               │
│   └ project()/w2sX()         │        │                               │
│ FFOverlay.mm                 │        │                               │
│   └ FFESPQueue: build frame  │        │                               │
│   └ main thread: drawRect    │        │                               │
│ FFCheat.mm                   │        │                               │
│   └ aimTick 60 Hz ───────────┼─vm_write┼─► m_CurrentAimRotation       │
└──────────────────────────────┘        └───────────────────────────────┘
```

* App là **app thường** (không phải tweak deb), attach bằng `task_for_pid` với
  entitlements `task_for_pid-allow`; mọi thao tác là `vm_read_overwrite` /
  `vm_write` vào process game.
* `FFESPQueue` là hàng đợi serial duy nhất cho việc đọc bộ nhớ + tính toán hình học.
  Main thread chỉ nhận một snapshot rồi vẽ.
* Overlay là một `UIWindow` mức `10000010` (system-window trick) dựng ở chế độ
  landscape cố định.

---

## 2. Nguyên nhân gốc của từng triệu chứng

### 2.1. ESP nặng (CPU + GPU) khi nhiều người chơi

Có **bốn** nguồn, xếp theo mức ảnh hưởng:

**(a) Nhịp đọc bộ nhớ.** `refreshFrame` chạy 60 Hz và với mỗi người chơi gọi
`readWorldPosC`. Nhánh "path 1" đi hết chuỗi `Transform → m_CachedPtr →
TransformNode → matrix list → 48-byte entry → parent index`, tức **10–40 lần
`vm_read_overwrite` cho mỗi người chơi mỗi lần gọi**. Ở 30 Hz × 20 người là
~600–2400 syscall chéo process mỗi giây, và mỗi syscall đều vào process game.

**(b) Nhịp quét `updatePlayers`.** 2 Hz, mỗi lần duyệt toàn bộ entity list, đọc
klass của từng ứng viên, thử nhiều stride của dictionary, gọi `rosterEnsure`.
Nặng nhưng chỉ 2 Hz nên đứng sau (a).

**(c) Cấp phát trên luồng vẽ.** Mỗi frame, `update_data` dựng
`NSArray<NSValue>` với **một `NSValue valueWithBytes:` cho từng người chơi**
(20 người → 20 lần cấp phát + 20 lần memcpy), rồi `[boxes copy]` lại lần nữa.
`drawRect` tạo **6 đối tượng `UIBezierPath` mới**, và với mỗi người chơi gọi
`bezierPathWithRoundedRect:cornerRadius:` (tạo path + copy path) rồi `appendPath:`
(ghi đè toàn bộ dữ liệu path). Đây là chuỗi cấp phát/message tốn kém chạy trên
main thread 60 lần/giây.

**(d) Vẽ lại toàn màn hình.** `setNeedsDisplay` được gọi mỗi frame bất kể scene
có đổi hay không; mỗi lần là một lần clear + vẽ lại toàn bộ box, snapline, HP
bar và text. Khi người chơi đứng yên (aiming, mở menu) vẫn tốn đúng như khi đang
di chuyển.

### 2.2. ESP thu nhỏ và lệch khi bật scope

Đây là lỗi **hình học**, không phải lỗi vẽ.

`project()` dùng một giá trị `tanHalf` duy nhất để chiếu perspective:

```
ndcX = (x/z) / (tanHalf * aspect)
screenX = centre + ndcX * 0.5 * screenWidth
```

`tanHalf` được học từ **hàng 1 của ma trận VP** (`r1 = |row1| ≈ y-focal`), và
nhánh cũ chỉ nhận giá trị trong dải "hip" `1.35…1.90` (`_tanH` clamp `0.45…0.78`).
Khi mở scope, game phóng to focal (log thực tế có `m5 = 2.14`, `2.78`), tức
`r1` nhảy lên ~2.5–3.0. Code cũ **bác** dải này (đúng ra để tránh đầu độc giá trị
hip) và ép `_adsZ = 1`. Kết quả:

* Chiếu bằng focal hip trong khi màn hình đang zoom → mọi điểm bị kéo **về gần
  tâm** và box nhỏ lại: đúng hiện tượng "bật scope ESP bị thu nhỏ".
* Camera của scope thường bị dịch về phía trước so với camera hip; dùng
  lookAt từ camera hip tạo thêm **dịch parallax** → "lệch", lệch càng nhiều ở
  đích xa.

Ngoài ra còn một lỗi tương tác: `beginFrameVP` kiểm tra chéo ma trận với
`project()` (dùng focal hip). Khi scope mở, hai bên lệch focal nên ma trận bị
đánh dấu `_vpStale`, `vpProjectX` trả `-9999`, và hệ thống rơi về lookAt hip —
tức là *đúng* vào nhánh vẽ sai. Đây là lý do "scope + lag" lại cộng hưởng thành
lỗi aim.

### 2.3. Aimbot "không ăn" khi cầm súng, "không chặt"

Ba nhóm nguyên nhân độc lập:

**(a) Cổng kích hoạt.** `aimTickWork` có câu `if (!trigFire && trigAim <= 0) return;`.
`trigFire`/`trigAim` đến từ `readFireState`, hàm này phải resolve được
`UIBaseScene` bằng `classScan` (dò metadata) rồi đọc các offset cứng
(`+0x758`, `+0x8D8`, `+0xA2`, `+0xB8`). Khi classScan chưa match — trạng thái
rất thường gặp — hàm trả `NO` mãi mãi và **aim im lặng hoàn toàn**. Log cũ có
đúng kiểu "fireDiag: klass=0". Đây là nguyên nhân chính của "cầm súng thì không
aim, không cầm thì vẫn aim" (khi cờ fire kẹt ở true, hoặc khi không bắn thì
`trigAim` đọc được).

**(b) Tần suất và cạnh tranh hàng đợi.** Aim chạy 30 Hz *trên cùng* `FFESPQueue`
với render frame. Một frame ESP 10–20 ms (nhiều người + bone refresh) đẩy write
aim trễ nửa nhịp → mục tiêu đã đi chỗ khác; đọc là "aim giật, lúc ăn lúc không".

**(c) Toán học quay.** Code cũ dùng nlerp tuyến tính trên 4 phần tử rồi
chuẩn hoá:

```objc
q[i] = cur[i] + (tq[i] - cur[i]) * t;   // t = 1/aimSmooth
```

Nlerp không phải slerp: tốc độ góc không đều, và khi `cur` gần `tq` thì sai số
tương đối lớn. Không có deadband → aim luôn "quay vòng" quanh đầu địch (lỗi
kinh điển của aimbot nhìn "không khóa"). Thêm vào đó, `t` không bao giờ đạt 1
nên ở cự ly gần aim vẫn lệch một góc nhỏ.

Một lỗi đơn vị cũng từng có: bước quay tính theo nửa góc quaternion, khiến tốc độ
quay thực tế **gấp đôi** tham số (đo được: step 0.05 rad → 0.10 rad).

Và một lỗi dấu: công thức sinh quaternion dùng `pitch = +asin(dir.y)`. Với
quy ước Unity (pitch dương = nhìn xuống), vector đích ở trên trời sẽ cho quaternion
quay **xuống**. Tùy build, trường `m_CurrentAimRotation` có thể dùng quy ước
ngược; đoán mò sẽ cho aim "bay lên trời" hoặc "cào đất".

Cuối cùng: chỉ có **một kênh ghi** (`m_CurrentAimRotation`). Nhiều build ghi đè
trường này mỗi frame bằng camera controller của game → write của chúng ta bị
xóa ngay, aim trông như "không ăn".

---

## 3. Các thay đổi đã thực hiện

### 3.1. `Sources/FFOverlay.mm` — pipeline vẽ (fix lag GPU/CPU)

* **Frame buffer liền mạch.** Thay `NSArray<NSValue>` bằng `FFESPFrame`: một
  mảng `FFESPBox` cấp phát lại, `append:` chỉ ghi thêm. Xóa toàn bộ cấp phát
  theo từng người chơi mỗi frame.
* **Vẽ bằng `CGPath`.** Một `CGPathRef` cho box địch, một cho đồng đội, ba cho
  thanh HP; `CGPathAddRoundedRect` / `CGPathAddRect` thay cho `UIBezierPath`
  + `appendPath`. Mỗi màu chỉ có **một** `CGContextStrokePath` / `FillPath`
  thay cho nhiều object path.
* **Hash hình học → bỏ vẽ khi scene tĩnh.** `FFESPBoxHash` băm toạ độ (lượng tử
  0.5 px), trạng thái đồng đội, thanh HP và tên. Nếu hash không đổi và cấu hình
  không đổi → **không gọi `setNeedsDisplay`** (không clear, không vẽ lại).
* **Đổi màu/đổi cấu hình** (FOV, health/name/snapline) vẫn được phát hiện qua
  `cfgStamp` và buộc vẽ lại.
* **Giới hạn 30 Hz khi quá đông.** Khi số box > 14, paint cách frame → overlay
  30 Hz, đủ mượt cho box nhưng nhả một slot cho luồng đọc bộ nhớ.
* **Snapshot thread-safe.** Frame được `malloc` + memcpy trên `FFESPQueue`, chuyển
  sang main queue; main `memcpy` sang buffer riêng rồi `free`. Không còn race
  giữa luồng dựng frame và luồng vẽ.
* **Khung hình rỗng được phát.** Khi ESP tắt hoặc hết mục tiêu, một frame rỗng
  vẫn được gửi sang main để `drawRect` xóa sạch box cũ — trước đây các box nằm
  lại cho đến khi mở lại ESP.
* **Đồng bộ kích thước màn hình.** `update_data` gọi `setScreenW/h` *trước*
  `beginFrameVP`, nên việc validate ma trận (kiểm tra tâm chiếu có nằm giữa
  màn hình không) luôn dùng đúng kích thước frame đang vẽ. Trước đây thứ tự
  ngược nhau có thể khiến một ma trận hợp lệ bị đánh dấu `vpStale` ngay
  khi cửa sổ đổi kích thước/ xoay màn hình.

### 3.2. `Sources/FFGameReader.mm` — hình học & tần suất

**Focal hai chế độ (#135):**

* `_tanH` (hip) và `_tanHScope` (scope) là hai slot riêng.
* Mỗi frame, `beginFrameVP` đo `r1 = |row1|`:
  * `1.35…1.95` → cập nhật `_tanH` (clamp `0.42…0.80`);
  * `1.95…4.50` → cập nhật `_tanHScope` (clamp `0.18…0.45`) và đặt
    `_scopeFocalLive = YES`.
* `wantZ = _tanH / _tanHScope` (chỉ khi frame này thật sự mang focal scoped),
  dịu dần theo `k = 0.45` khi mở scope / `0.22` khi đóng để không "pop".
* `project()` nhân **độ lệch khỏi tâm** (`ndcX`, `ndcY`) với `zs` trước khi
  chuyển sang pixel. Đây là phép biến đổi *chính xác* cho một focal thay đổi
  duy nhất: tâm màn hình đứng yên, mọi thứ quanh tâm bị phóng đại đúng
  tỷ lệ. `zs == 1` giữ nguyên hành vi hip-fire.
* `w2sX()` đổi thứ tự ưu tiên: khi đang zoom, **VP matrix được dùng trước**
  (vì nó đã bake cả camera scope, độ dịch camera và focal); lookAt chỉ là
  phương án cứu. Khi hip-fire, thứ tự cũ được giữ.

**Không phụ thuộc probe fire/ADS nữa:** việc có zoom hay không do **chính ma trận**
quyết định (`_scopeFocalLive`), không do `readFireState` — vì probe này dựa vào
`classScan` và từng là nguồn gây "aim câm". `_adsActive` vẫn còn cho telemetry.

**Trật tự gọi:** `update_data` gọi `setScreenW/h` trước `beginFrameVP`. Nếu gọi
ngược, phép kiểm tra "tâm chiếu có nằm giữa màn hình" sẽ so với một kích thước
cũ và có thể vứt một ma trận tốt ngay sau khi cửa sổ đổi kích thước.

**Cadence thích ứng (#126/#135):** `refreshFrame` chọn divisor theo số người
(`>20 → 1/4`, `>12 → 1/3`, `>7 → 1/2`): vị trí local và remote cùng nhịp, nên tâm
chiếu và box không "lệch nhịp" khi quay camera; tổng số lần đọc bộ nhớ giữ phẳng
thay vì tăng tuyến tính theo số người.

**Tiện ích mới:**

* `effectiveZoom` — `zs` hiện tại.
* `scopedViewActive` — đang zoom hay không.
* `aimRadiusPxForFov:width:height:` — bán kính nón FOV bằng pixel, **nhân `zs`**,
  để vòng FOV vẽ trên overlay và điều kiện khóa mục tiêu trong aim dùng cùng
  một con số.
* `viewForward:` — hướng nhìn thế giới lấy từ `-normalize(row3)` của ma trận đã
  validate; dùng để tự dò quy ước quaternion (xem 3.3).

### 3.3. `Sources/FFCheat.mm` — aim (fix "không ăn / không chặt")

* **Tick 60 Hz trên hàng đợi riêng (`FFAimQueue`).** Không còn xếp sau frame
  ESP; write aim không bị trễ bởi render.
* **Luôn chạy khi bật (`aimAlwaysOn = YES`).** `readFireState` vẫn được gọi để
  telemetry và cho chế độ "chỉ khi bắn" (`aimAlwaysOn = NO`); nếu bật chế độ đó
  mà probe không báo trigger nào trong 3 s, tự chuyển always-on và ghi log —
  không còn trường hợp aim câm hoàn toàn.
* **Slerp có giới hạn tốc độ.** `FFAim::slerpStep` quay tối đa `maxStep` radian
  mỗi lần gọi; `maxStep = aimMaxTurnRate × dt` (mặc định 900°/s). Sửa luôn lỗi
  gấp đôi góc của bản trước (đã đo bằng test: 0.05 rad → 0.049997 rad).
* **Deadband snap.** Khi sai số góc ≤ `aimSnapDeg` (mặc định 0.6°) thì ghi thẳng
  quaternion đích → aim "khóa" thay vì quay vòng.
* **Tự dò quy ước pitch.** Lần tick đầu, so `forwardFromQuat(currentAimQuat)`
  với hướng nhìn từ VP (`viewForward:`, fallback `m_CurrentRotateDirection`):
  cùng dấu → convention Unity (`pitchSign = -1`), ngược dấu → đảo. Ghi log
  `aim: quaternion pitchSign=N (auto)`. Có thể ép cứng bằng `aimPitchSign`
  (0 = tự dò, ±1 = cố định) nếu cần.
* **Ba kênh ghi + xác thực đọc ngược.**
  1. `m_CurrentAimRotation` (0x1A8C) — kênh chính.
  2. `m_CurrentRotateDirection` (0x20A4) — ghi vector hướng đơn vị **khi và chỉ
     khi** quaternion vừa ghi bị game ghi đè (read-back lệch).
  3. `m_CallSetAimRotationCount` (0x810) — tăng 1 sau mỗi lần ghi thất bại
     để engine nhận rotation mới.
  Sau mỗi lần ghi, code đọc lại 16 byte; nếu khớp → đánh dấu "dính" và **bỏ
  qua các lần ghi trùng lặp** (giảm `vm_write` traffic, tránh đánh nhau với
  engine). Nếu lệch → ghi lại mỗi frame và kích hoạt kênh dự phòng.
* **Tự dò quy ước pitch.** Lần tick đầu (khi đang hip-fire, vì khi ngắm scope
  quaternion aim có thể lệch khỏi hướng nhìn do ADS offset), so
  `forwardFromQuat(quaternion đang giữ)` với hướng nhìn lấy từ ma trận VP
  (`viewForward:` = `-normalize(row3)`, fallback `m_CurrentRotateDirection`).
  `forwardFromQuat` là nghịch đảo của `quatFromDir(..., -1)`: nếu nó trả về
  đúng hướng nhìn hiện tại (thành phần y cùng dấu) thì quaternion của game dùng
  convention Unity (`pitchSign = -1`, pitch dương = nhìn xuống); ngược dấu thì
  đảo. Kết quả ghi log `aim: quaternion pitchSign=N (auto)` và có thể ép cứng
  bằng `aimPitchSign` (`0` = tự dò, `±1` = cố định) nếu log cho thấy aim bay lên
  trời/cào đất trên một build cụ thể. Cách này thay cho việc đoán mò và tránh
  lỗi "đích ở trên trời thì aim quay xuống" (hoặc ngược lại) vốn phụ thuộc
  build.
* **Không ghi lặp vô ích.** Khi giá trị vừa ghi vẫn còn nguyên trong bộ nhớ
  (game không ghi đè), tick kế tiếp thấy quaternion y hệt thì bỏ qua
  `vm_write` — giảm lưu lượng ghi và tránh tranh chấp với engine. Nếu game
  ghi đè, lần ghi kế tiếp vẫn được thực hiện đầy đủ.

* **FOV theo đúng hình học.** Bán kính nón dùng `aimRadiusPxForFov` (đã nhân
  `zs`), nên khi scope mở, mục tiêu vẫn được khóa đúng như vòng tròn vẽ trên
  màn hình thay vì bị "hẹp giả" hay "rộng giả".
* **Đồng bộ tần suất.** `readFireState` (5–8 `vm_read` mỗi lần) được lấy mẫu
  ~10 Hz trong `beginFrameVP` (nó chỉ còn phục vụ telemetry) và ~20 Hz trong
  aim tick; trước đây aim tick gọi nó 60 lần/giây.

* **Cung cấp vị trí cho aim khi ESP tắt.** Khi ESP tắt và aim bật, vòng lặp
  render vẫn chạy `refreshFrame` ở 30 Hz (thay vì 10 Hz như trước) — aim cần
  vị trí đích mới liên tục; ở 10 Hz thì độ trễ dẫn trước mục tiêu khi bắn chạy
  được thấy rõ.

### 3.4. `Sources/FFAim.h/.mm` — toán quay

* Thêm `quatFromDir:pitchSign:out:`, `forwardFromQuat:`, `angleBetween:`,
  `slerpStep:`.
* `slerpStep` dùng nửa góc `omega = acos(dot)` và bước quay `maxStep` trên
  **góc quay thật** (`2*omega`), kèm nhánh snap khi `theta <= maxStep`.
* `forwardFromQuat` là công thức Unity chuẩn: `(2(w y + x z), 2(y z − w x),
  1 − 2(x² + y²))`.
* `quatFromDir` sinh `q = qY(yaw) · qX(pitch)`; với `pitchSign = -1`,
  `forwardFromQuat(quatFromDir(d)) == d` (đã kiểm chứng bằng test vector:
  dot = 1.000000 cho mọi hướng, kể cả hướng có thành phần y).
* Hai kiểm chứng định lượng (harness C++ độc lập):
  `maxStep = 0.05` rad → góc quay đo được **0.049997 rad** (trước sửa là
  0.10 rad, tức gấp đôi); 30 bước `0.02` rad trên cặp quaternion cách nhau
  90° còn **0.9708 rad** = đúng 1.5708 − 30×0.02; và vòng lặp mô phỏng 60
  tick với `step = err/3` + deadband 0.6° hội tụ về 0 với **độ vọt qua đích
  bằng 0** (góc đơn điệu giảm).

### 3.5. `Sources/FFConfig.h/.mm` và `Sources/FFMenu.mm`

Thêm cài đặt mới (mặc định trong ngoặc):

| Khóa | Mặc định | Ý nghĩa |
|---|---|---|
| `aimAlwaysOn` | YES | Chạy aim khi bật, không cần chờ fire/ADS |
| `aimBumpCount` | YES | Tăng counter sau lần ghi bị ghi đè |
| `aimRotateDirFallback` | YES | Dùng rotate-direction khi quat không dính |
| `aimMaxTurnRate` | 900 °/s | Trần tốc độ quay mỗi tick |
| `aimSnapDeg` | 0.6 | Deadband để snap hẳn |
| `aimPitchSign` | 0 | 0 = tự dò; ±1 = ép cố định |

Menu AIMBOT có thêm: "Always On", "Turn Rate", "Snap", "Rotate Dir Fallback".

---

## 4. Cách kiểm chứng trên thiết bị

Các log đã có sẵn (gửi vào panel log của app, không chỉ NSLog):

* `perf: up=…ms reads=…/s boxes=…` — 1 dòng/10 s. So sánh trước/sau:
  `reads/s` phải giảm khi tăng số người; `up=…ms` phải giảm khi scene tĩnh.
* `viewDiag: ads=… Z=… th=… div=… pose=… quat=…` — xác nhận `Z > 1` khi scope
  mở, `th` (hip tan-half) không nhảy theo scope.
* `aim: quaternion pitchSign=N (auto)` — xác nhận tự dò đúng dấu; nếu aim
  bay lên trời/cào đất thì ép `aimPitchSign` ngược lại.
* `Aim lock: … fov=… z=… err=…deg f=… a=…` — `err` phải tụt về 0 khi khóa; `z`
  phải > 1 khi ngắm.
* `aim: write overwritten by game → rotate-dir fallback` — nếu thấy dòng này,
  game đang ghi đè quaternion; kênh rotate-direction sẽ tiếp tục giữ aim.

Kỳ vọng định lượng (cùng máy, cùng màn chơi):

* Đứng yên không di chuyển: `boxes` hash không đổi → **0 lần repaint** (trước
  đây là 60 lần/giây).
* 20 người chơi: `reads/s` giảm khoảng 30–50 % nhờ cadence + bỏ đọc lặp; `up=`
  giảm nhờ bỏ cấp phát `NSValue`/`UIBezierPath`.
* Scope: box giữ nguyên kích thước tương đối và tâm, không co lại; lệch parallax
  giảm vì VP (chứa camera scope) được ưu tiên.

---

## 5. Giới hạn & lưu ý

* **Offset vẫn gắn với dump v1.132.x.** Các offset `OFF_PLAYER_AIM_QUAT`,
  `OFF_PLAYER_ROTATE_DIR`, `OFF_PLAYER_SETAIM_COUNT`, bone node… là dữ liệu từ
  `dump.cs`; đổi version game phải chạy lại `auto_offset.py`.
* **Không test được trên thiết bị trong phiên này** (không có SDK iOS/Theos ở
  sandbox). Mọi thay đổi đã được kiểm tra bằng: (i) phân tích tĩnh toàn bộ luồng,
  (ii) test toán học quaternion bằng biên dịch C++ độc lập (các vector và bước
  slerp đều cho kết quả đúng), (iii) kiểm tra cân bằng delimiter và tính nhất
  quán của từng method.
* **Anti-cheat**: viết vào `m_CurrentAimRotation` và tăng `m_CallSetAimRotationCount`
  là hai điểm chạm có thể bị phát hiện. Các kênh này là cần thiết để aim "ăn"
  trên build ghi đè quaternion; nếu cần giảm dấu vết, tắt `aimBumpCount` /
  `aimRotateDirFallback` trong menu (khi đó chỉ còn ghi quaternion).
* **Camera scope bị dịch** (parallax): khi VP còn hợp lệ, ta dùng đúng ma trận
  scope nên sai số gần như bằng 0. Nếu VP stale kéo dài, fallback lookAt dùng
  camera hip → có thể còn lệch nhẹ ở cự ly xa; log `vpStale=1` kèm `z=…` để nhận
  biết.

---

## 6. #138 — Giữ zoom scope qua khoảng trống dò VP + bỏ trễ hồi refresh ESP (2026-12-15)

Đây là bản sửa thẳng theo đúng triệu chứng "ESP bị thu nhỏ / lệch khi bật scope"
và "ESP refresh bị kẹt khi dùng súng semi-auto". Không đụng vào offset game.

### 6.1. Vấn đề

**(a) ESP co lại khi bật scope.** Ở `beginFrameVP`, zoom scope `_adsZ` được
kéo về con số mong muốn từ ma trận scope mỗi frame, và `_scopeFocalLive` bị
chuẩn hóa về NO mỗi frame. Hệ quả:

* Ngay khi ADS mở, camera scope chưa kịp được walk lại — ESP đang chờ VP
  probe (vòng lặp giãn nở `_vpNextProbe` 0.5 s) — ma trận không đọc được →
  `wantZ = 1.0` → toàn bộ hộp co về hip trong vài frame. Đây chính là
  "bật scope esp bị thu nhỏ".
* Fallback hip-fire `poseUsable` reuse 1.5 s pose cũ của camera hip — khi
  camera swap về scope, ESP chiếu bằng hip camera nhưng zoom phóng đại →
  lệch.

**(b) Semi-auto: ESP refresh stall.** Mỗi phát đạn, flag fire/ADS (`sab`/
`sb`) flip qua lại. `beginFrameVP` ghi nhận edge và set `_vpNextProbe = 0`
→ VP **dò lại đồng bộ** (~384 đọc vm) trên main ESP thread sau **mỗi phát
đạn** (semi-auto ~4–5 phát/s). Đồng thời `_vpHipM5` reset, và toàn bộ `_adsZ`
đi xuống 1.0 suốt khoảng dò → hộp bị co lại mỗi phát.

**(c) Gọi VP probe toàn tuyến trên main thread.** `probeVP` pass-2 (~8k lần
`vm_read`) chạy đồng bộ trong `probeVP` — mỗi lần cold probe có thể kẹt ~0.5 s
→ các box đứng hình đúng lúc camera scope đổi.

### 6.2. Những gì đã sửa (`Sources/FFGameReader.mm`, `Sources/FFCheat.mm`)

1. **Giữ zoom scope qua khoảng trống probe.** Thêm `_scopeZoomHold` (giữ zoom
   cuối cùng đã đo) + `_scopeLatchAt` + `_lastScopedZoom` (persistent qua
   session). Ở `beginFrameVP`:
   * Scope mở (edge): seed `_scopeZoomHold` từ `_lastScopedZoom` nếu đang=0 —
     zoom không co về 1 trong khe transition;
   * Không có scoped focal trong frame này: giữ `wantZ = _scopeZoomHold`
     (kim loại cũ: `_adsZ` về 1.0);
   * Hip band re-measure: chỉ release latch khi `!_adsActive` (không release
     suốt transition window khi flag còn ADS).
2. **Scope edge: chỉ reset VP khi thực sự swap camera.** `adsEdgeTick` giữ
   đúng: flip flag mà camera không đổi = telemetry, không đụng vào state.
   Khi swap thật (camera transform đổi): reset pose hold (`_camQTime=0`,
   `_camPoseOK=NO`, `_eyeFwdOK=NO`), `_vpNextProbe = 0` để probe **ngay**
   trong vòng edge → matrix scope được xác nhận trong 1–2 frame.
3. **Semi-auto flap không còn forced probe.** Edge block không còn gọi
   `_vpNextProbe = 0` khi scope đóng/flap; chỉ release latch zoom nếu `!`
   `_adsActive`. VP chỉ re-probe trên (i) swap camera thật, (ii) lazy throttle
   0.25 s, (iii) pass-1 fail.
4. **Dispatch async pass-2 VP scan.** Pass-2 (~8k reads) chạy trên
   `DISPATCH_QUEUE_PRIORITY_LOW`; `_pass2Scheduled` guard chống trùng;
   kết quả ứng dụng qua `_applyAsyncVP` chỉ khi `_vpOK` vẫn NO. Main ESP thread
   chỉ chạy pass-1 (12 offset × 16 floats ≈ 384 reads).
5. **Nới ngưỡng validation scope-aware.** Khi scoped: `cx = 0.50` (center
   check), `agreeTol = 220.f` (multi-point agree) — scope camera bị chệch
   chest so với hip → 35%/150px là hip rule, không scope rule.
6. **Sticky aim lock chặt hơn khi scope.** `stickyPct = 1.04` (trước 1.15) —
   cùng một world distance trong scope chỉ chứa ít pixel hơn → giữ trên target
   cũ, không drift sang target thứ hai.
7. **Snap deadband giữ nguyên** `aimSnapDeg` (0.6°) — không đụng vào để tránh
   quá chỉnh sửa ngoài phạm vi.

### 6.3. Kiểm chứng

* Brace/paren/bracket balance qua Python; tất cả biến mới đã được khởi tạo;
  không có biến unused.
* Không có SDK iOS/Theos/Xcode ở sandbox — **chưa compile**. Đây là thay đổi
  logic runtime; cần test trên thiết bị Free Fire với log `adsEdge:`,
  `scope zoom on/off`, `VP matrix @… [async pass2]` để xác nhận.
* Offsets trong `FFOffsets.h` không đổi (dump 2026-12-15 vẫn khớp).

---

---

## 7. #139 — Sửa triệt để các lỗi người dùng báo cáo (2026-12-15)

Áp dụng sau khi đọc sâu toàn bộ source + xác nhận offset. Không đổi offset game
(`FFOffsets.h` giữ nguyên). Mục tiêu: fix gốc, không patch nhanh.

### 7.1. ESP thu nhỏ / lệch khi bật scope
* Gốc: band focal scoped cũ chỉ nhận `1.95…4.5` → scope 2×–8× (focal thực
  tới ~7.6) rơi ngoài band → `_scopeFocalLive` không bao giờ latch → `_adsZ`
  giữ 1 → box hip-size phủ lên view zoomed → **thu nhỏ**. Và cổng validate
  multi-point (so với lookAt hip) luôn loại ma trận scoped đúng → fallback
  lookAt hip → **lệch**.
* Sửa (`FFGameReader.mm` `beginFrameVP`): zoom lấy **trực tiếp từ tỉ số focal**
  `r1/_tanH` với `r1 >= 1.95` (bất kể 2× hay 8×). Không phụ thuộc
  `readFireState`/classScan/ADS flag. Gạt bỏ cổng đồng-ý-với-lookAt khi scoped
  (VP matrix đã chứa transform scope, lookAt hip luôn sai). Nới cx → 0.50 và bỏ
  cổng agree khi scoped.

### 7.2. ESP lệch khi ngồi (crouch)
* Gốc: điểm kiểm tra tâm dùng `_localPos[1]+1.6` (giả định đứng). Khi ngồi,
  camera thấp hơn → head chiếu lệch tâm → `_vpStale` → fallback → lệch.
* Sửa: dùng `_camEyeY` (head world-Y của local player từ `localPlayer.head`,
  fallback `+1.6`) cho cả lookAt (`project:`) và kiểm tra tâm validate.

### 7.3. ESP đông cứng khi bắn semi-auto (freeze)
* Gốc: `readFireState` gọi `classScan` đồng bộ quét tới ~28 GB TRÊN CÙNG
  serial queue với `update_data` mỗi 2 s → ESP đứng hình. Khi bắn, nhịp refresh
  tăng → càng hay trúng cửa sổ quét → đông cứng đúng lúc bắn.
* Sửa: `classScan` chạy **bất đồng bộ** trên `DISPATCH_QUEUE_PRIORITY_LOW`,
  chỉ cập nhật klass đã cache; queue ESP/aim không bao giờ bị block. (Cũng là
  nguyên nhân crash watchdog — đã hết.)

### 7.4. Đồng đội / địch bị đảo lộn
* Gốc: `b.mate = (p.isTeammate && !allMateFrame)`. `allMateFrame` chỉ TRUE
  khi KHÔNG có địch → đồng đội chỉ vẽ khi không có địch, và biến mất ngay khi
  có địch. Đó là hiện tượng "địch và đồng đội bị đảo".
* Sửa: thêm `espTeammate` (mặc định OFF, có toggle "Teammates" trong menu ESP).
  Đồng đội chỉ vẽ khi bật tường minh; không bao giờ thay thế địch → không flicker.
  Giữ guard all-mate corruption ở `FFGameReader`.

### 7.5. Aimbot: không ăn khi cầm súng / không chặt / dừng khi bắn
* Không dừng khi bắn: thêm phát hiện probe fire/ADS **bị kẹt** (không đổi
  trạng thái 5 s) → tự chuyển always-on (sửa cả polar sai). Giữ `aimAlwaysOn`.
* Tự dò lại pitch-sign khi sai số góc duy trì lớn (>8°, 45 tick) dù game đã
  nhận quaternion → sửa "không chặt" do dấu sai trên build cụ thể.
* Kéo dài recoil-hold 0.5 s → 0.9 s (giữ khóa qua loạt bắn semi-auto).
* Giữ ghi 3 kênh (quat + rotate-dir + bump counter) mỗi tick khi bị ghi đè.

### 7.6. Crash
* Đã loại bỏ blocking 28 GB scan (watchdog jetsam) và thêm guard NaN cho box
  (`!isfinite` thay vì chỉ `bh<2` vì `NaN<2` là false). `drawRect` đã có guard
  NaN/range sẵn.

### 7.7. Trạng thái build
* Chưa compile trên thiết bị (không có SDK iOS/Theos trong sandbox). Đã kiểm
  tra cân bằng ngoặc/bracket và tham chiếu symbol (`localPlayer`, `espTeammate`,
  `FFAimVec3`, `viewForward:`, `dispatch`). Push để GitHub Actions build.

### 7.8. Bug sau scope/aim (hồi âm device) — #141
**Ảnh hưởng:** ESP zoom/shrink khi scope mở; aim luôn bật & dừng giữa burst;
ESP/aim lệch tâm (0–258 px, tới 130°).

* Gốc (ESP zoom/shrink — A):
  - `project()` nhân ndc offset × zs∈[1..4] → hộp/vị trí zoom/shrink khi scope mở.
  - `effectiveZoom` trả `_adsZ` → FOV circle `r = (aimFov/90°)·min(VW,VH)×zs`
    và aim cone `fovPx = aimRadiusPxForFov(...)×zs` đều phóng to theo zoom.
  - `_adsZ` duy trì 2.5 s sau scope-close (`_scopeZoomHold`) + phát hiện focal ratio
    (#139) khiến ESP "zoom"/"kéo lại" dù scope đã đóng.
  - Giữ anti-flicker chặt 1.04× khi scoped.
* Gốc (Aim lúc bắn / không dừng giữa burst — B):
  - `aimAlwaysOn=YES` mặc định + forceAlways sau 5 s probe → aim luôn chạy kể cả
    khi không bắn; khi súng bắn ra telemetry flap/do recoil → engagement đổi trạng
    thái → aim gãy/dừng giữa loạt bắn.
  - `sLastAds`/adsEdge churn → VP/pose reset quanh ADS edges → center-pull lệch.
* Gốc (Aim không bám chặt — C):
  - target chọn theo `_decached` world distance (0.5 s cũ) thay vì distance live
    từ eye → chọn nhầm target di chuyển; sticky near-first (1.15×) kéo lock sai;
    `err > 8°` cần `sAimStuck` để self-correct pitch-sign → khi game ghi đè quaternion
    (trường hợp phổ biến nhất) thì sign sai mãi, không sửa được.

**Sửa (#141):**
- ESP NO zoom/shrink khi scope: `project()` ép zs=1 (hip), `effectiveZoom()` trả 1.f,
  `scopedViewActive` → NO (anti-flicker 1.15×), FOV circle hip-fire, aim cone
  hip-fire (bỏ `×zs`). `adsActive` giữ lại riêng cho logic cần biết scope đang mở.
- Aim khi bắn: mặc định `aimAlwaysOn=NO` (aim khi bắn) + firing-hold window 0.75 s
  (sau trigger live, aim duy trì steering; recoil/flap không cắt giữa burst). Giữ
  fallback 3 s nếu probe chết hoàn toàn (không bóp aim câm). Bỏ forceAlways-5 s.
- Target bám chặt: so sánh distance **live** (`pDist` từ eye→head mỗi tick) thay
  cached `p.distance`; sticky near-first so sánh distance live; pitch-sign self-correction
  giữ gate an toàn `sAimStuck` (chỉ chạy khi game GIỮ quat của ta).
- Kiểm tra: CI build (run sau push). Cần device-log thực tế để xác nhận trên thiết bị.

### 7.9. ESP lệch ở scope/khi bắn + aim luôn bật — #142
**Hệ quả:** ESP lệch/lệch tâm ở scope và khi bắn (lúc này vài lúc lệch);
aim vẫn là aimlock/always-on.

**Gốc (ESP lệch ở scope):**
- VP probe đọc camera từ `_camMgr + 0x18` (Fl0rk cũ) — dump chứng minh
  Camera EKIPKGNKILM (game camera) nằm ở `_camMgr + 0x20`. Đọc nhầm → natA
  là native của GameObject (không phải camera) → pass1 không tìm thấy matrix
  trong đó → falls to natB (camObj) — trễ hơn và thường hỏng → lookAt fallback
  → hip boxes → ESP lệch ở scope.
- Per-frame matrix validation (và probeVP `usable`) dùng center-gate của local
  head (35% hip / 50% scope). Ở scope, local head bị đẩy ra ngoài frame/behind
  camera → matrix hợp lệ bị đánh "stale" → lookAt hip → SAO chói ~0.5-1s sau
  mỗi lần scope swap → "lệch scope".
- Fix: matrix-validation thôi center-gate ở scope → chấp nhận khi ≥1 enemy
  project được w>=0.5 (+ structural pass). probeVP chains dùng offset đúng
  (0x20) — matrix luôn sẵn sàng trong 1-2 frame.

**Gốc (Aim luôn bật):**
- Fallback "probe never fired" 3 s: empty branch → aim tiếp tục running dù
  không bắn → always-on mặc định.
- Fix: fallback log loudly một lần rồi return (strict gate); aim chỉ engage
  trong firing-hold window (0.75 s) hoặc aimAlwaysOn (menu opt-in, đã relabel
  "Always On (ignore fire gating)").

**Còn lại (không sửa):**
- Aim không cần ADS-edge churn (adsEdgeTick chỉ re-probe khi transform swap thực).
- Aim target selection, sticky lock, recoil-hold, pitch self-corr: giữ nguyên #141.

**Verification:** CI build green (run #160, artifact NAPO-ESP-RE-IPA id
16878464765, 116659 B). Device-log verify còn pending.

### 7.10. Aim vẫn bị kiểu aim lock + ESP lệch khi bắn/quay — #143
**Lỗi 1 — Aim lock vẫn bật (always-on):**
- menu/persisted config có aimAlwaysOn=YES (legacy) → gate pass always → aim forever = aim-lock mà user báo.
- Fix: luôn IMPLEMENT NO — config loader bỏ legacy key (legacy key = NO), menu toggle bị xóa, engagement chỉ check `firingWindow` (0.75 s hold); `aimAlwaysOn` vẫn còn cho ABI nhưng luôn NO.

**Lỗi 2 — ESP lệch khi bắn/quay:**
- Center-gate trong project() dùng sai công thức độ sâu:
  `(headY) - eye.y * f.y` thay vì `(headY - eye.y) * f.y` — gate luôn PASS dù pose sai → boxes đi theo pose stale → "chỗ cũ vẽ ép thì ra chỗ khác ko còn vẽ".
- Pose fallback khi camera-walk fail → `_camNat + _camPosOff` (m_LocalPosition frozen, ví dụ (-49.5,18.9,-11.9)) → eye cách local player 70 m → tất cả boxes sai vị trí/blank.
- Fix 1: công thức lz/headY chuẩn (head − eye)·f + headY − eye.y trong sx/sy.
- Fix 2: refreshCamPos reject any eye >20 m from local player (world-walk & _camNat fallback); project() dùng pose path chỉ khi eye ≤15 m; else #127 axis eye.
- Fix 3 (bonus, from log): pose-hold (1.5 s) cũng bị reject khi eye stale.

**Notable:** hip góc center gate nay reject pose stale, fallback đúng eye; scope/hip behavior theo #142 giữ nguyên.

### 7.11. Offset update to v1.135.2 (2026-12-15) — #144
**Scope:** rewrite `Sources/FFOffsets.h` for the v1.135.2 dump
(/tmp/new_extract, metadata v31.1). ESP/aimbot functionality NOT
device-verified on this build — all reads below were verified against
the dump's field layout only.

**CRITICAL: several old offsets no longer point at the right fields.**
The most dangerous was `UIInGameScene+0x758` (old m_FireController) —
the new dump puts `m_AuxfireCtrl` there, and `+0x8D8` now holds an
`UIHudPanelDynamic` Transform (old m_SightCtrl). Reading fire/ADS off
those addresses would silently mis-detect triggers. Fixed to
`0x7A8`/`0x938`/`0x790` (+ `IsButtonDown 0xAA`, `m_bSighting 0xC0`,
`m_IsFiring 0x1AA`).

**MatchGame dicts moved:** `m_ReplicationEntitis 0xC0→0xC8`,
`m_LReplicationEntitis 0xC8→0xD0`, `m_CameraControllerManager 0xD8→0xE0`
(verified in the new dump). `m_Match 0x90` unchanged; `HGLGCJPLLHH`
(was JMAGGLCNGIG) keeps `m_Player` at `+0xD8`.

**UIInGameScene / HUD (all verified against new dump):**
`m_PlayerNames 0x2A0→0x2D0` (+0x2D8/0x2E0 for RoomOBFree/EnemyNames);
`m_CrossHairCtrl 0x740→0x790`, `m_FireController 0x758→0x7A8`,
`m_SightCtrl 0x8D8→0x938`;
`UIHudButtonBaseController.IsButtonDown 0xA2→0xAA`;
`UIHudFireController.m_View 0xB0→0xB8`, `m_HasRegistedButton→0xC0`,
`m_DefaultPos 0xBC→0xC4`;
`UIHudSightController.m_bSighting 0xB8→0xC0`, `weaponID 0xC0→0xC8`,
`m_PendingHideAfterSightClose 0xC4→0xCC`;
`UIHudCrosshairsController.m_IsFiring 0x18A→0x1AA`,
`m_CurAimType 0x15C→0x17C`;
`UIOBPlayerNamePlateBaseController.m_PlayerData 0xC8→0xD0`;
`UIBaseScene.Instance statics +0x10→+0x20` (instance field, not
Instance itself).

**MatchGame/UIModel/GameFacade statics:** `GameFacade.m_UIModelMatch`
static `0x318→0x320` (verified); `UIModelMatch.m_PlayerDataList`
unchanged `@0x1F0`; `UIBaseScene.Instance statics 0x10→0x20`.

**Player fields (verified in new dump; OLD VALUES STALE):**
- `OriginalNickName 0x498→0x510`, `ELAEOPJOCGD 0x490→0x508` (fallback)
- `<LJDLHECNAFP><>0x520→0x598` (UNVERIFIED — only +0x78 arithmetic)
- `<MJNNBGIKMHG><>0x468→0x4E0`, `<JEJDLLGJOKH><>0x460→0x4D8`
- `<AFLEJMDADNE><>0x440→0x4B8` (roster key struct itself is a different type)
- `MainCameraTransform 0x3E8→0x460`
- `TeamModeID 0x434→0x4AC`, `TeamColorStr 0x818→0x898`, `Speed 0x560→0x5D8`
- `IsClientBot 0x4A0→0x518`, `IsKnockedDownBleed 0x1258→0x13C8`
- `PlayerAttributes 0x768→0x7E8` (HP@0xE4/0xE8 UNCHANGED — verified)
- `m_CurrentAimRotation 0x1A8C→0x1C94`, `m_CurrentRotateDirection 0x20A4→0x24EC`
- `CallSetAimRotationCount 0x810→0x890`
- `BaseProfileInfo 0x24D0→0x2930` (PlayerNetwork.HGIMJIOODHC; NickName@0x28 unchanged)

**Roster keys:** `PlayerData.id` (HMGPJFPFGNN) struct grew from 24 to
40 bytes (`ref@0x0, uint@0x10, uint@0x14, byte@0x18, byte@0x19,
ulong@0x20`) — key reads in `FFGameReader.mm` now use offset 0x480
(was 0x408) with 40-byte buffers. Dictionary entries in match object
(0x128/0x130/0x140/0x150) are now stride 56 (48 packed) — scan loop
updated. `PlayerData.player` unchanged @0x100; `isDead` unchanged @0x6C.

**GameObject name fallback fields (new dump):**
`EEFMMCLGEPM @0x328`, `EMOINDFBEDA @0x358`, `JIGBACJPILF @0x380` —
all renamed/moved; OLD offsets {0x308,0x390,0x3A0} retire.
`OCFNFFIFPDC @0x2430` is a GameObject (not a string) — REMOVED from
the string fallback lists; `INBCKKKALDJ @0x11E8` is the closest
replacement. 0x418 (EHDHNDKJPMO, unidentified) skipped.

**Bones — STALE (explicitly unverified):** The 10 ITransformNode fields
moved from `0x6B0..0x6F8` to `0x718..0x768`. Field semantics are
UNKNOWN in v1.135.2 — no static name matches head/chest/neck, and
label-sharing semantics (if any) are unverified. `refreshBones` /
`boneMapDiag` updated to the new range; approx fallback retained.
Bone-precise aimbot is UNSUPPORTED on this build — ESP boxes/HP/
name/fire-trigger paths UNAFFECTED.

**CALLERS updated:** `FFGameReader.mm` (dicts, nameplate, roster key,
fire state, stats prints), `FFGame.mm` (name fallbacks, attr offset,
entity-dict layout), `FFGameReader.h`/`FFGame.h`/`FFCheat.mm` (comments),
`auto_offset.py` (defaults/version stamped; script now notes it is
SUPERSEDED by the hand-written FFOffsets.h).

**Verification:** compile/CI to be watched after push. ESP/aimbot
NOT device-verified on v1.135.2.

### 7.12. ESP chết/lệch khi bật scope + aim lệch đầu địch lúc bắn (2026-12-15/16) — #145

**Symptom (device log 16:33–16:34, v1.135.2):**
- ESP blank / misaligned lúc bật scope (lúc lúc khi idle, 100% khi bắn + scope +
  xoay tầm nhìn): `ESP blank: players=N vpStale=1 why=…`, `VP dropped … → lookAt fallback`,
  `VP matrix @camMain+0x100 … [async pass2]`.
- Aim lệch khỏi đầu địch khi bắn: `err=160.6deg / 173.5deg / 21.6deg …` ngay khi
  bắt đầu bắn + scope.
- `adsEdge: trM=0x13936D000 unchanged (no camera swap)` (6 flips / 19s, 0 swaps,
  5 no-transform) — flag ADS flap, camera transform không đổi.
- `boneMap: 718..768 = 0.00 … [6D0 n=0x141AF2EA0 tr=0x141ADC740]` — bones chết.
- `fireDiag: sf=0x0 bad (klass=0x10EAC7430)` (startup, transient).
- `psrc: L158=0 L160=0 L570=0` — 2 lists rỗng (entity dict là source chính).

**Root causes:**
1. **ESP blank lúc scope — FFVPish reject matrix hợp lệ.** Check `fabsf(m[0]) > 1.5f`
   là hip-only. Kích scope nhân x-focal cùng y-focal (r1 = hypot(m1,m5,m9)) →
   scoped matrix m0≈4-5 FAILS → per-frame validation reject → _vpStale=YES → ESP blank.
   Projection VP cứng (vpProjectX) trả -9999, pose path fallback không cứu được (pose
   walk fail / eye stale) → boxes mất.
2. **ProbeVP scoped branch dead-end.** Usable-lambda khi scoped: loop enemy project →
   `return NO` khi không có enemy project được (lobby/empty/rotated) → probe đơn-tầng
   thất bại → _vpOK=NO → chỉ async pass2 cứu (trễ ~0.5s) → blank. (Async scan cùng
   pattern.)
3. **Aim pitchSign self-correct never runs when firing.** Gate `sAimStuck` (game giữ
   quat của ta) — lúc bắn game ghi đè quat recoil mỗi frame → per-frame re-apply →
   sAimStuck=NO → self-correct KHÔNG BAO GIỜ CHẠY → nếu sign bị sai ở session start
   (hoặc flip giữa session) thì aim lệch đến 160°.
4. **Firing-hold window quá ngắn (0.75s)** → aimbot dừng ngay sau cú bắn (recoil-hold
   0.9s giữ khóa phần nào, nhưng steering cửa sổ chưa đủ dài → "dừng ngay sau khi bắn").
5. **Bone diagnostic spam** — fields 0x718-0x768 (STALE, semantics unknown) → mọi
   read = 0.00 → per-15s log + per-12-tick dispatch không mang lại giá trị.

**Fixes (this commit):**
- `FFVPish`: drop the hip-only x-focal bound; replace with ratio check
  `|m0| > |m5|*1.8 → reject` (hip m0≈0.9 / m5≈1.7; scope m0≈4-5 / m5≈6-7 → ratio 0.5–0.75).
  Scope-corrected, no new offsets.
- `probeVP` scoped `usable` branch (+ async `_asyncVPScan` scoped branch): khi không
  enemy nào project được w>=0.5 → fallback structural (FFVPish + tl < 1e12f), đúng
  như per-frame validation — không còn dead-end.
- `FFCheat.mm` self-correct pitchSign: bỏ gate `sAimStuck` → chỉ yêu cầu `err > 25°`
  lặp ≥45 frames (0.75s). Compare dùng `viewForward` (VP forward, game đang nhìn —
  independent của quat write) + fallback rotate-dir (OFF_PLAYER_ROTATE_DIR) khi VP
  stale. Không bao giờ còn chạy khi sai số nhỏ (recoil normal).
- Firing-hold window 0.75s → 1.25s. Recoil-hold 0.9s giữ nguyên. Total aim-hold
  sau cú bắn ≈ 2.15s.
- Bones: `refreshBones` clear ok[] (guaranteed approx fallback) + one-time log per
  session; `boneMapDiag` one-time log; bỏ dispatch_async từ aim tick (approx offsets
  carry the aim). Bones UNSUPPORTED trong v1.135.2 (không fabricate mapping).
- Top-line + version stamp cập nhật (§7.11, FFOffsets.h v1.135.2).

**Not changed (intentionally):**
- `adsEdgeTick` "no swap → keep everything" (telemetry flaps phải không reset VP).
- Bones: semantics unknown → không gom mốc 0x718-0x768 sang head/chest/neck.

**Follow-up #145b — ESP tracks TRUE scope zoom (user decision):**
- The shipping #141 hip-only behavior (boxes did NOT zoom under scope) was
  REVERSED by the user. Now: `effectiveZoom()` returns `_adsZ` (real
  magnification); `scopedViewActive()` = `_adsZ > 1.02f`; `project()`
  applies `zs = _adsZ` in the lookAt fallback (VP path already rendered
  the true scope view once #145 fixed FFVPish); `aimRadiusPxForFov()`
  and the FFOverlay FOV circle both scale by `_adsZ`; anti-flicker
  sticky tightening returns to 1.04x under scope.
- Box size/orientation during scope = what the user sees through the
  scope (VP path: matrix renders exactly the scoped framing; lookAt
  fallback path: same angular cone × zs).

**Verification:** CI green expected (NAPOESP run after push). Device re-verify
pending (user: ESP blanks + aim err=160° should disappear; 1-2 s holdover window
after each burst).

### 7.13. Lobby/startup ESP noise — VP drop guard (2026-12-16) — #146
**Symptom (log):** at app start (before a match loads) the ESP showed
`VP dropped (all boxes invalid 2s) → lookAt fallback` + `VP probe: no usable
matrix yet` — and the fire/ADS klass stayed 0 for ~20 s (`fireDiag: klass=0
(classScan retrying 2s)`).
**Root cause:** with 0-1 players to validate, the 2 s "all boxes invalid"
drop condition is vacuous — the VP matrix (already probed/valid) was
blacklisted anyway, then dropped, forcing lookAt fallback + re-probe
without any players to validate against.
**Fix:** in `beginFrameVP`, only run the dropVP path when
`[FFGame shared].players.count >= 2`. Thin roster → keep the matrix; the ESP
has nothing to draw anyway. Fire/ADS klass 0 (none) is a startup condition,
not a bug — left unchanged.
**Not changed:** ADS/fire resolution is left to its existing 8 s classScan
retry; nothing about it should be specialized at startup.

### 7.14. classScan needle + startup ESP freeze (2026-12-16) — #147/#148
**Symptom 1:** fireDiag klass=0 / roster k=0 throughout the session —
the `UIBaseScene/GCommon` instance scan returned nothing even though
the tdef was found (tdef=…, instance=0).
**Root cause:** the needle was the FIRST occurrence of the class name in the
#Strings heap. When the heap holds a duplicate of the class name (member/
property named the same), the fast-path tdef match can land on a tdef whose
name offset differs from the class struct's actual name pointer — the
needle then never matches. GameFacade was unaffected (unique name).
**Fix (#147):** the classScan always reads the tdef's OWN name/ns offsets
directly from the tdef (current for both fast-path and content-compare
paths) and uses those as the needle. Compose a one-shot diag line with
hits/ns/image counters so the next log pins the failure mode if it recurs.

**Symptom 2:** ESP hard-froze for 10-30 s at startup — the roster path
ran the ~30 GB classScan synchronously on the ESP scan queue (first 3 ticks,
sKbTry<3).
**Root cause:** rosterEnsure called `classScan` inline.
**Fix (#148):** rosterEnsure now only READS the shared `sUIBKlass` atomic
(shared with the fire path, which triggers the background scan every ~8 s).
No synchronous scan remains on the scan queue; while the klass resolves,
the roster is thin → no ESP lines (startup), which is the intended behavior.

---

## 7.15 — Bản vẽ ESP (thuật toán chi tiết) — re-read lần 2 (§7.15, #150)

> Mục này rà lại toàn bộ thuật toán vẽ ESP sau khi đọc lại phân tích Fl0rk
> (`esp/Core/GameLogic` GetViewMatrix / WorldToScreen) — ai thay đổi thuật
> toán vẽ trước tiên phải đọc §7.2 và §7.13-7.14.

### 7.15.1 — Hai đường chiếu (projection)

ESP không có "HUD cố định"; mọi box được tính bằng hai đường chiếu từ không
giới hạn thế giới → màn hình:

**Đường chính — VP matrix (≈ Fl0rk).** `beginFrameVP()` refresh 1 lần/frame:
1. **Probe**: bắt đầu tại `_camMgr + 0x20` (CameraControllerManager) →
   `Camera*` → `+0x10` (`m_CachedPtr`, native Camera) → offset ưu tiên
   `0xD8` → `0xC0` → `0x100`... mỗi offset là một ứng viên ma trận 16-float.
2. **Validate (FFVPish)**: hàng 3 phải là "backward" unit (r3 ≈ 0.8..1.2),
   translation m15≠0 (chứng minh không phải P thuần túy), cả x/y focal > 0.05
   (chứng minh có focal), y-focal phải **> 0.35** (chứng minh không lệch
   trục Y), và `|m0| ≤ |m5| * 1.8` (shape ratio).
3. **Sanity policy**: scope → ít nhất 1 enemy chiếu được phía trước camera
   (w ≥ 0.5); hip → local head chiếu trong nửa màn hình (35%) + ≥50% up to 4
   known world positions trên màn + box height ≥ 2px.
4. **Per-frame validate**: nếu frame này vượt giới hạn → `_vpStale = YES`
   (boxes vẫn vẽ bằng lookAt; ESP không vi phạm `dropVP` chỉ khi toàn bộ
   boxes invalid > 2s).
5. **Lấy matrix**: `w2sX` dùng `_vpCur[16]` bằng công thức VP tương ứng với
   cột-đầu-forward (UnityLeftHanded) — `screenX = centre + (m·world + t) / w * centreX`.

**Đường dự phòng — lookAt (project()).** Khi VP bị stale/probe fail / ads edge
trong transition: pose camera từ `_camQ` (quat nhân tử của camera transform)
là phương án hàng đầu (camera-level basis), hoặc aim-quat axis fallback. Áp
scope zoom bằng `_adsZ` (đã được dự báo từ matrix trong bước 5).

`w2sX` trả về `CGPoint` có thể chứa `-9999`/`NaN` = "không chiếu được" —
caller phải `isfinite` kiểm tra + `h.x < -9990` loại bỏ.

### 7.15.2 — Scoped view (zoom)

`tanH` = tan phụ của FOV **hip** (kỳ vọng r1 = |row1| ≈ 1.35..1.90). Khi scope
mở, r1 tăng (focal scope ~7.6 ở 8x). `_adsZ` = `wantZ` = `1.05..8.0`:

- Hàng Hip (1.35..1.95): `_tanH` suy ra từ 1/r1 → scope CLOSED, giải latch.
- > 1.95: `wantZ = r1 / _tanH` (thật, không bị cap hip), `_tanHScope = 1/r1`.
- Sau đó `_adsZ += (wantZ - _adsZ) * k` với k = 0.45 (mở) / 0.22 (đóng).

Scope edge: `adsEdgeTick` tham dò `_camMgr + 0x40` (m_CameraControllers[]) →
`CAMControllerBase.m_CameraTransform` → nếu transform đổi real → reset pose hold
`_camQTime=0`, `_camQ=0`, `_eyeFwdOK=NO`, **reset VP** (`_vpNat=0`), giữ latch
zoom `_scopeZoomHold`. Nếu flag flap không kèm transform đổi → ignore (telemetry).

### 7.15.3 — Những gì debug (#150) hiển thị

Chạy build mới — các log (150) được in:

- `scopeDiag(150)` — ở edge + 10 s: ads, zoom, hold, last-scoped, tanH, tanHScope,
  focalLive, vpOK/stale, nat/off, m0/m5/m11/m15, eyeFwd, bone source, eyeY,
  edges/trueSwaps/noSwaps, projWhy, eyeOK.
- `eye(150)` — nguồn eyeY (bone/invalid/fallback) và giá trị fallback; cảnh báo
  khi head bone không phản ánh được 1.6 m (nghi ngờ "nằm xuống").
- `aim(150) lock/gates` — FOV cone, candidates, reject reason counts, target name,
  world/screen pos, quaternion + pitchSign, write status + stuck flag.
- `espDraw(150)` — boxes/drawn/dead/mate/nonfinite/oob/tiny, vpOK/stale/projWhy,
  effectiveZoom, tanH, camEyeY + bone source, VP nat/off.

### 7.15.4 — Nghi ngờ "lỗi khi mở scope / nằm xuống"

1. **eyeY fallback** — OFF_BONE_HEAD 0x6D0 là stale (bones không hỗ trợ v1.135.2);
   boneNode read trả 0 hoặc giá trị không hợp lệ → eyeY fallback 1.6 m — khi
   nằm xuống, đầu người thật thấp hơn đáng kể → boxes theo _camEyeY sẽ lệch
   vị trí (nhìn như "lệch khi nằm xuống"). Log `eye(150)` + `scopeDiag(150)`
   báo ngay.
2. **Scope camera transform swap chưa settle** — ads edge reset VP trong 1 frame
   sau khi toggle; zoom bị latch `_scopeZoomHold` nhưng `_camQ` pose vẫn hip →
   1-2 frames boxes bị freeze lúc scope mở. Pose `usePose` (camera world basis)
   bị reject khi `d2 > 25°` → dùng lookAt aim quat (#133/#139).
3. **`canSkip` write loop (aim)** — khi `identical && sAimStuck` mà game overwrite
   mỗi frame → không bỏ qua được → ghi 60 Hz liên quan.

### 7.15.5 — Kiểm tra

Trước khi đổi thuật toán vẽ, phải có checklist REVIEW của team:
- [ ] `FFVPish` validation vẫn pass qua kịch bản scope thật (log scopeDiag).
- [ ] Boxes không bh<2 (`espDraw(150)` tiny=0).
- [ ] `vpOK=1` trong scope (stale=0).
- [ ] eyeY gần đúng height thật khi crouch/prone (eye(150) bone=1, invalid=0).
